#if canImport(ActivityKit)
import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        var title: String?
        var artist: String?
        var videoId: String?
        var isPlaying: Bool
        var sleepStartedAt: Date?
        var sleepEndsAt: Date?
        var sleepAtSongEnd: Bool
        var artworkFile: String?
        var accentRGB: WidgetAccentRGB? = nil
    }
}
#endif
