import UIKit

// OWNED BY THE ENGINE WORKER. The player's own controls: center pause icon, mute, fullscreen, the progress bar and
// "-0:00". Hidden until the reader does something with the player, gone again soon after. Small SF Symbols, no backgrounds beyond a soft shadow, on normal and immersive pages alike.

/// Thin progress bar. Tap to seek, drag to scrub. Its hit area is taller than the 3 pt track it draws.
@MainActor
final class ProgressBar: UIControl {
    enum Phase { case began, moved, ended }
    var onScrub: (Double, Phase) -> Void = { _, _ in }
    private let track = CALayer(), fill = CALayer()
    private(set) var fraction: Double = 0
    private(set) var isScrubbing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.backgroundColor = UIColor.white.withAlphaComponent(0.28).cgColor
        fill.backgroundColor = UIColor.white.cgColor
        layer.addSublayer(track)
        layer.addSublayer(fill)
        accessibilityIdentifier = "engineProgress"
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = "Progress"
    }

    required init?(coder: NSCoder) { fatalError() }

    func setFraction(_ f: Double) {
        guard !isScrubbing else { return }
        fraction = f.isFinite ? max(0, min(1, f)) : 0
        layoutBar()
    }

    override func layoutSubviews() { super.layoutSubviews(); layoutBar() }

    private func layoutBar() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let h: CGFloat = isScrubbing ? 5 : 3
        let r = CGRect(x: 0, y: bounds.midY - h / 2, width: bounds.width, height: h)
        track.frame = r; track.cornerRadius = h / 2
        fill.frame = CGRect(x: 0, y: r.minY, width: r.width * fraction, height: h); fill.cornerRadius = h / 2
        CATransaction.commit()
    }

    private func fraction(of touch: UITouch) -> Double {
        bounds.width > 0 ? max(0, min(1, touch.location(in: self).x / bounds.width)) : 0
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        isScrubbing = true
        fraction = fraction(of: touch); layoutBar()
        onScrub(fraction, .began)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        fraction = fraction(of: touch); layoutBar()
        onScrub(fraction, .moved)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch { fraction = fraction(of: touch) }
        isScrubbing = false; layoutBar()
        onScrub(fraction, .ended)
    }

    override func cancelTracking(with event: UIEvent?) { endTracking(nil, with: event) }

    override var accessibilityValue: String? { get { "\(Int(fraction * 100))%" } set {} }
    override func accessibilityIncrement() { onScrub(min(1, fraction + 0.1), .ended) }
    override func accessibilityDecrement() { onScrub(max(0, fraction - 0.1), .ended) }
}

/// Small icon button with a generous hit area.
@MainActor
final class IconButton: UIButton {
    convenience init(symbol: String, id: String, label: String) {
        self.init(type: .system)
        setSymbol(symbol)
        tintColor = .white
        accessibilityIdentifier = id
        accessibilityLabel = label
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3
        layer.shadowOffset = .zero
    }

    func setSymbol(_ name: String) {
        setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
    }

    override var intrinsicContentSize: CGSize { CGSize(width: 36, height: 36) }
}

/// The controls layer of one page.
@MainActor
final class PlayerControls: UIView {
    let progress = ProgressBar()
    let remaining = UILabel()
    let mute = IconButton(symbol: "speaker.wave.2.fill", id: "engineMute", label: "Mute")
    let fullscreen = IconButton(symbol: "arrow.up.left.and.arrow.down.right", id: "engineFullscreen", label: "Fullscreen")
    let pauseIcon = PlayerControls.centerIcon("pause.fill")
    let skipHint = UILabel()
    private var skipsForward = true
    /// The controls that come and go; the pause icon and the skip hint have their own rules.
    private var fading: [UIView] { [progress, remaining, mute, fullscreen] }
    private(set) var isShown = false
    /// Called whenever the bottom controls strip reveals or hides so overlays (e.g. Smart Captions) can shift cleanly.
    var onVisibilityChange: () -> Void = {}
    private var paused = false
    private var idle: Task<Void, Never>?, hint: Task<Void, Never>?
    /// Holds back the pause icon and the controls while a tap may still turn out to be half of a double tap.
    var quiet = false { didSet { if oldValue, !quiet { applyPaused() } } }
    /// How long the controls stay after the last touch, and after resuming.
    static let idleSeconds = 1.2, resumeSeconds = 0.5
    private let isVideo: Bool

