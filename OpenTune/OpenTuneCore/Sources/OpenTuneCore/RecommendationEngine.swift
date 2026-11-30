import Foundation

public enum AutomaticCollectionType: String, Codable, CaseIterable, Sendable {
    case heavyRotation
    case recentlyDiscovered
    case forgottenFavorites
    case mostPlayed
    case recentlyAdded
    case rediscover
    case favoriteArtists
    case onRepeat
    case unplayedLibrary
    case offlineFavorites
}

public struct AutomaticCollection: Identifiable, Hashable, Sendable {
    public var id: String { type.rawValue }
    public var type: AutomaticCollectionType
    public var title: String
    public var subtitle: String
    public var songs: [Song]

    public init(type: AutomaticCollectionType, title: String, subtitle: String, songs: [Song]) {
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.songs = songs
    }
}

public enum IntelligentMixType: String, Codable, CaseIterable, Sendable {
    case dailyMix
    case discoveryMix
    case favoritesMix
    case rediscoveryMix
    case artistMix
    case genreMix
    case recentlyPlayedMix
    case lateNightMix
    case focusMix
    case workoutMix
    case relaxationMix
}

public struct IntelligentMix: Identifiable, Hashable, Sendable {
    public var id: String
    public var type: IntelligentMixType
    public var title: String
    public var subtitle: String
    public var songs: [Song]
    public var seedArtists: [String]

    public init(
        id: String? = nil,
        type: IntelligentMixType,
        title: String,
        subtitle: String,
        songs: [Song],
        seedArtists: [String] = []
    ) {
        self.id = id ?? type.rawValue
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.songs = songs
        self.seedArtists = seedArtists
    }
}

/**
 * Generates automatic collections and personalized mixes strictly from real
 * listening history, likes, downloads, skips, and optional provider tracks.
 */
public enum RecommendationEngine {
    private struct TrackSignals {
        let song: Song
        var playCount: Int = 0
        var recentPlayCount: Int = 0
        var skipCount: Int = 0
        var lastPlayed: Date?
        var firstPlayed: Date?
        var dateAdded: Date?
        var isLiked: Bool = false
        var isDownloaded: Bool = false
    }

