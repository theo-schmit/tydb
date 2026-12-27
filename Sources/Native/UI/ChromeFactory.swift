import SwiftUI

// OWNED BY THE UI WORKER.

@MainActor
public enum ChromeFactory {
    public static func make() -> any FeedChrome { FaithfulChrome() }
    public static func live() -> any FeedChrome { FaithfulChrome() }
}
