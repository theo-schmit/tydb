import Foundation
import Observation

// SHARED CONTRACT (owned by the head).

/// App-wide native-feed settings. Launch arguments (DEBUG/UI tests):
/// `-tydbFeed native|web`, `-tydbFixtures 1` (bundled test videos instead of the live site).
@MainActor @Observable
public final class NativeSettings {
    public static let shared = NativeSettings()

    /// Native feed (Swift v1) vs the web wrapper. On this branch the native feed is the default.
    public var useNativeFeed: Bool {
        didSet { UserDefaults.standard.set(useNativeFeed, forKey: "tydbUseNativeFeed") }
    }
    /// Global mute shared by every player: muting one mutes all, unmuting one unmutes all.
    /// Unmuted by default; kept for the session only, so every launch starts unmuted.
    public var isMuted: Bool
    public let useFixtures: Bool
    /// The feed pages itself: when a video ends, or after a while on an image. Off by default, remembered, as on the site.
    public var autoplay: Bool { didSet { UserDefaults.standard.set(autoplay, forKey: "tydbAutoplay") } }

    private init() {
        let d = UserDefaults.standard
        func arg(_ name: String) -> String? {
            let a = CommandLine.arguments
            guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
            return a[i + 1]
        }
        if let f = arg("-tydbFeed") { useNativeFeed = f != "web" } else { useNativeFeed = d.object(forKey: "tydbUseNativeFeed") as? Bool ?? true }
        autoplay = d.bool(forKey: "tydbAutoplay")
        isMuted = arg("-tydbMuted") == "1"   // unmuted by default
        useFixtures = arg("-tydbFixtures") == "1"
    }
}