    public static func generateCollections(
        from store: LibraryStore,
        now: Date = Date(),
        limitPerCollection: Int = 25
    ) -> [AutomaticCollection] {
        let signals = buildSignals(from: store, now: now)
        guard !signals.isEmpty else { return [] }

        let thirtyDaysAgo = now.addingTimeInterval(-30 * 86_400)
        let fourteenDaysAgo = now.addingTimeInterval(-14 * 86_400)
        var collections: [AutomaticCollection] = []

        func add(_ type: AutomaticCollectionType, _ title: String, _ subtitle: String, _ songs: [Song]) {
            let trimmed = Array(songs.prefix(limitPerCollection))
            guard !trimmed.isEmpty else { return }
            collections.append(AutomaticCollection(type: type, title: title, subtitle: subtitle, songs: trimmed))
        }

        // 1. Heavy Rotation (high recent plays, low skip ratio)
        let heavyRotation = signals.values
            .filter { $0.recentPlayCount >= 2 }
            .sorted {
                let s1 = Double($0.recentPlayCount) - Double($0.skipCount) * 0.5
                let s2 = Double($1.recentPlayCount) - Double($1.skipCount) * 0.5
                return s1 > s2
            }
            .map(\.song)
        add(.heavyRotation, "Heavy Rotation", "Your most-played tracks over the last two weeks", heavyRotation)

        // 2. Recently Discovered (first played within 14 days)
        let recentlyDiscovered = signals.values
            .filter { ($0.firstPlayed ?? .distantPast) >= fourteenDaysAgo }
            .sorted { ($0.firstPlayed ?? .distantPast) > ($1.firstPlayed ?? .distantPast) }
            .map(\.song)
        add(.recentlyDiscovered, "Recently Discovered", "New additions to your listening history", recentlyDiscovered)

        // 3. Forgotten Favorites (liked or played >= 2 times, not played in 30+ days)
        let forgottenFavorites = signals.values
            .filter { ($0.isLiked || $0.playCount >= 2) && ($0.lastPlayed ?? .distantPast) < thirtyDaysAgo && $0.playCount > 0 }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        add(.forgottenFavorites, "Forgotten Favorites", "Tracks you loved that haven't played lately", forgottenFavorites)

        // 4. Most Played (all-time play count)
        let mostPlayed = signals.values
            .filter { $0.playCount > 0 }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        add(.mostPlayed, "Most Played", "Your all-time top tracks", mostPlayed)

        // 5. Recently Added (by dateAdded)
        let recentlyAdded = signals.values
            .filter { $0.dateAdded != nil }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
            .map(\.song)
        add(.recentlyAdded, "Recently Added", "Latest songs added to your library", recentlyAdded)

        // 6. Rediscover (played before, not in last 14 days)
        let rediscover = signals.values
            .filter { $0.playCount >= 1 && ($0.lastPlayed ?? .distantPast) < fourteenDaysAgo }
            .sorted { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }
            .map(\.song)
        add(.rediscover, "Rediscover", "Tracks waiting for another listen", rediscover)

        // 7. Favorite Artists (tracks from top 3 most-played/liked artists)
        let topArtists = rankedArtists(from: signals.values).prefix(3).map(\.artist)
        let topArtistSet = Set(topArtists)
        let favoriteArtistsSongs = signals.values
            .filter { topArtistSet.contains($0.song.artist) }
            .sorted { ($0.playCount + ($0.isLiked ? 2 : 0)) > ($1.playCount + ($1.isLiked ? 2 : 0)) }
            .map(\.song)
        add(.favoriteArtists, "Favorite Artists", topArtists.joined(separator: ", "), favoriteArtistsSongs)

        // 8. On Repeat (most played in last 7 days)
        let onRepeat = signals.values
            .filter { $0.recentPlayCount >= 1 }
            .sorted { $0.recentPlayCount > $1.recentPlayCount }
            .map(\.song)
        add(.onRepeat, "On Repeat", "Songs you keep coming back to", onRepeat)

        // 9. Unplayed Library (in library/liked/playlists/downloads, 0 plays)
        let unplayed = signals.values
            .filter { $0.playCount == 0 }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
            .map(\.song)
        add(.unplayedLibrary, "Unplayed Library", "Saved songs you haven't played yet", unplayed)

        // 10. Offline Favorites (downloaded + liked or played)
        let offlineFavorites = signals.values
            .filter { $0.isDownloaded && ($0.isLiked || $0.playCount > 0) }
            .sorted { ($0.playCount + ($0.isLiked ? 3 : 0)) > ($1.playCount + ($1.isLiked ? 3 : 0)) }
            .map(\.song)
        add(.offlineFavorites, "Offline Favorites", "Your favorite downloaded tracks", offlineFavorites)

        return collections
    }

