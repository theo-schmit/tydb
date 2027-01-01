import AVFoundation
import QuartzCore
import UIKit

// OWNED BY THE ENGINE WORKER. The only thing in the app that starts a video (avfoundation-playback §8.1).
//
// Invariants:
// - A/V sync: every sound comes from an AVPlayer drawn by an AVPlayerLayer — one clock per item, no separate audio.
//   Skips and loop restarts seek with zero tolerance.
// - One player at a time: `activate` pauses every other slot before it starts the new one, in the same main-thread
//   turn. `maxPlayingObserved` (KVO on every slot's rate) is what the tests read to prove it.
// - Global mute: NativeSettings.shared.isMuted, written to every pooled player at once.

@MainActor
final class PlaybackCoordinator {
    /// Current, its four neighbours, and the one after next: every page a swipe can reveal is already bound and
    /// buffering (avfoundation-playback §1.1 suggests 4; paused, buffered players are cheap and "never late" wins).
    static let poolSize = 6

    final class Slot {
        var player = AVPlayer()
        var item: FeedItem?
        var lastUsed: CFTimeInterval = 0
        var observations: [NSKeyValueObservation] = []
    }

    private(set) var slots: [Slot] = []
    private(set) var activeItem: FeedItem?
    var activeID: String? { activeItem?.id }
    /// Tap-to-pause. Cleared whenever another item becomes active.
    private(set) var userPaused = false
    /// Why the feed is quiet although nobody paused it. Independent reasons, so one ending never overrules another.
    enum Hold { case background, interruption, covered, grid }
    private var holds: Set<Hold> = []
    var isHeld: Bool { !holds.isEmpty }
    private var scrubbing = false
    private var lastRecovery: CFTimeInterval = 0
    private var playbacks: [String: ItemPlayback] = [:]
    private var link: CADisplayLink?
    /// Called when slot ownership changes, so pages rebind their layers.
    var onAssignmentChange: () -> Void = {}
    /// Called every frame for the active video (progress bar), and on state changes.
    var onTick: (FeedItem) -> Void = { _ in }
    var onStateChange: () -> Void = {}
    /// The video on screen came to its end. True when the feed goes on to the next one, so that it does not loop.
    var onEnded: () -> Bool = { false }

    // Seek coalescing (Apple QA1820): one seek in flight, the latest request chases it.
    private var seeking = false
    private var seekToken = 0
    private var chaseTime: Double = 0
    private var chaseTolerance: CMTime = .zero
    /// The tolerance of the last seek issued, for the A/V sync test.
    private(set) var lastSeekTolerance: CMTime = .zero
    private(set) var maxPlayingObserved = 0

