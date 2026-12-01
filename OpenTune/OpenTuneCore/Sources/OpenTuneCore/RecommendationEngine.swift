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

public struct AutomaticCollection: Codable, Identifiable, Hashable, Sendable {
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
    case recommendedForYou
    case activityMix
    case artistRadioMix
    case genreExplorerMix
}

public struct IntelligentMix: Codable, Identifiable, Hashable, Sendable {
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedType = try c.decode(IntelligentMixType.self, forKey: .type)
        type = decodedType
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? decodedType.rawValue
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        songs = try c.decodeIfPresent([Song].self, forKey: .songs) ?? []
        seedArtists = try c.decodeIfPresent([String].self, forKey: .seedArtists) ?? []
    }
}

public protocol RecommendationCatalogSource: Sendable {
    func radio(after song: Song) async throws -> [Song]
    func searchSongs(_ query: String) async throws -> [Song]
    func searchSongCatalog(_ query: String) async throws -> [Song]
}

public extension RecommendationCatalogSource {
    func searchSongCatalog(_ query: String) async throws -> [Song] {
        try await searchSongs(query)
    }
}

public struct InnertubeRecommendationSource: RecommendationCatalogSource {
    public init() {}

    public func radio(after song: Song) async throws -> [Song] {
        try await MusicRepository.radio(after: song)
    }

    public func searchSongs(_ query: String) async throws -> [Song] {
        try await MusicCatalogSearch.shared.songs(query)
    }

    public func searchSongCatalog(_ query: String) async throws -> [Song] {
        if let page = try? await MusicCatalogSearch.shared.page(query, params: MusicCatalogSearch.songsParams) {
            let songs = MusicCatalogSearch.songs(from: page.results)
            if !songs.isEmpty { return songs }
        }
        try Task.checkCancellation()
        return try await searchSongs(query)
    }
}

public struct ListeningTasteProfile: Sendable {
    public enum TimeWindow: String, Sendable {
        case morning
        case afternoon
        case evening
        case lateNight

        public var playlistTitle: String {
            switch self {
            case .morning: return "Morning Commute"
            case .afternoon: return "Afternoon Flow"
            case .evening: return "Evening Unwind"
            case .lateNight: return "Late Night Discovery"
            }
        }

        public var searchMood: String {
            switch self {
            case .morning: return "upbeat morning indie pop"
            case .afternoon: return "focus groove instrumental"
            case .evening: return "chill evening soul"
            case .lateNight: return "late night ambient lo-fi"
            }
        }
    }

    public var topArtists: [(artist: String, score: Int)]
    public var topGenres: [(genre: String, count: Int)]
    public var seedSongs: [Song]
    public var lateNightSeedSongs: [Song]
    public var workoutSeedSongs: [Song]
    public var focusSeedSongs: [Song]
    public var dominantTimeWindow: TimeWindow
    public var ownedVideoIds: Set<String>
    public var ownedDuplicateKeys: Set<String>
    public var skippedVideoIds: Set<String>

