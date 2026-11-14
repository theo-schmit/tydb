import SwiftUI

/// Minimal top-of-screen pile: one small glass pill per queued Save, stacked, clearing as each finishes.
struct SaveOverlay: View {
    private var manager = SaveManager.shared

    private static var topInset: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.top ?? 54
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(manager.jobs) { job in
                SaveRow(job: job)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .opacity.combined(with: .scale(scale: 0.9))))
            }
        }
        .animation(.spring(duration: 0.35), value: manager.jobs.map(\.id))
        .animation(.snappy, value: manager.jobs.map(\.state))
        .padding(.top, Self.topInset + 6)   // the app draws edge to edge, so clear the Dynamic Island ourselves
    }
}

struct SaveRow: View {
    let job: SaveJob

    var body: some View {
        HStack(spacing: 10) {
            thumb
            trailing
        }
        .padding(.leading, 6).padding(.trailing, 14).padding(.vertical, 6)
        .modifier(GlassPill())
        .contentShape(Capsule())
        .onTapGesture(perform: tapped)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("saveRow")
    }

    private var thumb: some View {
        Group {
            if let img = job.thumbnail {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(width: 34, height: 34)
        .background(.white.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }

    @ViewBuilder private var trailing: some View {
        switch job.state {
        case .queued:
            Text("Queued").font(.footnote).foregroundStyle(.white.opacity(0.55))
        case .downloading, .saving:
            HStack(spacing: 10) {
                ProgressBar(value: job.progress).frame(width: 64, height: 4)
                Text("\(Int((job.progress * 100).rounded()))%")
                    .font(.footnote.monospacedDigit().weight(.medium))
                    .frame(width: 34, alignment: .trailing)
            }
        case .done:
            Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.green)
                .transition(.scale.combined(with: .opacity))
        case .failed:
            Label("Retry", systemImage: "arrow.clockwise").font(.footnote.weight(.medium)).foregroundStyle(.red)
        case .denied:
            Label("Allow Photos", systemImage: "lock").font(.footnote.weight(.medium)).foregroundStyle(.orange)
        }
    }

    private func tapped() {
        switch job.state {
        case .failed: SaveManager.shared.retry(job.id)
        case .denied:
            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            SaveManager.shared.dismiss(job.id)
        case .done: SaveManager.shared.dismiss(job.id)
        default: break
        }
    }
}

private struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(.white).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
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
