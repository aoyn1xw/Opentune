import AppIntents
import Foundation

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

    static func perform(_ action: (any PlaybackControlling) -> Bool) -> Bool {
        guard let controller else { return false }
        return action(controller)
    }
}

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
