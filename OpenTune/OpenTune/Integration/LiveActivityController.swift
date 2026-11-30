import Combine
import Foundation
import OpenTuneCore
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Runs the sleep-timer Live Activity: starts it when a sleep timer is set (minutes or
/// end-of-song), updates it on track / play-state changes, and ends it when the timer is
/// cancelled or fires. The countdown is rendered by the system with `Text(timerInterval:)`.
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var cancellables: Set<AnyCancellable> = []
    private weak var player: Player?
    private var sleepStartedAt: Date?
    private var lastState: AnyHashable?
    private var activityStorage: Any?

    private init() {}

    func attach(player: Player) {
        guard #available(iOS 16.2, *) else { return }
        self.player = player
        cancellables.removeAll()
        // Adopt (or clean up) an activity left over from a previous launch.
        let existing = Activity<PlaybackActivityAttributes>.activities
        activityStorage = existing.first
        for stale in existing.dropFirst() {
            let id = stale.id
            Task { await Self.endActivity(id: id) }
        }

        // Player publishes sleepAt / sleepAtSongEnd / isPlaying / queue / index; any of them
        // changing triggers a debounced sync, and `sync()` skips updates whose state is unchanged.
        player.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
        .store(in: &cancellables)
        sync()
    }

    @available(iOS 16.2, *)
    private var activity: Activity<PlaybackActivityAttributes>? {
        get { activityStorage as? Activity<PlaybackActivityAttributes> }
        set { activityStorage = newValue }
    }

    private func sync() {
        guard #available(iOS 16.2, *), let player else { return }
        let timerActive = player.sleepAt != nil || player.sleepAtSongEnd
        guard timerActive else {
            sleepStartedAt = nil
            end()
            return
        }
        if sleepStartedAt == nil || activity == nil { sleepStartedAt = Date() }
        let song = player.current
        let artworkFile = song.flatMap { song -> String? in
            let name = WidgetArtworkCache.fileName(for: song.videoId)
            return OpenTuneAppGroup.widgetFileURL(named: name) != nil ? name : nil
        }
        let state = PlaybackActivityAttributes.ContentState(
            title: song?.title,
            artist: song?.artist,
            videoId: song?.videoId,
            isPlaying: player.isPlaying,
            sleepStartedAt: sleepStartedAt,
            sleepEndsAt: player.sleepAt,
            sleepAtSongEnd: player.sleepAtSongEnd && player.sleepAt == nil,
            artworkFile: artworkFile
        )
        // Stale shortly after the timer should have fired, in case the app is suspended.
        let stale = player.sleepAt?.addingTimeInterval(60)
        let content = ActivityContent(state: state, staleDate: stale)

        if let activity, activity.activityState == .active || activity.activityState == .stale {
            guard lastState != AnyHashable(state) else { return }
            lastState = AnyHashable(state)
            let id = activity.id
            Task { await Self.updateActivity(id: id, content: content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(attributes: PlaybackActivityAttributes(), content: content, pushType: nil)
            lastState = AnyHashable(state)
        } catch {
            activity = nil
        }
    }

    private func end() {
        guard #available(iOS 16.2, *), let activity else { return }
        self.activity = nil
        lastState = nil
        let id = activity.id
        Task { await Self.endActivity(id: id) }
    }

    // Activities are looked up by id inside these nonisolated helpers so the non-Sendable
    // `Activity` value never crosses an isolation boundary.
    @available(iOS 16.2, *)
    nonisolated private static func updateActivity(
        id: String,
        content: ActivityContent<PlaybackActivityAttributes.ContentState>
    ) async {
        guard let activity = Activity<PlaybackActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.update(content)
    }

    @available(iOS 16.2, *)
    nonisolated private static func endActivity(id: String) async {
        guard let activity = Activity<PlaybackActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}