    private static func centerIcon(_ symbol: String) -> UIImageView {
        let v = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)))
        v.tintColor = .white
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.4
        v.layer.shadowRadius = 6
        v.layer.shadowOffset = .zero
        return v
    }

    init(isVideo: Bool) {
        self.isVideo = isVideo
        super.init(frame: .zero)
        remaining.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        remaining.textColor = .white
        remaining.text = "-0:00"
        remaining.accessibilityIdentifier = "engineRemaining"
        remaining.layer.shadowColor = UIColor.black.cgColor
        remaining.layer.shadowOpacity = 0.45
        remaining.layer.shadowRadius = 3
        remaining.layer.shadowOffset = .zero
        pauseIcon.isHidden = true
        pauseIcon.accessibilityIdentifier = "enginePauseIcon"
        pauseIcon.isAccessibilityElement = true
        pauseIcon.accessibilityLabel = "Paused"
        skipHint.font = .systemFont(ofSize: 17, weight: .semibold)
        skipHint.textColor = .white
        skipHint.alpha = 0
        skipHint.accessibilityIdentifier = "engineSkipHint"
        skipHint.textAlignment = .center
        skipHint.backgroundColor = UIColor.black.withAlphaComponent(0.4)    // legible on a white frame
        skipHint.clipsToBounds = true
        for v in [progress, remaining, mute, fullscreen, pauseIcon, skipHint] as [UIView] { addSubview(v) }
        for b in [mute, fullscreen] { b.addAction(UIAction { [weak self] _ in self?.reveal() }, for: .touchUpInside) }
        isShown = Self.alwaysShown
        for v in fading { v.alpha = isShown ? 1 : 0 }
        progress.isHidden = !isVideo
        remaining.isHidden = !isVideo
        mute.isHidden = !isVideo
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Only the controls themselves take touches; the rest of the page passes through to the page's gestures.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let v = super.hitTest(point, with: event)
        return v is UIControl ? v : nil
    }

    /// Time and buttons in a row, the progress bar full width under it.
    static let height: CGFloat = 54

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds, bottom = b.height - safeAreaInsets.bottom
        let bar: CGFloat = 24, row: CGFloat = 32
        progress.frame = CGRect(x: 12, y: bottom - bar, width: max(0, b.width - 24), height: bar)
        let y = isVideo ? bottom - Self.height + 2 : bottom - row - 4
        fullscreen.frame = CGRect(x: b.width - 4 - 36, y: y, width: 36, height: row)
        mute.frame = fullscreen.frame.offsetBy(dx: -36, dy: 0)
        remaining.frame = CGRect(x: 12, y: y, width: 60, height: row)
        pauseIcon.sizeToFit()
        pauseIcon.center = CGPoint(x: b.midX, y: b.midY)
        placeSkipHint()
    }

    private func placeSkipHint() {
        let text = skipHint.intrinsicContentSize
        skipHint.bounds.size = CGSize(width: text.width + 22, height: text.height + 12)
        skipHint.layer.cornerRadius = skipHint.bounds.height / 2
        let inset = max(bounds.width * 0.05, 12) + skipHint.bounds.width / 2
        skipHint.center = CGPoint(x: skipsForward ? bounds.width - inset : inset, y: bounds.midY)
    }

    /// "-5s" / "+5s" by the edge that was double-tapped. Again, and it starts over.
    func showSkip(forward: Bool) {
        skipsForward = forward
        skipHint.text = "\(forward ? "+" : "-")\(Int(PagerPhysics.skipSeconds))s"
        skipHint.layer.removeAllAnimations()
        skipHint.transform = .identity
        placeSkipHint()
        skipHint.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.skipHint.alpha = 1
            self.skipHint.transform = .identity
        }
        hint?.cancel()
        hint = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.57))
            guard !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) { self?.skipHint.alpha = 0 }
        }
    }

    // MARK: coming and going

    /// Where the controls live, along the bottom.
    var strip: CGRect {
        let h = Self.height + safeAreaInsets.bottom
        return CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
    }

    /// VoiceOver can't reach what is hidden.
    private static var alwaysShown: Bool { UIAccessibility.isVoiceOverRunning }

    /// The reader touched the player: show the controls, and count down again.
    func reveal() {
        if !isShown {
            isShown = true
            onVisibilityChange()
            UIView.animate(withDuration: 0.1, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) { for v in self.fading { v.alpha = 1 } }
        }
        hide(after: Self.idleSeconds)
    }

    /// While paused they stay: that is when one scrubs.
    private func hide(after seconds: Double) {
        idle?.cancel()
        guard !paused else { return }
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.progress.isScrubbing else { return }
            self.hide()
        }
    }

    func hide() {
        idle?.cancel()
        guard isShown, !Self.alwaysShown else { return }
        isShown = false
        onVisibilityChange()
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]) { for v in self.fading { v.alpha = 0 } }
    }

    func update(current: Double, duration: Double) {
        progress.setFraction(duration > 0 ? current / duration : 0)
        let text = PagerMath.remaining(current: current, duration: duration)
        if remaining.text != text { remaining.text = text }
    }

    func setMuted(_ muted: Bool) {
        mute.setSymbol(muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        mute.accessibilityLabel = muted ? "Unmute" : "Mute"
        mute.accessibilityValue = muted ? "muted" : "unmuted"
    }

    func setImmersive(_ on: Bool) {
        fullscreen.setSymbol(on ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        fullscreen.accessibilityLabel = on ? "Exit fullscreen" : "Fullscreen"
        fullscreen.accessibilityValue = on ? "on" : "off"
    }

    func setPaused(_ on: Bool) {
        guard paused != on else { return }
        paused = on
        if !quiet { applyPaused() }
    }

    private func applyPaused() {
        guard pauseIcon.isHidden == paused else { return }
        pauseIcon.isHidden = !paused
        guard paused else { return hide(after: Self.resumeSeconds) }
        reveal()
        pauseIcon.transform = CGAffineTransform(scaleX: 1.15, y: 1.15)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.pauseIcon.transform = .identity }
    }
}
