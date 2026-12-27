import UIKit

// OWNED BY THE ENGINE WORKER. The player's own controls: center pause icon, mute, fullscreen, the progress bar and
// "-0:00". Small SF Symbols, no backgrounds beyond a soft shadow, on normal and immersive pages alike.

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
    private let skipBack = PlayerControls.centerIcon("gobackward.5"), skipForward = PlayerControls.centerIcon("goforward.5")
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
        for v in [progress, remaining, mute, fullscreen, pauseIcon, skipBack, skipForward] as [UIView] { addSubview(v) }
        skipBack.alpha = 0
        skipForward.alpha = 0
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
        for (icon, x) in [(skipBack, 1.0 / 6), (skipForward, 5.0 / 6)] {
            icon.sizeToFit()
            icon.center = CGPoint(x: b.width * x, y: b.midY)
        }
    }

    /// Brief ±5 s mark on the side that was double-tapped.
    func flashSkip(forward: Bool) {
        let icon = forward ? skipForward : skipBack
        icon.layer.removeAllAnimations()
        icon.alpha = 1
        icon.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        UIView.animate(withDuration: 0.2, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: .allowUserInteraction) { icon.transform = .identity }
        UIView.animate(withDuration: 0.25, delay: 0.35, options: [.allowUserInteraction, .beginFromCurrentState]) { icon.alpha = 0 }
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

    func setPaused(_ paused: Bool) {
        guard pauseIcon.isHidden == paused else { return }
        pauseIcon.isHidden = !paused
        guard paused else { return }
        pauseIcon.transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.pauseIcon.transform = .identity }
    }
}
