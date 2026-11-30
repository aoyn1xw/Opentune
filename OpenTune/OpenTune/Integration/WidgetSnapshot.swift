import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Lightweight track summary persisted for Home Screen widgets.
struct WidgetSongSummary: Codable, Equatable, Identifiable, Sendable {
    let videoId: String
    let title: String
    let artist: String

    var id: String { videoId }
}

/// Shared snapshot of playback and library state consumed by `OpenTuneWidgets`.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    var nowPlayingTitle: String?
    var nowPlayingArtist: String?
    var isPlaying: Bool
    var recentSongs: [WidgetSongSummary]
    var likedCount: Int
    var totalListeningMinutes: Int
    var dailyMixTitle: String?
    var updatedAt: Date

    static let appGroupID = "group.com.opentune.ios"
    private static let storageKey = "opentune.widget.snapshot.v1"

    static let empty = WidgetSnapshot(
        nowPlayingTitle: nil,
        nowPlayingArtist: nil,
        isPlaying: false,
        recentSongs: [],
        likedCount: 0,
        totalListeningMinutes: 0,
        dailyMixTitle: nil,
        updatedAt: Date()
    )

    static func save(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let groupDefaults = UserDefaults(suiteName: appGroupID) {
            groupDefaults.set(data, forKey: storageKey)
        }
        // Always mirror to standard UserDefaults as a fallback when App Group entitlement isn't provisioned.
        UserDefaults.standard.set(data, forKey: storageKey)

        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    static func load() -> WidgetSnapshot {
        let decoder = JSONDecoder()
        if let groupDefaults = UserDefaults(suiteName: appGroupID),
           let data = groupDefaults.data(forKey: storageKey),
           let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data) {
            return snapshot
        }
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data) {
            return snapshot
        }
        return .empty
    }
}