    public static func generateMixes(
        from store: LibraryStore,
        candidateTracks: [Song] = [],
        now: Date = Date(),
        limitPerMix: Int = 25
    ) -> [IntelligentMix] {
        let signals = buildSignals(from: store, now: now)
        let libraryIds = Set(signals.keys)
        let topArtists = rankedArtists(from: signals.values)
        var mixes: [IntelligentMix] = []

        func addMix(
            id: String? = nil,
            type: IntelligentMixType,
            title: String,
            subtitle: String,
            songs: [Song],
            seedArtists: [String] = []
        ) {
            var seen = Set<String>()
            let unique = songs.filter { seen.insert($0.videoId).inserted }.prefix(limitPerMix)
            let array = Array(unique)
            guard !array.isEmpty else { return }
            mixes.append(IntelligentMix(id: id, type: type, title: title, subtitle: subtitle, songs: array, seedArtists: seedArtists))
        }

        // 1. Daily Mix: blend of top played + liked + candidate tracks by favorite artists
        let favoriteArtistSet = Set(topArtists.prefix(5).map(\.artist))
        let dailyFromLibrary = signals.values
            .sorted { ($0.playCount * 2 + ($0.isLiked ? 3 : 0) - $0.skipCount) > ($1.playCount * 2 + ($1.isLiked ? 3 : 0) - $1.skipCount) }
            .map(\.song)
        let dailyCandidates = candidateTracks.filter { favoriteArtistSet.contains($0.artist) }
        addMix(
            type: .dailyMix,
            title: "Daily Mix",
            subtitle: "A tailored blend from your library and favorite artists",
            songs: dailyFromLibrary + dailyCandidates,
            seedArtists: Array(topArtists.prefix(3).map(\.artist))
        )

        // 2. Discovery Mix: unplayed library + candidate tracks not yet in history
        let playedIds = Set(signals.values.filter { $0.playCount > 0 }.map(\.song.videoId))
        let unplayedLibrary = signals.values.filter { $0.playCount == 0 }.map(\.song)
        let freshCandidates = candidateTracks.filter { !playedIds.contains($0.videoId) }
        addMix(
            type: .discoveryMix,
            title: "Discovery Mix",
            subtitle: "Fresh tracks and unplayed gems",
            songs: freshCandidates + unplayedLibrary
        )

        // 3. Favorites Mix: liked songs + top played
        let favorites = signals.values
            .filter { $0.isLiked || $0.playCount >= 3 }
            .sorted { ($0.isLiked ? 10 : 0) + $0.playCount > ($1.isLiked ? 10 : 0) + $1.playCount }
            .map(\.song)
        addMix(
            type: .favoritesMix,
            title: "Favorites Mix",
            subtitle: "Songs you've liked and played most",
            songs: favorites
        )

        // 4. Rediscovery Mix: tracks not played in 14+ days
        let fourteenDaysAgo = now.addingTimeInterval(-14 * 86_400)
        let rediscovery = signals.values
            .filter { $0.playCount > 0 && ($0.lastPlayed ?? .distantPast) < fourteenDaysAgo }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        addMix(
            type: .rediscoveryMix,
            title: "Rediscovery Mix",
            subtitle: "Throwbacks from your listening history",
            songs: rediscovery
        )

        // 5. Artist Mix (for top artist)
        if let topArtist = topArtists.first {
            let artistSongs = (signals.values.map(\.song) + candidateTracks).filter {
                $0.artist.caseInsensitiveCompare(topArtist.artist) == .orderedSame
            }
            addMix(
                id: "artistMix-\(topArtist.artist.lowercased())",
                type: .artistMix,
                title: "\(topArtist.artist) Mix",
                subtitle: "Featuring \(topArtist.artist)",
                songs: artistSongs,
                seedArtists: [topArtist.artist]
            )
        }

        // 6. Genre Mix (most frequent genre in library/candidates)
        let allWithGenre = (signals.values.map(\.song) + candidateTracks).filter { ($0.genre ?? "").isEmpty == false }
        let genreCounts = Dictionary(grouping: allWithGenre, by: { $0.genre! }).mapValues(\.count)
        if let topGenre = genreCounts.max(by: { $0.value < $1.value })?.key {
            let genreSongs = allWithGenre.filter { $0.genre?.caseInsensitiveCompare(topGenre) == .orderedSame }
            addMix(
                id: "genreMix-\(topGenre.lowercased())",
                type: .genreMix,
                title: "\(topGenre) Mix",
                subtitle: "Curated \(topGenre) tracks from your collection",
                songs: genreSongs
            )
        }

        // 7. Recently Played Mix
        let recent = store.recentSongs(limit: limitPerMix)
        addMix(
            type: .recentlyPlayedMix,
            title: "Recently Played Mix",
            subtitle: "Pick up right where you left off",
            songs: recent
        )

        // 8. Late Night Mix (tracks played between 21:00 and 05:00)
        let calendar = Calendar.current
        let lateNightIds = Set(store.history.filter { record in
            let hour = calendar.component(.hour, from: record.playedAt)
            return hour >= 21 || hour < 5
        }.map(\.song.videoId))
        let lateNightSongs = signals.values.filter { lateNightIds.contains($0.song.videoId) }.map(\.song)
        addMix(
            type: .lateNightMix,
            title: "Late Night Mix",
            subtitle: "Tracks from your late-night listening sessions",
            songs: lateNightSongs
        )

        // 9. Focus Mix (longer or low-skip tracks >= 3.5 min)
        let focusSongs = signals.values
            .filter { $0.skipCount == 0 && ($0.song.durationMs == 0 || $0.song.durationMs >= 210_000) }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        addMix(
            type: .focusMix,
            title: "Focus Mix",
            subtitle: "Uninterrupted tracks with zero skips",
            songs: focusSongs
        )

        // 10. Workout Mix (upbeat/short-to-medium high-replay tracks <= 4.5 min)
        let workoutSongs = signals.values
            .filter { $0.playCount >= 1 && ($0.song.durationMs == 0 || $0.song.durationMs <= 270_000) }
            .sorted { $0.recentPlayCount > $1.recentPlayCount }
            .map(\.song)
        addMix(
            type: .workoutMix,
            title: "Workout Mix",
            subtitle: "High-replay tracks to keep your pace",
            songs: workoutSongs
        )

        // 11. Relaxation Mix (downloaded or liked low-skip tracks)
        let relaxSongs = signals.values
            .filter { ($0.isLiked || $0.isDownloaded) && $0.skipCount <= 1 && libraryIds.contains($0.song.videoId) }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        addMix(
            type: .relaxationMix,
            title: "Relaxation Mix",
            subtitle: "Easygoing favorites from your library",
            songs: relaxSongs
        )

        return mixes
    }

