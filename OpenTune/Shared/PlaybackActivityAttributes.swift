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
    }
}
#endif
