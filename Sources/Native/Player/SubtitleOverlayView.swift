import MediaAccessibility
import UIKit

/// Native Apple-styled subtitle overlay driven by `MediaAccessibility` (`MACaptionAppearance`).
/// Non-interactive (`isUserInteractionEnabled = false`) and positioned cleanly at the bottom
/// of the video frame (lifted above player controls when visible, clean in immersive mode).
@MainActor
final class SubtitleOverlayView: UIView {
    private let pill = UIView()
    private let label = UILabel()
    private var currentText: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        accessibilityIdentifier = "engineSmartCaptions"

        pill.isUserInteractionEnabled = false
        pill.layer.cornerCurve = .continuous
        pill.clipsToBounds = false
        addSubview(pill)

        label.isUserInteractionEnabled = false
        label.numberOfLines = 0
        label.textAlignment = .center
        label.lineBreakMode = .byWordWrapping
        pill.addSubview(label)

        applyAppearance()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appearanceDidChange),
            name: Notification.Name(rawValue: kMACaptionAppearanceSettingsChangedNotification as String),
            object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func appearanceDidChange() {
        applyAppearance()
    }

    /// Update the displayed subtitle cue text. Avoids redundant layout passes when unchanged.
    func setText(_ text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard normalized != currentText else { return }
        currentText = normalized
        if let normalized {
            label.attributedText = styledText(normalized)
            isHidden = false
            setNeedsLayout()
            layoutIfNeeded()
        } else {
            label.attributedText = nil
            isHidden = true
        }
    }

    var displayedText: String? { currentText }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let currentText, !currentText.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let horizontalInset: CGFloat = 12
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let maxTextWidth = max(40, bounds.width - 2 * horizontalInset - 2 * padX)
        let textSize = label.sizeThatFits(CGSize(width: maxTextWidth, height: bounds.height * 0.45))
        let pillWidth = min(bounds.width - 2 * horizontalInset, ceil(textSize.width) + 2 * padX)
        let pillHeight = ceil(textSize.height) + 2 * padY
        pill.frame = CGRect(
            x: (bounds.width - pillWidth) / 2,
            y: max(0, bounds.height - pillHeight),
            width: pillWidth,
            height: pillHeight
        )
        label.frame = CGRect(
            x: padX,
            y: padY,
            width: pillWidth - 2 * padX,
            height: pillHeight - 2 * padY
        )
    }

    private func applyAppearance() {
        var bgBehavior = MACaptionAppearanceBehavior.useValue
        let bgColorRef = MACaptionAppearanceCopyBackgroundColor(.user, &bgBehavior).takeRetainedValue()
        var bgOpacityBehavior = MACaptionAppearanceBehavior.useValue
        let rawBgOpacity = MACaptionAppearanceGetBackgroundOpacity(.user, &bgOpacityBehavior)
        let bgAlpha: CGFloat = rawBgOpacity > 0.01 ? rawBgOpacity : 0.72
        pill.backgroundColor = UIColor(cgColor: bgColorRef).withAlphaComponent(bgAlpha)

        var radiusBehavior = MACaptionAppearanceBehavior.useValue
        let radius = MACaptionAppearanceGetWindowRoundedCornerRadius(.user, &radiusBehavior)
        pill.layer.cornerRadius = radius > 0 ? min(radius, 12) : 6

        if let currentText {
            label.attributedText = styledText(currentText)
            setNeedsLayout()
        }
    }

    private func styledText(_ text: String) -> NSAttributedString {
        var fgBehavior = MACaptionAppearanceBehavior.useValue
        let fgColorRef = MACaptionAppearanceCopyForegroundColor(.user, &fgBehavior).takeRetainedValue()
        var fgOpacityBehavior = MACaptionAppearanceBehavior.useValue
        let rawFgOpacity = MACaptionAppearanceGetForegroundOpacity(.user, &fgOpacityBehavior)
        let fgAlpha: CGFloat = rawFgOpacity > 0.01 ? rawFgOpacity : 1.0
        let fgColor = UIColor(cgColor: fgColorRef).withAlphaComponent(fgAlpha)

        var sizeBehavior = MACaptionAppearanceBehavior.useValue
        let relSize = MACaptionAppearanceGetRelativeCharacterSize(.user, &sizeBehavior)
        let scale: CGFloat = relSize > 0.1 ? min(max(relSize, 0.75), 1.6) : 1.0
        let pointSize = round(15.0 * scale)

        var fontBehavior = MACaptionAppearanceBehavior.useValue
        let ctDesc = MACaptionAppearanceCopyFontDescriptorForStyle(.user, &fontBehavior, .default).takeRetainedValue()
        let uiDesc = ctDesc as UIFontDescriptor
        let baseFont = UIFont(descriptor: uiDesc, size: pointSize)
        let font = UIFont.systemFont(ofSize: pointSize, weight: .medium)
        let resolvedFont = baseFont.pointSize > 0 ? baseFont : font

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineHeightMultiple = 1.15

        var attributes: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: fgColor,
            .paragraphStyle: paragraph,
        ]

        var edgeBehavior = MACaptionAppearanceBehavior.useValue
        let edgeStyle = MACaptionAppearanceGetTextEdgeStyle(.user, &edgeBehavior)
        switch edgeStyle {
        case .dropShadow, .raised, .depressed:
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.85)
            shadow.shadowBlurRadius = edgeStyle == .dropShadow ? 3 : 1
            shadow.shadowOffset = edgeStyle == .depressed ? CGSize(width: 0, height: -1) : CGSize(width: 0, height: 1)
            attributes[.shadow] = shadow
        case .uniform:
            attributes[.strokeColor] = UIColor.black.withAlphaComponent(0.9)
            attributes[.strokeWidth] = -2.0
        default:
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = CGSize(width: 0, height: 1)
            attributes[.shadow] = shadow
        }

        return NSAttributedString(string: text, attributes: attributes)
    }
}
