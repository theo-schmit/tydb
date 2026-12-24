import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private let model = ShareExtensionModel()
    private var processing: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareExtensionSheet(model: model) { [weak self] in
            self?.finish()
        })
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)

        let inputItems = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        processing = Task { @MainActor in
            await model.handleInputItems(inputItems)
        }
    }

    private func finish() {
        processing?.cancel()   // stop the foreground upload so it and the background one don't both post
        for id in model.enqueuedIDs {
            ShareQueue.shared.scheduleBackgroundWebhookUploadIfPossible(for: id)
        }
        extensionContext?.completeRequest(returningItems: nil)
    }
}

@MainActor
@Observable
final class ShareExtensionModel {
    var enqueuedIDs: [UUID] = []
    var isWorking = true
    var errorMessage: String?

    var enqueuedItems: [ShareItem] {
        let ids = Set(enqueuedIDs)
        return ShareQueue.shared.items.filter { ids.contains($0.id) }
    }

    func handleInputItems(_ items: [NSExtensionItem]) async {
        isWorking = true
        let providers = items.flatMap { $0.attachments ?? [] }
        for provider in providers {
            if let item = await extractAndEnqueue(from: provider), !enqueuedIDs.contains(item.id) {   // link + text of one URL
                enqueuedIDs.append(item.id)
            }
        }
        if enqueuedIDs.isEmpty {
            errorMessage = "No supported media file or link found in share."
            isWorking = false
            return
        }
        for id in enqueuedIDs {
            await ShareQueue.shared.processItem(id: id)
        }
        isWorking = false
    }

    private func extractAndEnqueue(from provider: NSItemProvider) async -> ShareItem? {
        // 1. Movie / video / audio files
        for type in [UTType.movie, UTType.video, UTType.audio, UTType.gif] {
            if provider.hasItemConformingToTypeIdentifier(type.identifier) {
                if let item = await loadFileFromProvider(provider, typeIdentifier: type.identifier) {
                    return item
                }
            }
        }
        // 2. Image files or UIImage
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            if let item = await loadFileFromProvider(provider, typeIdentifier: UTType.image.identifier) {
                return item
            }
            if let raw = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier),
               let image = raw as? UIImage,
               let data = image.jpegData(compressionQuality: 0.92) {
                return try? ShareQueue.shared.enqueueData(data, fileName: "shared-image.jpg", mimeType: "image/jpeg")
            }
        }
        // 3. File URLs
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL,
           url.isFileURL {
            return try? ShareQueue.shared.enqueueFile(at: url)
        }
        // 4. Web URLs
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
            if url.isFileURL {
                return try? ShareQueue.shared.enqueueFile(at: url)
            }
            return ShareQueue.shared.enqueueURL(url)
        }
        // 5. Plain text containing a URL
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
           let url = Self.firstWebURL(in: text) {
            return ShareQueue.shared.enqueueURL(url)
        }
        return nil
    }

    private func loadFileFromProvider(_ provider: NSItemProvider, typeIdentifier: String) async -> ShareItem? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                // Copy synchronously inside the completion handler before the system deletes the temp file.
                let tempCopy = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
                do {
                    try FileManager.default.copyItem(at: url, to: tempCopy)
                    Task { @MainActor in
                        defer { try? FileManager.default.removeItem(at: tempCopy) }
                        let item = try? ShareQueue.shared.enqueueFile(at: tempCopy, title: url.lastPathComponent)
                        continuation.resume(returning: item)
                    }
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static func firstWebURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        return matches.compactMap(\.url).first { $0.scheme == "https" || $0.scheme == "http" }
    }
}

struct ShareExtensionSheet: View {
    var model: ShareExtensionModel
    var done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Save to tyDB", systemImage: "square.and.arrow.down.on.square.fill")
                    .font(.headline)
                Spacer()
                if model.isWorking {
                    ProgressView()
                }
            }

            if let err = model.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
            } else if model.enqueuedItems.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Preparing shared media…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(model.enqueuedItems) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: icon(for: item.kind))
                                .foregroundStyle(.secondary)
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Text(item.status.label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(badgeColor(for: item.status).opacity(0.18), in: Capsule())
                                .foregroundStyle(badgeColor(for: item.status))
                        }
                        if let detail = item.statusDetail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            Spacer(minLength: 0)

            Button("Done", action: done)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemBackground))
    }

    private func icon(for kind: ShareItem.Kind) -> String {
        switch kind {
        case .mediaFile: return "film"
        case .directMediaURL: return "arrow.down.doc"
        case .socialLink: return "link"
        }
    }

    private func badgeColor(for status: ShareItem.Status) -> Color {
        switch status {
        case .uploaded: return .green
        case .uploading, .downloading, .queued: return .blue
        case .waitingForDestination, .needsResolver, .linkOnly: return .orange
        case .failed: return .red
        case .unconfirmed: return .yellow
        }
    }
}
