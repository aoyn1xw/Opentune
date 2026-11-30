#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// Live Activity shown while a sleep timer is running: current track plus the countdown.
@available(iOS 16.1, *)
struct PlaybackActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        var title: String?
        var artist: String?
        var videoId: String?
        var isPlaying: Bool
        /// When the timer was set; lower bound for `Text(timerInterval:)`.
        var sleepStartedAt: Date?
        /// When playback will stop. Nil when stopping at the end of the song.
        var sleepEndsAt: Date?
        var sleepAtSongEnd: Bool
        /// Artwork file name inside the App Group widget directory.
        var artworkFile: String?
        /// The user's accent preset as sRGB components, so the activity tints
        /// like the widgets. Nil (activities started before this field existed,
        /// or an unresolvable preset) falls back to crimson.
        var accentRGB: WidgetAccentRGB? = nil
    }
}
#endif
