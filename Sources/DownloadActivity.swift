import ActivityKit
import Foundation

/// Shared by the app (starts/updates) and the widget extension (draws). Keep it tiny: ActivityKit caps state at 4 KB.
struct DownloadAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case downloading, saving, done, failed }
        var fileName: String
        var progress: Double      // 0...1 of the current item
        var phase: Phase
        var remaining: Int        // items still waiting behind this one
    }
}
