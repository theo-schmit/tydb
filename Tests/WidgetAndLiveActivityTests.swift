import SwiftUI
import UIKit
import WidgetKit
import XCTest

final class WidgetAndLiveActivityTests: XCTestCase {

    // MARK: - Helpers

    /// Generates a synthetic meme image with crisp top & bottom edge caption strips and a colored
    /// center so visual verification immediately catches any caption clipping or layout overlap.
    private func makeSyntheticMemeImage(
        pixelWidth: Int,
        pixelHeight: Int,
        label: String,
        accent: UIColor
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let size = CGSize(width: pixelWidth, height: pixelHeight)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            accent.setFill()
            ctx.fill(rect)

            // Subtle diagonal grid / frame
            UIColor.white.withAlphaComponent(0.18).setStroke()
            let insetRect = rect.insetBy(dx: 6, dy: 6)
            ctx.stroke(insetRect)

            // Top and bottom edge caption strips (if cropped by even 2%, these clip!)
            let barH = max(24, CGFloat(pixelHeight) * 0.14)
            UIColor.black.withAlphaComponent(0.82).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: barH))
            ctx.fill(CGRect(x: 0, y: CGFloat(pixelHeight) - barH, width: CGFloat(pixelWidth), height: barH))

            let topFont = UIFont.systemFont(ofSize: max(14, barH * 0.48), weight: .heavy)
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: topFont,
                .foregroundColor: UIColor.white,
                .paragraphStyle: pStyle
            ]
            ("TOP EDGE CAPTION" as NSString).draw(
                in: CGRect(x: 8, y: (barH - topFont.lineHeight) / 2, width: CGFloat(pixelWidth) - 16, height: topFont.lineHeight),
                withAttributes: attrs
            )
            ("BOTTOM EDGE CAPTION" as NSString).draw(
                in: CGRect(x: 8, y: CGFloat(pixelHeight) - barH + (barH - topFont.lineHeight) / 2, width: CGFloat(pixelWidth) - 16, height: topFont.lineHeight),
                withAttributes: attrs
            )

            // Center badge
            let midFont = UIFont.systemFont(ofSize: max(20, min(CGFloat(pixelWidth), CGFloat(pixelHeight)) * 0.14), weight: .bold)
            let midAttrs: [NSAttributedString.Key: Any] = [
                .font: midFont,
                .foregroundColor: UIColor.white,
                .paragraphStyle: pStyle
            ]
            (label as NSString).draw(
                in: CGRect(x: 12, y: (CGFloat(pixelHeight) - midFont.lineHeight) / 2, width: CGFloat(pixelWidth) - 24, height: midFont.lineHeight),
                withAttributes: midAttrs
            )
        }
    }

    // MARK: - Live Activity Image Size Limit Tests (Points AND Pixels)

    /// Fails if any saved Live Activity image (Lock Screen or Expanded Dynamic Island)
    /// exceeds the presentation limit in points OR pixels across tall, square, wide, and ultra-wide memes.
    func testInlineThumbKeepsActivityStateUnderAppleFourKB() throws {
        // Worst case: noisy photo (compresses badly) and a long title.
        let size = CGSize(width: 1080, height: 1920)
        let noisy = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
            for y in stride(from: 0, to: 1920, by: 8) {
                for x in stride(from: 0, to: 1080, by: 8) {
                    UIColor(hue: .random(in: 0...1), saturation: 0.8, brightness: .random(in: 0.2...1), alpha: 1).setFill()
                    ctx.fill(CGRect(x: x, y: y, width: 8, height: 8))
                }
            }
        }
        let lockJPEG = try XCTUnwrap(WidgetSharedStore.downsampleForLiveActivity(
            data: try XCTUnwrap(noisy.jpegData(compressionQuality: 0.9)), surface: .lockScreen)?.jpeg)
        for title in ["Cat", String(repeating: "Creative Chinese Short Video with a very long title ", count: 6)] {
            let state = MemeActivityAttributes.ContentState(
                memeId: "12345", title: title, mediaType: "video",
                url: "https://memes.marcomiralles.com/v/12345", imageVersion: 42
            ).withInlineThumb(from: lockJPEG)
            let encoded = try JSONEncoder().encode(state)
            let attrs = try JSONEncoder().encode(MemeActivityAttributes())
            XCTAssertLessThanOrEqual(encoded.count + attrs.count, 4096, "state+attributes over Apple's 4 KB")
            XCTAssertLessThanOrEqual(encoded.count, MemeActivityAttributes.ContentState.inlineStateBudget)
            let thumb = try XCTUnwrap(state.thumb, "no inline thumbnail for title length \(title.count)")
            let image = try XCTUnwrap(UIImage(data: thumb))
            XCTAssertGreaterThanOrEqual(image.size.height, 72)
            let decoded = try JSONDecoder().decode(MemeActivityAttributes.ContentState.self, from: encoded)
            XCTAssertEqual(decoded.thumb, thumb)
            print("inline thumb: title \(title.count) chars -> state \(encoded.count)B, thumb \(thumb.count)B \(Int(image.size.width))x\(Int(image.size.height))")
        }
        // States encoded by older builds (no thumb key) still decode.
        let old = #"{"memeId":"1","title":"t","mediaType":"image","url":"u","imageVersion":1}"#
        XCTAssertNil(try JSONDecoder().decode(MemeActivityAttributes.ContentState.self, from: Data(old.utf8)).thumb)
    }

    func testLiveActivitySavedImagesStayStrictlyWithinPresentationLimits() throws {
        let store = WidgetSharedStore(service: "com.theoschmit.estudio.tydb.test.\(UUID().uuidString)")
        defer { store.clearLiveActivityData() }

        let cases: [(name: String, w: Int, h: Int)] = [
            ("tall_9x16", 1080, 1920),
            ("square_1x1", 1200, 1200),
            ("wide_16x9", 1920, 1080),
            ("ultrawide_21x9", 2100, 900)
        ]

        for c in cases {
            let sourceImage = makeSyntheticMemeImage(pixelWidth: c.w, pixelHeight: c.h, label: c.name, accent: .systemIndigo)
            let sourceJPEG = try XCTUnwrap(sourceImage.jpegData(compressionQuality: 0.9))

            let lockDown = try XCTUnwrap(
                WidgetSharedStore.downsampleForLiveActivity(data: sourceJPEG, surface: .lockScreen),
                "Failed to downsample Lock Screen image for \(c.name)"
            )
            let islandDown = try XCTUnwrap(
                WidgetSharedStore.downsampleForLiveActivity(data: sourceJPEG, surface: .expandedIsland),
                "Failed to downsample Island image for \(c.name)"
            )

            store.saveLiveActivityImages(lockScreenJPEG: lockDown.jpeg, islandJPEG: islandDown.jpeg)

            for surface in LiveActivitySurface.allCases {
                let loaded = try XCTUnwrap(
                    store.loadLiveActivityImage(for: surface),
                    "Failed to load \(surface.rawValue) image for \(c.name)"
                )

                XCTAssertEqual(loaded.scale, 3.0, "\(c.name) \(surface.rawValue) must decode at @3x scale")

                let pxW = CGFloat(loaded.cgImage?.width ?? 0)
                let pxH = CGFloat(loaded.cgImage?.height ?? 0)
                let ptW = loaded.size.width
                let ptH = loaded.size.height

                // Strict pixel bounds
                XCTAssertLessThanOrEqual(pxW, surface.maxPixelSize.width, "\(c.name) \(surface.rawValue) pixel width \(pxW) > max \(surface.maxPixelSize.width)")
                XCTAssertLessThanOrEqual(pxH, surface.maxPixelSize.height, "\(c.name) \(surface.rawValue) pixel height \(pxH) > max \(surface.maxPixelSize.height)")
                XCTAssertLessThanOrEqual(pxW, surface.presentationLimitPixels.width, "\(c.name) \(surface.rawValue) pixel width exceeds presentation limit")
                XCTAssertLessThanOrEqual(pxH, surface.presentationLimitPixels.height, "\(c.name) \(surface.rawValue) pixel height exceeds presentation limit")

                // Strict point bounds
                XCTAssertLessThanOrEqual(ptW, surface.maxPointSize.width, "\(c.name) \(surface.rawValue) point width \(ptW) > max \(surface.maxPointSize.width)")
                XCTAssertLessThanOrEqual(ptH, surface.maxPointSize.height, "\(c.name) \(surface.rawValue) point height \(ptH) > max \(surface.maxPointSize.height)")
                XCTAssertLessThanOrEqual(ptW, surface.presentationLimitPoints.width, "\(c.name) \(surface.rawValue) point width exceeds presentation limit")
                XCTAssertLessThanOrEqual(ptH, surface.presentationLimitPoints.height, "\(c.name) \(surface.rawValue) point height exceeds presentation limit")

                print("LA_DIM \(c.name) \(surface.rawValue): \(Int(pxW))x\(Int(pxH))px | \(String(format: "%.1f", ptW))x\(String(format: "%.1f", ptH))pt @\(Int(loaded.scale))x")
            }
        }

        let diag = store.liveActivityDiagnosticSummary()
        XCTAssertTrue(diag.contains("fmt=v2"), "Diagnostic summary should include format version: \(diag)")
        XCTAssertTrue(diag.contains("write lock="), "Diagnostic summary should include write diag: \(diag)")
        XCTAssertTrue(diag.contains("read "), "Diagnostic summary should include read diag: \(diag)")
    }

    func testDiagnosticSummaryKeepsOneReadLinePerSurfaceAndNamesMissingReads() throws {
        let store = WidgetSharedStore(service: "com.theoschmit.estudio.tydb.test.\(UUID().uuidString)")
        defer { store.clearLiveActivityData() }

        // Nothing written or read yet: every part says so instead of leaving a gap.
        let empty = store.liveActivityDiagnosticSummary()
        XCTAssertTrue(empty.contains("write=none"), empty)
        XCTAssertTrue(empty.contains("read lockScreen=none"), empty)
        XCTAssertTrue(empty.contains("read expandedIsland=none"), empty)

        // A Lock Screen miss and an island read are both kept, each tagged with the reading process.
        XCTAssertNil(store.loadLiveActivityImage(for: .lockScreen))
        let image = makeSyntheticMemeImage(pixelWidth: 300, pixelHeight: 200, label: "ok", accent: .systemBlue)
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        store.saveLiveActivityImages(lockScreenJPEG: jpeg, islandJPEG: jpeg)
        XCTAssertNotNil(store.loadLiveActivityImage(for: .expandedIsland))
        let diag = store.liveActivityDiagnosticSummary()
        XCTAssertTrue(diag.contains("read lockScreen=miss(os=-25300)"), diag)
        XCTAssertTrue(diag.contains("read expandedIsland=ok("), diag)
        XCTAssertTrue(diag.contains("write lock="), diag)
        XCTAssertFalse(diag.contains("=none"), diag)
    }

    func testAppGroupImageOnlyMatchesItsOwnMemeAndVersion() throws {
        let store = WidgetSharedStore(service: "com.theoschmit.estudio.tydb.test.\(UUID().uuidString)")
        defer { store.clearLiveActivityData() }
        let jpeg = try XCTUnwrap(makeSyntheticMemeImage(pixelWidth: 600, pixelHeight: 300, label: "A", accent: .systemBlue)
            .jpegData(compressionQuality: 0.8))

        let v1 = store.saveLiveActivityImages(lockScreenJPEG: jpeg, islandJPEG: jpeg, memeID: "111")
        let hit = WidgetSharedStore.loadGroupImage(for: .lockScreen, memeID: "111", version: v1)
        try XCTSkipIf(hit.reason == "group unavailable", "no App Group in this test host")
        XCTAssertNotNil(hit.image, hit.reason)
        XCTAssertTrue(hit.reason.hasPrefix("group 600x300"), hit.reason)

        // A new meme replaces the pair: the old meme/version no longer resolves, so a stale picture
        // can never sit under a new title.
        let v2 = store.saveLiveActivityImages(lockScreenJPEG: jpeg, islandJPEG: jpeg, memeID: "222")
        XCTAssertNotNil(WidgetSharedStore.loadGroupImage(for: .expandedIsland, memeID: "222", version: v2).image)
        let old = WidgetSharedStore.loadGroupImage(for: .lockScreen, memeID: "111", version: v1)
        XCTAssertNil(old.image); XCTAssertEqual(old.reason, "group stale")
        XCTAssertNil(WidgetSharedStore.loadGroupImage(for: .lockScreen, memeID: "222", version: v1).image)

        // Over the presentation limit is refused, like the Keychain path.
        let big = try XCTUnwrap(makeSyntheticMemeImage(pixelWidth: 1200, pixelHeight: 900, label: "big", accent: .systemRed)
            .jpegData(compressionQuality: 0.8))
        let v3 = store.saveLiveActivityImages(lockScreenJPEG: big, islandJPEG: big, memeID: "333")
        let tooBig = WidgetSharedStore.loadGroupImage(for: .lockScreen, memeID: "333", version: v3)
        XCTAssertNil(tooBig.image); XCTAssertTrue(tooBig.reason.hasPrefix("group too big"), tooBig.reason)
    }

    func testOversizedLegacyImageIsRejectedInsteadOfBlankingLiveActivity() throws {
        let store = WidgetSharedStore(service: "com.theoschmit.estudio.tydb.test.\(UUID().uuidString)")
        defer { store.clearLiveActivityData() }

        // Simulate a legacy 900x900 JPEG written by build 6bfad72
        let oversized = makeSyntheticMemeImage(pixelWidth: 900, pixelHeight: 900, label: "900px", accent: .systemRed)
        let jpeg = try XCTUnwrap(oversized.jpegData(compressionQuality: 0.8))
        store.saveLiveActivityImages(lockScreenJPEG: jpeg, islandJPEG: jpeg)

        XCTAssertNil(store.loadLiveActivityImage(for: .lockScreen), "Oversized 900x900 image must be rejected for Lock Screen")
        XCTAssertNil(store.loadLiveActivityImage(for: .expandedIsland), "Oversized 900x900 image must be rejected for Island")
        XCTAssertTrue(store.liveActivityDiagnosticSummary().contains("rejected-oversized"))
    }

    func testMigrationClearsLegacyPrefetchDirectoryAndOldFormatVersion() throws {
        let fm = FileManager.default
        let store = WidgetSharedStore(service: "com.theoschmit.estudio.tydb.test.\(UUID().uuidString)")
        defer { store.clearLiveActivityData() }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("tydb-prefetch-v2-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let staleFile = tempDir.appendingPathComponent("stale.lock.jpg")
        try Data("stale".utf8).write(to: staleFile)

        // Store starts at format version 0 (legacy)
        XCTAssertEqual(store.liveActivityFormatVersion, 0)
        let manager = MemeLiveActivityManager(store: store, prefetchCacheDir: tempDir)
        let migrated = manager.migrateIfNeeded()

        XCTAssertTrue(migrated)
        XCTAssertEqual(store.liveActivityFormatVersion, WidgetSharedStore.liveActivityImageFormatVersion)
        XCTAssertFalse(fm.fileExists(atPath: staleFile.path), "Stale prefetch file should be cleared on upgrade")
        XCTAssertFalse(manager.migrateIfNeeded(), "Second migration check should be a no-op")
    }

    // MARK: - Widget & Live Activity Layout Math Tests

    func testWidgetFramingCropLossAndTitleToggle() {
        // Crop loss invariant for images (<= 0.01)
        XCTAssertTrue(Framing.fills(1.0, in: 1.0, .image))
        XCTAssertFalse(Framing.fills(1.0, in: 1.05, .image))
        XCTAssertFalse(Framing.fills(16.0 / 9.0, in: 1.0, .image))

        // ContentState backward-compatible showTitle default & explicit false
        let legacyState = MemeActivityAttributes.ContentState(
            memeId: "1", title: "Hello", mediaType: "image",
            url: "https://memes.marcomiralles.com/v/1", imageVersion: 1
        )
        XCTAssertTrue(legacyState.effectiveShowTitle)

        let hiddenState = MemeActivityAttributes.ContentState(
            memeId: "1", title: "Hello", mediaType: "image",
            url: "https://memes.marcomiralles.com/v/1", imageVersion: 1, showTitle: false
        )
        XCTAssertFalse(hiddenState.effectiveShowTitle)
    }

    func testLiveActivityMediaLayoutGeometry() {
        // Full image-only Lock Screen: 370 x 160
        let tall = LiveActivityMediaLayout.mediaSize(imageAspect: 9.0 / 16.0, totalWidth: 370, availableHeight: 160)
        XCTAssertEqual(tall.height, 160, accuracy: 0.1)
        XCTAssertEqual(tall.width, 90, accuracy: 0.5)

        let square = LiveActivityMediaLayout.mediaSize(imageAspect: 1.0, totalWidth: 370, availableHeight: 160)
        XCTAssertEqual(square.height, 160, accuracy: 0.1)
        XCTAssertEqual(square.width, 160, accuracy: 0.1)

        // Ultra-wide 3:1 in 370 x 160: width clamps to 370, height scales down uncropped
        let ultraWide = LiveActivityMediaLayout.mediaSize(imageAspect: 3.0, totalWidth: 370, availableHeight: 160)
        XCTAssertEqual(ultraWide.width, 370, accuracy: 0.1)
        XCTAssertLessThan(ultraWide.height, 160)
        XCTAssertEqual(ultraWide.width / ultraWide.height, 3.0, accuracy: 0.01)

        // Title-above-image mode leaves ~126pt height: fits uncropped inside available height
        let withTitle = LiveActivityMediaLayout.mediaSize(imageAspect: 16.0 / 9.0, totalWidth: 370, availableHeight: 126)
        XCTAssertEqual(withTitle.height, 126, accuracy: 0.1)
        XCTAssertEqual(withTitle.width / withTitle.height, 16.0 / 9.0, accuracy: 0.01)
    }

    // MARK: - Screenshot Rendering (Widgets + Live Activity)

    @MainActor
    func testRenderWidgetAndLiveActivityScreenshots() throws {
        let outDir = URL(fileURLWithPath: "/Users/theo/tydb-shots-export/live-activity-missing-image", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let shortTitle = "Cat staring at soup"
        let longTitle = "When you deploy on Friday afternoon and the entire production database starts making weird noises"

        let shapes: [(name: String, w: Int, h: Int, color: UIColor)] = [
            ("tall", 540, 960, UIColor(red: 0.18, green: 0.36, blue: 0.62, alpha: 1)),
            ("square", 720, 720, UIColor(red: 0.18, green: 0.52, blue: 0.42, alpha: 1)),
            ("wide", 960, 540, UIColor(red: 0.62, green: 0.28, blue: 0.22, alpha: 1))
        ]

        // 1. Medium (338x158) & Large (338x354) widgets: Light, Dark, Tinted; short + long; tall/square/wide
        let appearances: [(name: String, scheme: ColorScheme, tinted: Bool)] = [
            ("light", .light, false),
            ("dark", .dark, false),
            ("tinted", .dark, true)
        ]

        for shape in shapes {
            let img = makeSyntheticMemeImage(pixelWidth: shape.w, pixelHeight: shape.h, label: shape.name.uppercased(), accent: shape.color)
            let aspect = Double(shape.w) / Double(shape.h)

            for (titleKind, title) in [("short", shortTitle), ("long", longTitle)] {
                let meme = CachedMeme(
                    id: "m-\(shape.name)-\(titleKind)",
                    title: title,
                    mediaType: shape.name == "wide" ? .video : .image,
                    thumbnailUrl: "",
                    url: "https://memes.marcomiralles.com/v/1",
                    aspectRatio: aspect
                )

                for app in appearances {
                    // Medium
                    let medView = widgetFrame(
                        MediumMemeView(meme: meme, image: img, isPlaceholder: false),
                        size: CGSize(width: 338, height: 158),
                        scheme: app.scheme,
                        tinted: app.tinted
                    )
                    try savePNG(medView, to: outDir.appendingPathComponent("widget-medium-\(shape.name)-\(titleKind)-\(app.name).png"))

                    // Large
                    let largeView = widgetFrame(
                        LargeMemeView(meme: meme, image: img, isPlaceholder: false),
                        size: CGSize(width: 338, height: 354),
                        scheme: app.scheme,
                        tinted: app.tinted
                    )
                    try savePNG(largeView, to: outDir.appendingPathComponent("widget-large-\(shape.name)-\(titleKind)-\(app.name).png"))
                }
            }
        }

        // Small widget reference (both title-above-image and clean image-only)
        let sqImg = makeSyntheticMemeImage(pixelWidth: 720, pixelHeight: 720, label: "SMALL", accent: .systemTeal)
        let smallMeme = CachedMeme(id: "m-small", title: longTitle, mediaType: .image, thumbnailUrl: "", url: "https://memes.marcomiralles.com/v/1", aspectRatio: 1.0)
        let smallTitledView = widgetFrame(
            SmallMemeView(meme: smallMeme, image: sqImg, isPlaceholder: false, showTitle: true),
            size: CGSize(width: 158, height: 158),
            scheme: .dark,
            tinted: false
        )
        try savePNG(smallTitledView, to: outDir.appendingPathComponent("widget-small-square-dark-titled.png"))
        let smallImageOnlyView = widgetFrame(
            SmallMemeView(meme: smallMeme, image: sqImg, isPlaceholder: false, showTitle: false),
            size: CGSize(width: 158, height: 158),
            scheme: .dark,
            tinted: false
        )
        try savePNG(smallImageOnlyView, to: outDir.appendingPathComponent("widget-small-square-dark-image-only.png"))

        // 2. Lock Screen (370x160) & Expanded Dynamic Island (356x112) Live Activity:
        //    tall, square, wide; short + long titles; plus missing-image fallback
        for shape in shapes {
            let raw = makeSyntheticMemeImage(pixelWidth: shape.w * 2, pixelHeight: shape.h * 2, label: shape.name.uppercased(), accent: shape.color)
            let rawJPEG = try XCTUnwrap(raw.jpegData(compressionQuality: 0.9))
            let lockJPEG = try XCTUnwrap(WidgetSharedStore.downsampleForLiveActivity(data: rawJPEG, surface: .lockScreen)?.jpeg)
            let islandJPEG = try XCTUnwrap(WidgetSharedStore.downsampleForLiveActivity(data: rawJPEG, surface: .expandedIsland)?.jpeg)
            let lockImg = try XCTUnwrap(UIImage(data: lockJPEG, scale: LiveActivitySurface.lockScreen.scale))
            let islandImg = try XCTUnwrap(UIImage(data: islandJPEG, scale: LiveActivitySurface.expandedIsland.scale))

            for (titleKind, title) in [("short", shortTitle), ("long", longTitle)] {
                let state = MemeActivityAttributes.ContentState(
                    memeId: "10425",
                    title: title,
                    mediaType: shape.name == "wide" ? CachedMeme.MediaType.video.rawValue : CachedMeme.MediaType.image.rawValue,
                    url: "https://memes.marcomiralles.com/v/10425",
                    imageVersion: 1
                )

                let lockCard = MemeLockScreenView(state: state, image: lockImg, reason: "ok 690x468 61KB b113039")
                    .frame(width: 370, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(12)
                    .background(Color(white: 0.14))
                try savePNG(lockCard, to: outDir.appendingPathComponent("la-lockscreen-\(shape.name)-\(titleKind).png"))

                let islandCard = MemeExpandedIslandView(state: state, image: islandImg)
                    .frame(width: 356, height: 112)
                    .padding(10)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                    .padding(12)
                    .background(Color(white: 0.14))
                try savePNG(islandCard, to: outDir.appendingPathComponent("la-island-\(shape.name)-\(titleKind).png"))
            }
        }

        // Missing-image fallback verification
        let fallbackState = MemeActivityAttributes.ContentState(
            memeId: "99999",
            title: longTitle,
            mediaType: CachedMeme.MediaType.image.rawValue,
            url: "https://memes.marcomiralles.com/v/99999",
            imageVersion: 1
        )
        let thumbState = fallbackState.withInlineThumb(from: WidgetSharedStore.downsampleForLiveActivity(
            data: makeSyntheticMemeImage(pixelWidth: 1080, pixelHeight: 1920, label: "INLINE", accent: .systemTeal).jpegData(compressionQuality: 0.9)!,
            surface: .lockScreen)?.jpeg)
        let inline = liveActivityMedia(for: .lockScreen, state: thumbState)
        XCTAssertNotNil(inline.image)
        XCTAssertTrue(inline.reason.hasPrefix("src="), inline.reason)
        let inlineOnly = try XCTUnwrap(UIImage(data: try XCTUnwrap(thumbState.thumb)))
        try savePNG(MemeLockScreenView(state: thumbState, image: inlineOnly, reason: "src=state")
            .frame(width: 370, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(12)
            .background(Color(white: 0.14)), to: outDir.appendingPathComponent("la-lockscreen-inline-thumb.png"))

        let fallbackLock = MemeLockScreenView(state: fallbackState, image: nil, reason: "miss os=-25300 b113039")
            .frame(width: 370, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(12)
            .background(Color(white: 0.14))
        try savePNG(fallbackLock, to: outDir.appendingPathComponent("la-lockscreen-missing-image-fallback.png"))

        let fallbackIsland = MemeExpandedIslandView(state: fallbackState, image: nil, reason: "miss os=-25300 b113039")
            .frame(width: 356, height: 112)
            .padding(10)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
            .padding(12)
            .background(Color(white: 0.14))
        try savePNG(fallbackIsland, to: outDir.appendingPathComponent("la-island-missing-image-fallback.png"))
    }

    @MainActor
    private func widgetFrame<V: View>(_ content: V, size: CGSize, scheme: ColorScheme, tinted: Bool) -> some View {
        let base = content
            .frame(width: size.width, height: size.height)
            .background(tinted ? Color(red: 0.12, green: 0.16, blue: 0.24) : Ink(scheme).ground)
            .environment(\.colorScheme, scheme)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

        return Group {
            if tinted {
                base
                    .saturation(0.05)
                    .colorMultiply(Color(red: 0.65, green: 0.82, blue: 1.0))
            } else {
                base
            }
        }
        .padding(10)
        .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.88))
    }

    @MainActor
    private func savePNG<V: View>(_ view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3.0
        guard let image = renderer.uiImage, let png = image.pngData() else {
            XCTFail("Failed to render PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url, options: .atomic)
    }
}
