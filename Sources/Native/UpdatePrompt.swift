import Foundation
import Observation
import SwiftUI
import UIKit

/// Dotted numeric build number (e.g. `20261227.193540`) compared segment-by-segment.
public struct BuildNumber: Comparable, Equatable, Hashable, Sendable {
    public let raw: String
    public let parts: [Int]

    public init?(_ raw: String?) {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(pieces.count)
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy(\.isASCII), piece.allSatisfy(\.isNumber),
                  let n = Int(piece) else { return nil }
            nums.append(n)
        }
        self.raw = trimmed
        self.parts = nums
    }

    public static func < (lhs: BuildNumber, rhs: BuildNumber) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for i in 0..<count {
            let a = i < lhs.parts.count ? lhs.parts[i] : 0
            let b = i < rhs.parts.count ? rhs.parts[i] : 0
            if a != b { return a < b }
        }
        return false
    }

    public static func == (lhs: BuildNumber, rhs: BuildNumber) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

public enum UpdatePromptState: Equatable, Sendable {
    case none
    case optional(latestBuild: String)
    case required(latestBuild: String)

    public var isRequired: Bool {
        if case .required = self { return true }
        return false
    }

    public var latestBuild: String? {
        switch self {
        case .none: return nil
        case .optional(let b), .required(let b): return b
        }
    }
}

public enum UpdatePolicy {
    /// Decides whether to show an optional, required, or no update prompt.
    public static func evaluate(
        currentBuild: String?,
        latestBuild: String?,
        minBuild: String?,
        dismissedBuild: String?
    ) -> UpdatePromptState {
        guard let current = BuildNumber(currentBuild),
              let latest = BuildNumber(latestBuild),
              current < latest else {
            return .none
        }
        if let min = BuildNumber(minBuild), current < min {
            return .required(latestBuild: latest.raw)
        }
        if let dismissed = BuildNumber(dismissedBuild), dismissed >= latest {
            return .none
        }
        return .optional(latestBuild: latest.raw)
    }
}

@MainActor
@Observable
public final class UpdateManager {
    public static let shared = UpdateManager()

    public static let testFlightSchemeURL = URL(string: "itms-beta://")!
    public static let testFlightAppStoreURL = URL(string: "https://apps.apple.com/app/testflight/id899247664")!
    static let dismissedBuildKey = "tydb.update.dismissedBuild"
    public static let defaultThrottleInterval: TimeInterval = 15 * 60

    public private(set) var prompt: UpdatePromptState = .none

    private let session: URLSession
    private let defaults: UserDefaults
    private let currentBuildProvider: () -> String?
    private let nowProvider: () -> Date
    private let throttleInterval: TimeInterval
    private let endpointURL: URL
    private let skipInTestHost: Bool
    private var lastCheckedAt: Date?
    private var inFlight = false

    public init(
        session: URLSession = TyDBSite.session,
        defaults: UserDefaults = .standard,
        currentBuildProvider: @escaping () -> String? = {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        },
        nowProvider: @escaping () -> Date = { .now },
        throttleInterval: TimeInterval = UpdateManager.defaultThrottleInterval,
        endpointURL: URL = TyDBSite.url("/api/version?format=json"),
        skipInTestHost: Bool = true
    ) {
        self.session = session
        self.defaults = defaults
        self.currentBuildProvider = currentBuildProvider
        self.nowProvider = nowProvider
        self.throttleInterval = throttleInterval
        self.endpointURL = endpointURL
        self.skipInTestHost = skipInTestHost
    }

    public var dismissedBuild: String? {
        defaults.string(forKey: Self.dismissedBuildKey)
    }

    /// Checks `/api/version?format=json` on launch/foreground, throttled to avoid spamming.
    public func checkIfNeeded(force: Bool = false) async {
        guard !inFlight else { return }
        #if DEBUG
        if skipInTestHost && !force && (NativeRoot.isUnitTestHost || NativeSettings.shared.useFixtures) { return }
        #endif
        let now = nowProvider()
        if !force, let last = lastCheckedAt, now.timeIntervalSince(last) < throttleInterval {
            return
        }
        inFlight = true
        defer { inFlight = false }

        var request = URLRequest(url: endpointURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("tyDB-iOS/1", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(VersionResponse.self, from: data) else {
            return
        }
        lastCheckedAt = nowProvider()
        prompt = UpdatePolicy.evaluate(
            currentBuild: currentBuildProvider(),
            latestBuild: decoded.iosLatestBuild,
            minBuild: decoded.iosMinBuild,
            dismissedBuild: dismissedBuild
        )
    }

    /// Dismisses an optional prompt and suppresses it until a newer `iosLatestBuild` ships.
    public func dismiss() {
        guard case .optional(let latest) = prompt else { return }
        defaults.set(latest, forKey: Self.dismissedBuildKey)
        prompt = .none
    }

    /// Opens TestFlight (`itms-beta://`), falling back to the TestFlight App Store page if unavailable.
    public func openTestFlight() {
        let app = UIApplication.shared
        app.open(Self.testFlightSchemeURL, options: [:]) { opened in
            if !opened {
                app.open(Self.testFlightAppStoreURL, options: [:], completionHandler: nil)
            }
        }
    }

    private struct VersionResponse: Decodable {
        let build: String?
        let iosLatestBuild: String?
        let iosMinBuild: String?
    }
}

/// Minimalist dark in-app update prompt matching tyDB's UI.
/// Optional updates appear as a compact bottom card with a "Later" button;
/// required updates (`current < iosMinBuild`) block interaction until updated.
struct UpdatePromptOverlay: View {
    private var manager = UpdateManager.shared

    var body: some View {
        switch manager.prompt {
        case .none:
            EmptyView()
        case .optional:
            VStack {
                Spacer()
                card(required: false)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.easeOut(duration: 0.22), value: manager.prompt)
        case .required:
            ZStack {
                Color.black.opacity(0.82)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                card(required: true)
                    .padding(.horizontal, 24)
            }
            .transition(.opacity)
            .animation(.easeOut(duration: 0.2), value: manager.prompt)
        }
    }

    private func card(required: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(required ? "Update required" : "Update available")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                Text(required
                     ? "A required tyDB update is ready. Update in TestFlight to continue."
                     : "A newer tyDB build is ready on TestFlight.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    manager.openTestFlight()
                } label: {
                    Text("Update in TestFlight")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("updatePrompt.openTestFlight")

                if !required {
                    Button {
                        manager.dismiss()
                    } label: {
                        Text("Later")
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .fixedSize(horizontal: true, vertical: false)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .accessibilityIdentifier("updatePrompt.dismiss")
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(white: 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("updatePrompt.card")
    }
}
