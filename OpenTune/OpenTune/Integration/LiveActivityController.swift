import Combine
import Foundation
import OpenTuneCore
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var cancellables: Set<AnyCancellable> = []
    private weak var player: Player?
    private var sleepStartedAt: Date?
    private var lastState: AnyHashable?
    private var activityStorage: Any?
    private var defaultsObserver: NSObjectProtocol?
    private var serialTask: Task<Void, Never>?

    private func enqueueActivityOperation(_ op: @Sendable @escaping () async -> Void) {
        let previous = serialTask
        serialTask = Task {
            _ = await previous?.value
            await op()
        }
    }

    private init() {}

    func attach(player: Player) {
        self.player = player
        cancellables.removeAll()
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }
        }
        let existing = Activity<PlaybackActivityAttributes>.activities
        activityStorage = existing.first
        for stale in existing.dropFirst() {
            let id = stale.id
            Task { await Self.endActivity(id: id) }
        }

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
        let stale = player.sleepAt?.addingTimeInterval(60)
        let content = ActivityContent(state: state, staleDate: stale)

        if let activity, activity.activityState == .active || activity.activityState == .stale {
            guard lastState != AnyHashable(state) else { return }
            lastState = AnyHashable(state)
            let id = activity.id
            enqueueActivityOperation { await Self.updateActivity(id: id, content: content) }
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
        enqueueActivityOperation { await Self.endActivity(id: id) }
    }

    private static func accentRGB() -> WidgetAccentRGB? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard AppTheme.currentPreset.uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return WidgetAccentRGB(red: Double(r), green: Double(g), blue: Double(b))
    }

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