    // MARK: Signal Aggregation

    private static func buildSignals(from store: LibraryStore, now: Date) -> [String: TrackSignals] {
        var map: [String: TrackSignals] = [:]
        let fourteenDaysAgo = now.addingTimeInterval(-14 * 86_400)

        for song in store.allLibrarySongs() {
            var sig = TrackSignals(song: song)
            sig.dateAdded = store.dateAdded(for: song.videoId)
            map[song.videoId] = sig
        }

        for song in store.liked {
            map[song.videoId, default: TrackSignals(song: song)].isLiked = true
        }
        for d in store.downloads {
            map[d.song.videoId, default: TrackSignals(song: d.song)].isDownloaded = true
        }
        for record in store.history {
            let vid = record.song.videoId
            var sig = map[vid] ?? TrackSignals(song: record.song)
            sig.playCount += 1
            if record.playedAt >= fourteenDaysAgo {
                sig.recentPlayCount += 1
            }
            if sig.lastPlayed == nil || record.playedAt > sig.lastPlayed! {
                sig.lastPlayed = record.playedAt
            }
            if sig.firstPlayed == nil || record.playedAt < sig.firstPlayed! {
                sig.firstPlayed = record.playedAt
            }
            map[vid] = sig
        }
        for skip in store.skips {
            if var sig = map[skip.videoId] {
                sig.skipCount += 1
                map[skip.videoId] = sig
            }
        }
        return map
    }

    private static func rankedArtists<C: Collection>(from signals: C) -> [(artist: String, score: Int)] where C.Element == TrackSignals {
        var scores: [String: Int] = [:]
        for sig in signals {
            let artist = sig.song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artist.isEmpty else { continue }
            scores[artist, default: 0] += sig.playCount * 2 + (sig.isLiked ? 3 : 0)
        }
        return scores.map { ($0.key, $0.value) }.sorted { $0.score > $1.score }
    }
}