    init() {
        slots = (0..<Self.poolSize).map { _ in Slot() }
        slots.forEach(configure)
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.loop(item) }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated {
                guard let self else { return }
                if began { self.hold(.interruption) } else {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self.release(.interruption)
                }
            }
        }
        // Headphones pulled out: pause, as iOS apps do, and show it as paused.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { if let self, !self.userPaused { self.togglePause() } }
        }
        // The media daemon restarted: every AVPlayer is dead and has to be made again.
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildPlayers() }
        }
    }

    private func configure(_ slot: Slot) {
        slot.player.actionAtItemEnd = .none     // loop in place: rate stays 1, `loop` seeks back to 0
        slot.player.automaticallyWaitsToMinimizeStalling = false
        slot.player.isMuted = NativeSettings.shared.isMuted
        slot.player.preventsDisplaySleepDuringVideoPlayback = true
        nonisolated(unsafe) weak var weakSlot = slot
        slot.observations = [slot.player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            // Our own rate changes land here synchronously, so an overlap inside one turn would be counted.
            let check: @MainActor @Sendable () -> Void = {
                guard let self, let slot = weakSlot else { return }
                if slot.player.rate > 0, (slot.item?.id != self.activeID || self.shouldHold) {
                    slot.player.pause()
                }
                self.recordPlaying()
            }
            if Thread.isMainThread { MainActor.assumeIsolated(check) }
            else { Task { @MainActor in check() } }
        }]
    }

    private func rebuildPlayers() {
        Self.audioConfigured = false
        Self.configureAudioSessionOnce()
        for slot in slots {
            slot.player = AVPlayer()
            configure(slot)
            if let item = slot.item { bind(slot, to: item) }
        }
        onAssignmentChange()
        applyRate()
    }

    // MARK: audio session

    private static var audioConfigured = false
    /// `.playback` (plays with the ring switch off, like Reels), activated once at launch off the main thread:
    /// activation is a synchronous IPC that can block 20–100 ms (avfoundation-playback §3.3).
    static func configureAudioSessionOnce() {
        guard !audioConfigured else { return }
        audioConfigured = true
        DispatchQueue.global(qos: .userInitiated).async {
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .moviePlayback)
            try? s.setActive(true)
        }
    }

    // MARK: state

    func playback(for item: FeedItem) -> ItemPlayback {
        if let p = playbacks[item.id] { return p }
        let p = ItemPlayback(item: item)
        playbacks[item.id] = p
        return p
    }

    func forgetPlaybacks(keeping ids: Set<String>) {
        playbacks = playbacks.filter { ids.contains($0.key) }
    }

    func player(for id: String) -> AVPlayer? { slots.first { $0.item?.id == id }?.player }

    var playingCount: Int { slots.filter { $0.player.rate > 0 }.count }
    var isPaused: Bool { userPaused }

    private func recordPlaying() {
        maxPlayingObserved = max(maxPlayingObserved, playingCount)
    }

    // MARK: pool

    /// Bind players to `wanted` (highest priority first). Items already bound keep their player; the rest take the
    /// least recently used slot not wanted. Only videos take slots.
    func prepare(_ wanted: [FeedItem]) {
        let videos = Array(wanted.filter(\.isVideo).prefix(Self.poolSize))
        let wantedIDs = Set(videos.map(\.id))
        var changed = false
        for item in videos where player(for: item.id) == nil {
            let free = slots.filter { slot in slot.item.map { !wantedIDs.contains($0.id) && $0.id != activeID } ?? true }
            guard let slot = free.min(by: { $0.lastUsed < $1.lastUsed }) else { break }
            bind(slot, to: item)
            changed = true
        }
        for slot in slots { if let id = slot.item?.id, wantedIDs.contains(id) { slot.lastUsed = CACurrentMediaTime() } }
        if changed { onAssignmentChange() }
    }

    private func bind(_ slot: Slot, to item: FeedItem) {
        slot.player.pause()
        let playerItem = AVPlayerItem(asset: AVURLAsset(url: item.url))
        playerItem.preferredForwardBufferDuration = 2   // neighbours: enough for an instant start (§1.4)
        slot.player.replaceCurrentItem(with: playerItem)
        slot.player.isMuted = NativeSettings.shared.isMuted
        slot.item = item
        slot.lastUsed = CACurrentMediaTime()
    }

    // MARK: playback

    /// Make `item` the one playing: pause every other slot, then start it, in this same turn.
    func activate(_ item: FeedItem?) {
        guard item?.id != activeID else { return }
        let previous = activeItem
        if let old = previous { playbacks[old.id]?.isActive = false; playbacks[old.id]?.isPlaying = false }
        activeItem = item
        userPaused = false
        scrubbing = false
        seeking = false         // a seek still in flight belongs to the previous video
        seekToken += 1
        if let item, item.isVideo, player(for: item.id) == nil {
            prepare([item] + slots.compactMap(\.item))
        }
        for slot in slots where slot.item?.id != item?.id { slot.player.pause() }
        // Rewind the video we just left once it has slid off screen, so its frame stays put while leaving
        // and is already back at 0:00 if it comes back into view.
        if let old = previous, old.isVideo,
           let oldSlot = slots.first(where: { $0.item?.id == old.id }),
           let oldPlayerItem = oldSlot.player.currentItem {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.6))
                guard let self, oldSlot.player.currentItem === oldPlayerItem, oldSlot.item?.id != self.activeID else { return }
                await oldSlot.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        // Returning to a video whose playhead is still past 0:00 (e.g. rapid swipe back before the
        // off-screen rewind fired): restart cleanly from 0:00 with zero tolerance before starting playback.
        if let item, item.isVideo,
           let slot = slots.first(where: { $0.item?.id == item.id }) {
            let current = slot.player.currentTime()
            if current.isNumeric && current.seconds > 0 {
                slot.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        if let item { playbacks[item.id]?.isActive = true }
        applyRate()
        onStateChange()
    }

    private var shouldHold: Bool { userPaused || !holds.isEmpty || scrubbing }

    private func applyRate() {
        guard let item = activeItem, let slot = slots.first(where: { $0.item?.id == item.id }) else {
            updateLink(); return
        }
        slot.lastUsed = CACurrentMediaTime()
        slot.player.currentItem?.preferredForwardBufferDuration = 0   // the one on screen: let the system decide
        if shouldHold {
            slot.player.pause()
        } else {
            for other in slots where other !== slot { other.player.pause() }
            slot.player.play()
        }
        playbacks[item.id]?.isPlaying = !shouldHold
        recordPlaying()
        updateLink()
    }

    func togglePause() {
        guard activeItem?.isVideo == true else { return }
        userPaused.toggle()
        applyRate()
        onStateChange()
    }

    func setMuted(_ muted: Bool) {
        NativeSettings.shared.isMuted = muted
        for slot in slots { slot.player.isMuted = muted }
        onStateChange()
    }

    /// Quiet without forgetting whether the reader had paused.
    func hold(_ why: Hold) { holds.insert(why); applyRate(); onStateChange() }
    func release(_ why: Hold) { holds.remove(why); applyRate(); onStateChange() }

    private func loop(_ playerItem: AVPlayerItem?) {
        guard let slot = slots.first(where: { $0.player.currentItem === playerItem }) else { return }
        if slot.item?.id == activeID, onEnded() {
            // Its last frame stays up while it slides away; from the start again if it comes back.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.6))
                guard let self, slot.player.currentItem === playerItem, slot.item?.id != self.activeID else { return }
                await slot.player.seek(to: .zero)
            }
            return
        }
        slot.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: seeking

    private var activePlayer: AVPlayer? { activeID.flatMap(player(for:)) }

    func time(of item: FeedItem) -> (current: Double, duration: Double) {
        guard let p = player(for: item.id), let pi = p.currentItem else { return (0, 0) }
        let d = pi.duration.seconds
        let c = (seeking && item.id == activeID) ? chaseTime : p.currentTime().seconds
        return (c.isFinite ? c : 0, d.isFinite ? d : 0)
    }

    /// Double-tap skip. Repeated skips accumulate on the pending target, not the stale playhead (§6.1).
    func skip(by delta: Double) {
        guard let item = activeItem else { return }
        let t = time(of: item)
        guard t.duration > 0 else { return }
        let base = seeking ? chaseTime : t.current
        seek(to: min(max(0, base + delta), max(0, t.duration - 0.05)), tolerance: .zero)
    }

    /// Scrubbing passes a small tolerance while the finger moves and `.zero` on lift (§6.2); taps and skips are exact.
    func seek(to seconds: Double, tolerance: CMTime = .zero) {
        guard let player = activePlayer else { return }
        chaseTime = seconds
        chaseTolerance = tolerance
        if !seeking { issueSeek(player) }
        if let item = activeItem { onTick(item) }
    }

    private func issueSeek(_ player: AVPlayer) {
        seeking = true
        let token = seekToken
        let target = chaseTime, tol = chaseTolerance
        lastSeekTolerance = tol
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor in
                guard let self, token == self.seekToken else { return }
                if self.chaseTime != target || self.chaseTolerance != tol, self.activePlayer === player { self.issueSeek(player) }
                else { self.seeking = false }
            }
        }
    }

    /// Playback holds while the finger is on the bar (no audio blips from the chased seeks) and resumes on lift.
    func setScrubbing(_ on: Bool) {
        if scrubbing != on { scrubbing = on; applyRate() }
        if let id = activeID { playbacks[id]?.isScrubbing = on }
    }

    /// Whether the video on screen really moves: rate asked for / rate of its clock / status / buffer. For reports.
    var clockReport: String {
        guard let p = activePlayer, let i = p.currentItem else { return "-" }
        let ahead = i.loadedTimeRanges.first.map { $0.timeRangeValue.end.seconds - i.currentTime().seconds } ?? 0
        return "\(p.rate)/\(i.timebase.map { CMTimebaseGetRate($0) } ?? -1)/s\(i.status.rawValue)c\(p.timeControlStatus.rawValue)"
            + "k\(i.isPlaybackLikelyToKeepUp ? 1 : 0)f\(i.isPlaybackBufferFull ? 1 : 0)e\(i.isPlaybackBufferEmpty ? 1 : 0)/\(String(format: "%.1f", ahead))"
    }

    // MARK: progress

    private func updateLink() {
        let wants = activeItem?.isVideo == true
        if wants, link == nil {
            let l = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)   // a thin bar (§6.3)
            l.add(to: .main, forMode: .common)
            link = l
        } else if !wants {
            link?.invalidate(); link = nil
        }
    }

    fileprivate func tick() {
        guard let item = activeItem else { return }
        onTick(item)
        recoverIfStopped(item)
    }
}

