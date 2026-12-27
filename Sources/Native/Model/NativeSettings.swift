import Foundation
import Observation

// SHARED CONTRACT (owned by the head).

/// Which UI adaptation draws the chrome around the feed. Theo picks one after comparing; both stay until then.
public enum ChromeStyle: String, CaseIterable, Sendable {
    /// As close as possible to the tyDB website's design and behavior.
    case faithful
    /// Leans on native iOS components and conventions.
    case native
}

/// App-wide native-feed settings. Launch arguments (DEBUG/UI tests): `-tydbChrome faithful|native`,
/// `-tydbFeed native|web`, `-tydbFixtures 1` (bundled test videos instead of the live site).
@MainActor @Observable
public final class NativeSettings {
    public static let shared = NativeSettings()

    public var chromeStyle: ChromeStyle {
        didSet { UserDefaults.standard.set(chromeStyle.rawValue, forKey: "tydbChromeStyle") }
    }
    /// Native feed (Swift v1) vs the web wrapper. On this branch the native feed is the default.
    public var useNativeFeed: Bool {
        didSet { UserDefaults.standard.set(useNativeFeed, forKey: "tydbUseNativeFeed") }
    }
    /// Global mute shared by every player: muting one mutes all, unmuting one unmutes all.
    /// Unmuted by default; kept for the session only, so every launch starts unmuted.
    public var isMuted: Bool
    public let useFixtures: Bool

    private init() {
        let d = UserDefaults.standard
        func arg(_ name: String) -> String? {
            let a = CommandLine.arguments
            guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
            return a[i + 1]
        }
        chromeStyle = ChromeStyle(rawValue: arg("-tydbChrome") ?? d.string(forKey: "tydbChromeStyle") ?? "") ?? .faithful
        if let f = arg("-tydbFeed") { useNativeFeed = f != "web" } else { useNativeFeed = d.object(forKey: "tydbUseNativeFeed") as? Bool ?? true }
        isMuted = arg("-tydbMuted") == "1"   // unmuted by default
        useFixtures = arg("-tydbFixtures") == "1"
    }
}
