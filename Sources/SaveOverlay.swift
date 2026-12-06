import SwiftUI

/// What the pill says about the whole batch: the item in hand, or how it all ended.
struct SavePill: Equatable {
    enum Phase: Equatable { case downloading, saving, done, failed, denied }
    let phase: Phase
    let isVideo: Bool
    let progress: Double?     // nil: size unknown
    let text: String

    init?(_ jobs: [SaveJob]) {
        guard let last = jobs.last else { return nil }
        let many = jobs.count > 1
        if let i = jobs.firstIndex(where: { $0.state == .downloading || $0.state == .saving }) ?? jobs.firstIndex(where: { $0.state == .queued }) {
            let job = jobs[i], saving = job.state == .saving
            phase = saving ? .saving : .downloading
            isVideo = job.isVideo
            progress = job.progress
            text = (saving ? "Saving" : "Downloading") + (many ? " \(i + 1) of \(jobs.count)" : saving ? "…" : "")
        } else if let job = jobs.first(where: { $0.state == .denied }) {
            (phase, isVideo, progress, text) = (.denied, job.isVideo, 1, "Allow Photos")
        } else if let job = jobs.first(where: \.isFailed) {
            let n = jobs.filter(\.isFailed).count
            (phase, isVideo, progress, text) = (.failed, job.isVideo, 0, many ? "\(n) didn’t save" : "Couldn’t save")
        } else {
            (phase, isVideo, progress, text) = (.done, last.isVideo, 1, many ? "Saved \(jobs.count)" : "Saved")
        }
    }
}

/// One small glass pill, top centre, for however many Saves are going. It takes touches only when there is
/// something to tap (Retry, Allow Photos); otherwise they fall through to the site.
struct SaveOverlay: View {
    private var manager = SaveManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var topInset: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.top ?? 54
    }

    var body: some View {
        let pill = SavePill(manager.jobs)
        ZStack {
            if let pill {
                SavePillView(pill: pill)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.25), value: pill?.phase)
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.25), value: pill?.text)
        .padding(.top, Self.topInset + 6)   // the app draws edge to edge, so clear the Dynamic Island ourselves
    }
}

private struct SavePillView: View {
    let pill: SavePill

    private var tappable: Bool { pill.phase == .failed || pill.phase == .denied }

    var body: some View {
        Button {
            if pill.phase == .denied { SaveManager.shared.allowPhotos() } else { SaveManager.shared.retry() }
        } label: {
            HStack(spacing: 8) {
                SaveRing(pill: pill).frame(width: 26, height: 26)
                Text(pill.text)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .contentTransition(.opacity)
                if pill.phase == .failed {
                    Text("Retry").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                }
            }
            .lineLimit(1).fixedSize()
            .padding(.leading, 7).padding(.trailing, 14).padding(.vertical, 7)
            .modifier(GlassPill())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(tappable)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("saveRow")
        .accessibilityLabel("\(pill.isVideo ? "Video" : "Photo"): \(pill.text)")
        .accessibilityValue(pill.phase == .downloading ? pill.progress.map { "\(Int($0 * 100)) percent" } ?? "" : "")
    }
}

/// The media's kind inside a progress ring, which closes into the outcome.
private struct SaveRing: View {
    let pill: SavePill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var symbol: String {
        switch pill.phase {
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        case .denied: return "lock.fill"
        default: return pill.isVideo ? "video.fill" : "photo.fill"
        }
    }
    private var tint: Color {
        switch pill.phase {
        case .done: return .green
        case .failed: return .red
        case .denied: return .orange
        default: return .white
        }
    }
    /// Working, but with no number to show: the size is unknown, or Photos has the file.
    private var spins: Bool { pill.phase == .saving || (pill.phase == .downloading && pill.progress == nil) }

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 2.5)
            if spins {
                TimelineView(.animation(paused: reduceMotion)) { t in
                    Circle().trim(from: 0, to: 0.28)
                        .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(reduceMotion ? -90 : t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
            } else {
                Circle().trim(from: 0, to: pill.phase == .downloading ? min(max(pill.progress ?? 0, 0), 1) : 1)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: pill.progress)
            }
            Image(systemName: symbol)
                .font(.system(size: pill.phase == .done ? 11 : 9.5, weight: .bold))
                .foregroundStyle(tint)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
        }
        .padding(1.5)
    }
}

private struct GlassPill: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.foregroundStyle(.white).glassEffect(.regular, in: Capsule())
        } else {
            content.foregroundStyle(.white).background(.ultraThinMaterial, in: Capsule())
        }
    }
}
