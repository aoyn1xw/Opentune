import Combine
import Foundation
import OpenTuneCore
import UIKit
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
    private var defaultsObserver: NSObjectProtocol?

    private init() {}

    func attach(player: Player) {
        self.player = player
        cancellables.removeAll()
        // An accent-preset change doesn't publish on Player, so nothing else
        // would re-sync the activity — observe defaults changes and let
        // sync()'s lastState check absorb the noise.
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }
        }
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
        guard let player else { return }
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
            artworkFile: artworkFile,
            accentRGB: Self.accentRGB()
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
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        let id = activity.id
        Task { await Self.endActivity(id: id) }
    }

    /// The user's accent preset as sRGB components for the activity (mirrors
    /// `WidgetSnapshotPublisher.accentRGB()`). Nil when the color can't be
    /// resolved — the activity falls back to crimson.
    private static func accentRGB() -> WidgetAccentRGB? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard AppTheme.currentPreset.uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return WidgetAccentRGB(red: Double(r), green: Double(g), blue: Double(b))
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
