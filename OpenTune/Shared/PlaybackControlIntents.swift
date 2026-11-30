import AppIntents
import Foundation

/// Implemented by the app's playback bridge and registered at launch. The widget extension never
/// registers a controller: interactive widget / Live Activity buttons use intents conforming to
/// `AudioPlaybackIntent` (iOS 17+), which the system executes in the app process.
@MainActor
protocol PlaybackControlling: AnyObject {
    func togglePlayback() -> Bool
    func pausePlayback() -> Bool
    func resumePlayback() -> Bool
    func nextTrack() -> Bool
    func previousTrack() -> Bool
}

@MainActor
enum PlaybackControlRegistry {
    static weak var controller: (any PlaybackControlling)?

    /// Runs [action] against the registered controller; returns false when none is registered
    /// (e.g. code compiled into the widget extension process).
    static func perform(_ action: (any PlaybackControlling) -> Bool) -> Bool {
        guard let controller else { return false }
        return action(controller)
    }
}

// MARK: - Playback control intents (one definition each, shared by app + widget targets)

@available(iOS 16.0, *)
struct PlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Toggles music playback in OpenTune.")

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = PlaybackControlRegistry.perform { $0.togglePlayback() }
        return .result()
    }
}

@available(iOS 16.0, *)
struct PausePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Playback"
    static let description = IntentDescription("Pauses the currently playing track in OpenTune.")

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = PlaybackControlRegistry.perform { $0.pausePlayback() }
        return .result()
    }
}

@available(iOS 16.0, *)
struct ResumePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Playback"
    static let description = IntentDescription("Resumes playback in OpenTune.")

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = PlaybackControlRegistry.perform { $0.resumePlayback() }
        return .result()
    }
}

@available(iOS 16.0, *)
struct NextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let description = IntentDescription("Skips to the next track in the OpenTune queue.")

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = PlaybackControlRegistry.perform { $0.nextTrack() }
        return .result()
    }
}

@available(iOS 16.0, *)
struct PreviousTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Track"
    static let description = IntentDescription("Returns to the previous track in OpenTune.")

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = PlaybackControlRegistry.perform { $0.previousTrack() }
        return .result()
    }
}

// On iOS 17+ these run in the app's process even when triggered from a widget or Live Activity.
@available(iOS 17.0, *)
extension PlayPauseIntent: AudioPlaybackIntent {}
@available(iOS 17.0, *)
extension PausePlaybackIntent: AudioPlaybackIntent {}
@available(iOS 17.0, *)
extension ResumePlaybackIntent: AudioPlaybackIntent {}
@available(iOS 17.0, *)
extension NextTrackIntent: AudioPlaybackIntent {}
@available(iOS 17.0, *)
extension PreviousTrackIntent: AudioPlaybackIntent {}
