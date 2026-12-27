import AVFoundation
import CoreImage
import ImageIO
import SwiftUI

/// The feed as a grid of stills: the site's phone grid (components/feed/feed-grid.tsx), measure for measure.
/// Fills the screen edge to edge; `topInset` counts from the top of the screen, status bar included.
struct FeedGrid: View {
    let items: [FeedItem]
    let currentID: String?
    let topInset: CGFloat
    let onPick: (FeedItem) -> Void
    let onNearEnd: () -> Void

    @State private var nearEnd = false
    @State private var placed = false

    /// grid-cols-2, gap-[10px], and the page's own 10px side gutters.
    private static let gap: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let side = max(1, (geo.size.width - 3 * Self.gap) / 2)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: Self.gap), count: 2), spacing: Self.gap) {
                        ForEach(items) { item in
                            Button { onPick(item) } label: { GridTile(item: item, side: side, current: item.id == currentID) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(item.title ?? "Meme")
                                .accessibilityAddTraits(item.id == currentID ? .isSelected : [])
                                .accessibilityIdentifier("grid.tile.\(item.id)")
                        }
                    }
                    .padding(.top, topInset)
                    .padding(.bottom, Self.gap)
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("feedGrid")
                // The site's sentinel: less than a screenful left below the fold.
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY < $0.containerSize.height } action: { nearEnd = $1 }
                // Asks again when a page lands and the end is still near.
                .onChange(of: nearEnd ? items.count : -1) { _, count in if count >= 0 { onNearEnd() } }
                .onAppear {
                    guard !placed else { return }
                    placed = true
                    if let currentID { proxy.scrollTo(currentID, anchor: .center) }
                }
            }
        }
        // --heading-fade: clear at the top of the screen, solid from 8pt above where the grid starts.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: max(0, topInset - 8))
                Color.black
            }
            .ignoresSafeArea()
        }
        .background(.black)
        .ignoresSafeArea()
    }
}

/// A square of the media, with its title over a blurred strip of itself. The title is there before the still is, and
/// stays when the still fails, so a tile is never blank.
private struct GridTile: View {
    let item: FeedItem
    let side: CGFloat
    let current: Bool
    @Environment(\.displayScale) private var scale
    @State private var still: UIImage?

    var body: some View {
        let _ = Inter.register()
        let shape = RoundedRectangle(cornerRadius: 12, style: .circular)
        ZStack(alignment: .bottom) {
            Color.white.opacity(0.04)
            if let image = still ?? GridStills.cache.object(forKey: item.id as NSString) {
                Image(uiImage: image).resizable()
            }
            HStack(spacing: 16) {
                SVGPath(d: item.isVideo ? Self.videoGlyph : Self.imageGlyph, box: 20)
                    .fill(style: FillStyle(eoFill: true)).frame(width: 20, height: 20)
                Text(Caption.title(item)).font(Inter.semibold(14)).lineLimit(1).frame(maxWidth: .infinity)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: GridStills.strip)
        }
        .padding(1)
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(white: 0xDE / 255), lineWidth: 1))
        // The site's focus ring (ring-2 ring-white/60), just outside the tile.
        .overlay { if current { RoundedRectangle(cornerRadius: 14, style: .circular).strokeBorder(.white.opacity(0.6), lineWidth: 2).padding(-2) } }
        .contentShape(shape)
        // Cancelled when the tile leaves; its still is dropped then too, so only the cache holds what is off screen.
        .task(id: item.id) { still = await GridStills.load(item, points: side - 2, scale: scale) }
        .onDisappear { still = nil }
    }

    private static let videoGlyph = "M6.35263 4.16265C7.50868 4.06479 8.74776 4 10 4C11.2522 4 12.4913 4.06479 13.6473 4.16265C15.0395 4.28049 15.9404 4.36011 16.6293 4.52271C17.2567 4.67072 17.6064 4.86635 17.9075 5.17448C17.9404 5.20824 17.9869 5.25885 18.0177 5.29456C18.2835 5.60199 18.458 5.98493 18.5573 6.71044C18.6637 7.48747 18.6667 8.50192 18.6667 10.0332C18.6667 11.547 18.6637 12.5469 18.5575 13.3138C18.4585 14.0275 18.2849 14.4081 18.0167 14.7183C17.9861 14.7535 17.9388 14.8051 17.9061 14.8383C17.6012 15.15 17.2541 15.3435 16.6424 15.4885C15.9669 15.6487 15.0857 15.7256 13.7171 15.8396C12.5593 15.9361 11.3009 16 10 16C8.69912 16 7.44069 15.9361 6.28293 15.8396C4.91429 15.7256 4.03303 15.6487 3.35755 15.4885C2.74581 15.3435 2.3988 15.15 2.09383 14.8383C2.06124 14.8051 2.0138 14.7535 1.98331 14.7183C1.71504 14.4081 1.54149 14.0275 1.44257 13.3138C1.33628 12.5469 1.33333 11.547 1.33333 10.0332C1.33333 8.50192 1.33621 7.48747 1.44267 6.71044C1.54205 5.98493 1.71659 5.60199 1.98221 5.29456C2.01307 5.25885 2.05957 5.20824 2.09256 5.17448C2.3936 4.86635 2.74336 4.67072 3.37061 4.52271C4.05964 4.36011 4.96053 4.28049 6.35263 4.16265ZM0 10.0332C0 7.04395 0 5.54931 0.973313 4.42284C1.02194 4.36655 1.08685 4.29592 1.13883 4.24272C2.17919 3.17785 3.53284 3.06325 6.24016 2.83407C7.42564 2.73371 8.70299 2.66667 10 2.66667C11.297 2.66667 12.5744 2.73371 13.7599 2.83407C16.4672 3.06325 17.8208 3.17785 18.8612 4.24272C18.9132 4.29592 18.978 4.36655 19.0267 4.42284C20 5.54931 20 7.04395 20 10.0332C20 12.9868 20 14.4636 19.0251 15.5905C18.9768 15.6464 18.9109 15.718 18.8592 15.7708C17.8172 16.8359 16.4873 16.9467 13.8279 17.1684C12.6396 17.2673 11.3438 17.3333 10 17.3333C8.65624 17.3333 7.36037 17.2673 6.1722 17.1684C3.51261 16.9467 2.18283 16.8359 1.14074 15.7708C1.08913 15.718 1.02326 15.6464 0.974961 15.5905C0 14.4636 0 12.9868 0 10.0332ZM7 7.17685C7 6.93633 7.24696 6.77499 7.46721 6.87159L13.904 9.69473C14.1699 9.81137 14.1699 10.1886 13.904 10.3053L7.46721 13.1284C7.24696 13.225 7 13.0637 7 12.8231V7.17685Z"
    private static let imageGlyph = "M4.66667 2.66667H15.3333C16.8061 2.66667 18 3.86057 18 5.33333V14.6667C18 16.1394 16.8061 17.3333 15.3333 17.3333H4.66667C3.19391 17.3333 2 16.1394 2 14.6667V5.33333C2 3.86057 3.19391 2.66667 4.66667 2.66667ZM3.33333 5.33333V13.0572L6.19526 10.1953C6.71596 9.67459 7.56018 9.67459 8.08088 10.1953L9.60948 11.7239L12.5859 8.74747C13.1066 8.22677 13.9508 8.22677 14.4715 8.74747L16.6667 10.9426V5.33333C16.6667 4.59695 16.0697 4 15.3333 4H4.66667C3.93029 4 3.33333 4.59695 3.33333 5.33333ZM7.33333 8C6.41286 8 5.66667 7.25381 5.66667 6.33333C5.66667 5.41286 6.41286 4.66667 7.33333 4.66667C8.25381 4.66667 9 5.41286 9 6.33333C9 7.25381 8.25381 8 7.33333 8Z"
}