    public init(
        topArtists: [(artist: String, score: Int)],
        topGenres: [(genre: String, count: Int)],
        seedSongs: [Song],
        lateNightSeedSongs: [Song],
        workoutSeedSongs: [Song],
        focusSeedSongs: [Song],
        dominantTimeWindow: TimeWindow,
        ownedVideoIds: Set<String>,
        ownedDuplicateKeys: Set<String>,
        skippedVideoIds: Set<String>
    ) {
        self.topArtists = topArtists
        self.topGenres = topGenres
        self.seedSongs = seedSongs
        self.lateNightSeedSongs = lateNightSeedSongs
        self.workoutSeedSongs = workoutSeedSongs
        self.focusSeedSongs = focusSeedSongs
        self.dominantTimeWindow = dominantTimeWindow
        self.ownedVideoIds = ownedVideoIds
        self.ownedDuplicateKeys = ownedDuplicateKeys
        self.skippedVideoIds = skippedVideoIds
    }
}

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

        let topTracks = signals.values
            .filter { $0.recentPlayCount >= 2 }
            .sorted { $0.recentPlayCount > $1.recentPlayCount }
            .prefix(20)
            .map(\.song)
        add(.heavyRotation, "Top Tracks", "Your most-played tracks over the last two weeks", topTracks)

        let recentlyDiscovered = signals.values
            .filter { ($0.firstPlayed ?? .distantPast) >= fourteenDaysAgo }
            .sorted { ($0.firstPlayed ?? .distantPast) > ($1.firstPlayed ?? .distantPast) }
            .map(\.song)
        add(.recentlyDiscovered, "Recently Discovered", "New additions to your listening history", recentlyDiscovered)

        let forgottenFavorites = signals.values
            .filter { ($0.isLiked || $0.playCount >= 2) && ($0.lastPlayed ?? .distantPast) < thirtyDaysAgo && $0.playCount > 0 }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        add(.forgottenFavorites, "Forgotten Favorites", "Tracks you loved that haven't played lately", forgottenFavorites)

        let mostPlayed = signals.values
            .filter { $0.playCount > 0 }
            .sorted { $0.playCount > $1.playCount }
            .map(\.song)
        add(.mostPlayed, "Most Played", "Your all-time top tracks", mostPlayed)

        let recentlyAdded = signals.values
            .filter { $0.dateAdded != nil }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
            .map(\.song)
        add(.recentlyAdded, "Recently Added", "Latest songs added to your library", recentlyAdded)

        let rediscover = signals.values
            .filter { $0.playCount >= 1 && ($0.lastPlayed ?? .distantPast) < fourteenDaysAgo }
            .sorted { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }
            .map(\.song)
        add(.rediscover, "Rediscover", "Tracks waiting for another listen", rediscover)

        let topArtists = rankedArtists(from: signals.values).prefix(3).map(\.artist)
        let topArtistSet = Set(topArtists)
        let favoriteArtistsSongs = signals.values
            .filter { topArtistSet.contains($0.song.artist) }
            .sorted { ($0.playCount + ($0.isLiked ? 2 : 0)) > ($1.playCount + ($1.isLiked ? 2 : 0)) }
            .map(\.song)
        add(.favoriteArtists, "Favorite Artists", topArtists.joined(separator: ", "), favoriteArtistsSongs)

        let onRepeat = signals.values
            .filter { $0.recentPlayCount >= 1 }
            .sorted { $0.recentPlayCount > $1.recentPlayCount }
            .map(\.song)
        add(.onRepeat, "On Repeat", "Songs you keep coming back to", onRepeat)

        let unplayed = signals.values
            .filter { $0.playCount == 0 }
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
            .map(\.song)
        add(.unplayedLibrary, "Unplayed Library", "Saved songs you haven't played yet", unplayed)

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

        let playedIds = Set(signals.values.filter { $0.playCount > 0 }.map(\.song.videoId))
        let ownedKeys = Set(signals.values.map { LibraryDuplicates.key(for: $0.song) })
        let unplayedLibrary = signals.values.filter { $0.playCount == 0 }.map(\.song)
        let freshCandidates = candidateTracks.filter { song in
            guard !libraryIds.contains(song.videoId), !playedIds.contains(song.videoId) else { return false }
            let key = LibraryDuplicates.key(for: song)
            return key.hasSuffix("\u{1F}") || !ownedKeys.contains(key)
        }
        addMix(
            type: .discoveryMix,
            title: "Discovery Mix",
            subtitle: freshCandidates.isEmpty ? "Unplayed gems in your library" : "Fresh tracks you haven't heard yet",
            songs: freshCandidates.isEmpty ? unplayedLibrary : freshCandidates
        )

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

        let recent = store.recentSongs(limit: limitPerMix)
        addMix(
            type: .recentlyPlayedMix,
            title: "Recently Played Mix",
            subtitle: "Pick up right where you left off",
            songs: recent
        )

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

    public static func buildTasteProfile(from store: LibraryStore, now: Date = Date()) -> ListeningTasteProfile {
        let signals = buildSignals(from: store, now: now)
        let topArtists = rankedArtists(from: signals.values)

        var genreCounts: [String: Int] = [:]
        for sig in signals.values {
            guard let genre = sig.song.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty else { continue }
            genreCounts[genre, default: 0] += max(1, sig.playCount + (sig.isLiked ? 2 : 0))
        }
        let topGenres = genreCounts.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }

        let ownedSongs = store.allLibrarySongs()
        let ownedVideoIds = Set(ownedSongs.map(\.videoId))
        let ownedDuplicateKeys = Set(ownedSongs.map { LibraryDuplicates.key(for: $0) }.filter { !$0.hasSuffix("\u{1F}") })
        let skippedVideoIds = Set(store.skips.map(\.videoId))

        let rankedSignals = signals.values
            .filter { !$0.song.isLocalTrack && !$0.song.videoId.isEmpty && !skippedVideoIds.contains($0.song.videoId) }
            .sorted {
                let s1 = $0.playCount * 2 + $0.recentPlayCount * 2 + ($0.isLiked ? 4 : 0) - $0.skipCount * 2
                let s2 = $1.playCount * 2 + $1.recentPlayCount * 2 + ($1.isLiked ? 4 : 0) - $1.skipCount * 2
                return s1 > s2
            }

        var seedSongs: [Song] = []
        var seenSeedArtists = Set<String>()
        for sig in rankedSignals {
            let artistKey = sig.song.artist.lowercased()
            if seenSeedArtists.insert(artistKey).inserted {
                seedSongs.append(sig.song)
                if seedSongs.count >= 5 { break }
            }
        }
        if seedSongs.count < 5 {
            for sig in rankedSignals where !seedSongs.contains(where: { $0.videoId == sig.song.videoId }) {
                seedSongs.append(sig.song)
                if seedSongs.count >= 5 { break }
            }
        }

        let calendar = Calendar.current
        var windowCounts: [ListeningTasteProfile.TimeWindow: Int] = [:]
        var lateNightIds = Set<String>()
        for record in store.history {
            let hour = calendar.component(.hour, from: record.playedAt)
            let window = timeWindow(forHour: hour)
            windowCounts[window, default: 0] += 1
            if window == .lateNight {
                lateNightIds.insert(record.song.videoId)
            }
        }

        let currentHour = calendar.component(.hour, from: now)
        let dominantTimeWindow = windowCounts.max(by: { $0.value < $1.value })?.key ?? timeWindow(forHour: currentHour)

        let lateNightSeeds = rankedSignals.filter { lateNightIds.contains($0.song.videoId) }.map(\.song)
        let workoutSeeds = rankedSignals
            .filter { $0.playCount >= 1 && ($0.song.durationMs == 0 || $0.song.durationMs <= 270_000) }
            .map(\.song)
        let focusSeeds = rankedSignals
            .filter { $0.skipCount == 0 && ($0.song.durationMs == 0 || $0.song.durationMs >= 210_000) }
            .map(\.song)

        return ListeningTasteProfile(
            topArtists: topArtists,
            topGenres: topGenres,
            seedSongs: seedSongs,
            lateNightSeedSongs: Array(lateNightSeeds.prefix(3)),
            workoutSeedSongs: Array(workoutSeeds.prefix(3)),
            focusSeedSongs: Array(focusSeeds.prefix(3)),
            dominantTimeWindow: dominantTimeWindow,
            ownedVideoIds: ownedVideoIds,
            ownedDuplicateKeys: ownedDuplicateKeys,
            skippedVideoIds: skippedVideoIds
        )
    }

    private static func timeWindow(forHour hour: Int) -> ListeningTasteProfile.TimeWindow {
        switch hour {
        case 5..<12: return .morning
        case 12..<17: return .afternoon
        case 17..<21: return .evening
        default: return .lateNight
        }
    }

    public static func filterNewRecommendations(
        _ candidates: [Song],
        excluding store: LibraryStore,
        now: Date = Date(),
        limit: Int? = nil
    ) -> [Song] {
        let profile = buildTasteProfile(from: store, now: now)
        return filterNewRecommendations(candidates, excluding: profile, limit: limit)
    }

    public static func filterNewRecommendations(
        _ candidates: [Song],
        excluding profile: ListeningTasteProfile,
        limit: Int? = nil
    ) -> [Song] {
        var seenIds = Set<String>()
        var seenKeys = Set<String>()
        var result: [Song] = []

        for song in candidates {
            guard !song.videoId.isEmpty, !song.isLocalTrack else { continue }
            guard !profile.ownedVideoIds.contains(song.videoId),
                  !profile.skippedVideoIds.contains(song.videoId) else { continue }
            guard seenIds.insert(song.videoId).inserted else { continue }

            let dupKey = LibraryDuplicates.key(for: song)
            if !dupKey.hasSuffix("\u{1F}") {
                guard !profile.ownedDuplicateKeys.contains(dupKey),
                      seenKeys.insert(dupKey).inserted else { continue }
            }

            result.append(song)
            if let limit, result.count >= limit { break }
        }
        return result
    }

    public struct FreshCandidatePool: Sendable {
        public var bySeedVideoId: [String: [Song]]
        public var byQuery: [String: [Song]]
        public var rankedAll: [Song]
    }

    public static func fetchFreshCandidates(
        for profile: ListeningTasteProfile,
        source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        maxSeeds: Int = 3,
        maxQueries: Int = 3
    ) async -> FreshCandidatePool {
        let seeds = Array(profile.seedSongs.prefix(maxSeeds))
        var queries: [String] = []
        if let topArtist = profile.topArtists.first?.artist {
            queries.append("\(topArtist) similar artists")
        }
        if let topGenre = profile.topGenres.first?.genre {
            queries.append("\(topGenre) essentials")
        } else if profile.topArtists.count >= 2 {
            queries.append("\(profile.topArtists[1].artist) radio")
        }
        if let topArtist = profile.topArtists.first?.artist {
            queries.append("\(topArtist) \(profile.dominantTimeWindow.searchMood)")
        } else if queries.isEmpty {
            queries.append(profile.dominantTimeWindow.searchMood)
        }
        let uniqueQueries = Array(NSOrderedSet(array: queries).array.compactMap { $0 as? String }.prefix(maxQueries))

        enum FetchResult: Sendable {
            case seed(String, [Song])
            case query(String, [Song])
        }

        var bySeed: [String: [Song]] = [:]
        var byQuery: [String: [Song]] = [:]

        await withTaskGroup(of: FetchResult?.self) { group in
            for seed in seeds {
                group.addTask {
                    guard let tracks = try? await source.radio(after: seed) else { return nil }
                    return .seed(seed.videoId, tracks)
                }
            }
            for query in uniqueQueries {
                group.addTask {
                    guard let tracks = try? await source.searchSongs(query) else { return nil }
                    return .query(query, tracks)
                }
            }
            for await item in group {
                switch item {
                case let .seed(vid, tracks):
                    bySeed[vid] = filterNewRecommendations(tracks, excluding: profile)
                case let .query(q, tracks):
                    byQuery[q] = filterNewRecommendations(tracks, excluding: profile)
                case .none:
                    break
                }
            }
        }

        var interleaved: [Song] = []
        let buckets = seeds.compactMap { bySeed[$0.videoId] } + uniqueQueries.compactMap { byQuery[$0] }
        let maxCount = buckets.map(\.count).max() ?? 0
        for idx in 0..<maxCount {
            for bucket in buckets where idx < bucket.count {
                interleaved.append(bucket[idx])
            }
        }

        let rankedAll = filterNewRecommendations(interleaved, excluding: profile)
        return FreshCandidatePool(bySeedVideoId: bySeed, byQuery: byQuery, rankedAll: rankedAll)
    }

    public static func generatePersonalizedMixes(
        from store: LibraryStore,
        source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        now: Date = Date(),
        limitPerMix: Int = 25
    ) async -> (mixes: [IntelligentMix], freshRecommendations: [Song]) {
        let profile = buildTasteProfile(from: store, now: now)
        let pool = await fetchFreshCandidates(for: profile, source: source)
        let memory = await MusicMemoryStore.shared.snapshot()
        let freshAll = personalize(pool.rankedAll, memory: memory, now: now)

        var personalized: [IntelligentMix] = []
        var usedTypes = Set<IntelligentMixType>()

        func appendMix(
            id: String? = nil,
            type: IntelligentMixType,
            title: String,
            subtitle: String,
            songs: [Song],
            seedArtists: [String] = []
        ) {
            let trimmed = Array(filterNewRecommendations(songs, excluding: profile, limit: limitPerMix))
            guard !trimmed.isEmpty else { return }
            usedTypes.insert(type)
            personalized.append(
                IntelligentMix(id: id, type: type, title: title, subtitle: subtitle, songs: trimmed, seedArtists: seedArtists)
            )
        }

        if !freshAll.isEmpty {
            let topArtistNames = profile.topArtists.prefix(3).map(\.artist)
            let subtitle = topArtistNames.isEmpty
                ? "New tracks picked for your taste"
                : "New tracks inspired by \(topArtistNames.joined(separator: ", "))"
            appendMix(
                type: .recommendedForYou,
                title: "Recommended For You",
                subtitle: subtitle,
                songs: freshAll,
                seedArtists: topArtistNames
            )
        }

        let activitySeeds = profile.dominantTimeWindow == .lateNight && !profile.lateNightSeedSongs.isEmpty
            ? profile.lateNightSeedSongs
            : profile.seedSongs
        let activityRadioSongs = activitySeeds.flatMap { pool.bySeedVideoId[$0.videoId] ?? [] }
        let activityQuerySongs = pool.byQuery.values.flatMap { $0 }
        let activitySongs = activityRadioSongs.isEmpty ? activityQuerySongs : activityRadioSongs
        if !activitySongs.isEmpty {
            appendMix(
                id: "activityMix-\(profile.dominantTimeWindow.rawValue)",
                type: .activityMix,
                title: profile.dominantTimeWindow.playlistTitle,
                subtitle: "Fresh picks tailored to your \(profile.dominantTimeWindow.rawValue == "lateNight" ? "late-night" : profile.dominantTimeWindow.rawValue) listening",
                songs: activitySongs,
                seedArtists: Array(profile.topArtists.prefix(2).map(\.artist))
            )
        }

        if let topArtist = profile.topArtists.first?.artist {
            let matchingSeeds = profile.seedSongs.filter { $0.artist.caseInsensitiveCompare(topArtist) == .orderedSame }
            let seedTracks = matchingSeeds.flatMap { pool.bySeedVideoId[$0.videoId] ?? [] }
            let queryTracks = pool.byQuery.filter { $0.key.localizedCaseInsensitiveContains(topArtist) }.values.flatMap { $0 }
            let combined = seedTracks + queryTracks
            if !combined.isEmpty {
                appendMix(
                    id: "artistRadioMix-\(topArtist.lowercased())",
                    type: .artistRadioMix,
                    title: "More Like \(topArtist)",
                    subtitle: "New tracks related to \(topArtist)",
                    songs: combined,
                    seedArtists: [topArtist]
                )
            }
        }

        if let topGenre = profile.topGenres.first?.genre {
            let genreTracks = pool.byQuery.filter { $0.key.localizedCaseInsensitiveContains(topGenre) }.values.flatMap { $0 }
            if !genreTracks.isEmpty {
                appendMix(
                    id: "genreExplorerMix-\(topGenre.lowercased())",
                    type: .genreExplorerMix,
                    title: "\(topGenre) Explorer",
                    subtitle: "Fresh \(topGenre) tracks not yet in your library",
                    songs: genreTracks
                )
            }
        }

        let standardMixes = generateMixes(from: store, candidateTracks: freshAll, now: now, limitPerMix: limitPerMix)
        for mix in standardMixes {
            if !personalized.contains(where: { $0.id == mix.id }) {
                personalized.append(mix)
            }
        }

        return (personalized, Array(freshAll.prefix(limitPerMix)))
    }

    public static func personalize(_ songs: [Song], memory: MusicMemorySnapshot, now: Date = Date()) -> [Song] {
        guard memory.isEnabled, !memory.isEmpty else { return songs }
        var buckets: [(song: Song, bucket: Int, order: Int)] = []
        buckets.reserveCapacity(songs.count)
        for (order, song) in songs.enumerated() {
            if let track = memory.tracks[song.videoId], track.feedback < 0 { continue }
            if (memory.artistAffinity[MusicMemorySnapshot.artistKey(for: song)] ?? 0) <= -0.6 { continue }
            buckets.append((song, Int((memory.preference(for: song, now: now) * 5).rounded()), order))
        }
        buckets.sort { (lhs: (song: Song, bucket: Int, order: Int), rhs: (song: Song, bucket: Int, order: Int)) -> Bool in
            lhs.bucket == rhs.bucket ? lhs.order < rhs.order : lhs.bucket > rhs.bucket
        }
        return buckets.map(\.song)
    }
}