extension PlaybackCoordinator {
    /// The video on screen must be playing unless the reader paused it. If the system stopped it or its item failed
    /// (dropped connection), start it again; a failed item is reloaded, at most every 1.5 s.
    fileprivate func recoverIfStopped(_ item: FeedItem) {
        guard !shouldHold, let slot = slots.first(where: { $0.item?.id == item.id }) else { return }
        if slot.player.currentItem?.status == .failed {
            guard CACurrentMediaTime() - lastRecovery > 1.5 else { return }
            lastRecovery = CACurrentMediaTime()
            bind(slot, to: item)
            applyRate()
        } else if slot.player.rate == 0, let playing = slot.player.currentItem {
            // Ran dry on a slow connection: go on once there is enough to keep going, not a frame at a time.
            guard playing.isPlaybackLikelyToKeepUp || playing.isPlaybackBufferFull || CACurrentMediaTime() - lastRecovery > 0.5 else { return }
            lastRecovery = CACurrentMediaTime()
            applyRate()
        }
    }
}

/// CADisplayLink retains its target; the proxy keeps that from retaining the coordinator.
private final class DisplayLinkProxy: NSObject {
    weak var owner: PlaybackCoordinator?
    init(_ owner: PlaybackCoordinator) { self.owner = owner }
    @MainActor @objc func tick() { owner?.tick() }
}