private enum GridStills {
    /// The footer's height (h-12). Its blur is baked into the still: a live one per tile would cost every scroll frame.
    static let strip: CGFloat = 48

    /// About 80 decoded tiles.
    @MainActor static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 96 << 20
        return c
    }()

    @MainActor static func load(_ item: FeedItem, points: CGFloat, scale: CGFloat) async -> UIImage? {
        if let hit = cache.object(forKey: item.id as NSString) { return hit }
        guard let image = try? await render(item, points: points, scale: scale) else { return nil }
        cache.setObject(image, forKey: item.id as NSString, cost: Int(image.size.width * image.size.height * scale * scale) * 4)
        return Task.isCancelled ? nil : image
    }

    /// Nonisolated and async: runs off the main thread.
    nonisolated private static func render(_ item: FeedItem, points: CGFloat, scale: CGFloat) async throws -> UIImage {
        let px = (points * scale).rounded()
        let source: CGImage
        if let url = item.isVideo ? item.thumbnail : item.url {
            let (data, response) = try await TyDBSite.session.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
            try Task.checkCancellation()
            source = try thumbnail(data, covering: px)
        } else if item.url.isFileURL {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: item.url))
            generator.appliesPreferredTrackTransform = true
            // Half a second in, exactly: the fixtures flash white at every whole second, keyframes included.
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            source = try await generator.image(at: CMTime(value: 1, timescale: 2)).image
        } else {
            throw URLError(.resourceUnavailable)
        }
        try Task.checkCancellation()
        return UIImage(cgImage: try tile(source, px: px, scale: scale), scale: scale, orientation: .up)
    }

    /// Decoded no larger than it takes for the short side to cover the tile.
    nonisolated private static func thumbnail(_ data: Data, covering px: CGFloat) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? CGFloat, let h = info[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(4096, (px * max(w, h) / min(w, h)).rounded(.up)),
              ] as CFDictionary)
        else { throw URLError(.cannotDecodeContentData) }
        return image
    }

    /// object-cover into the square, then the footer: backdrop-blur-[5px] under bg-black/30.
    nonisolated private static func tile(_ source: CGImage, px: CGFloat, scale: CGFloat) throws -> CGImage {
        let w = CGFloat(source.width), h = CGFloat(source.height), k = px / min(w, h)
        let square = CGRect(x: 0, y: 0, width: px, height: px), foot = CGRect(x: 0, y: 0, width: px, height: strip * scale)
        let media = CIImage(cgImage: source).clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: (px - w * k) / 2, y: (px - h * k) / 2).scaledBy(x: k, y: k))
            .cropped(to: square)
        let blurred = media.clampedToExtent().applyingGaussianBlur(sigma: 5 * scale).cropped(to: foot)
        let out = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.3)).cropped(to: foot)
            .composited(over: blurred).composited(over: media)
        guard let image = context.createCGImage(out, from: square, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
        else { throw URLError(.cannotDecodeContentData) }
        return image
    }

    /// Blends in sRGB, as the browser does.
    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, .cacheIntermediates: false])
}
