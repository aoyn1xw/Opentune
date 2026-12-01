import Foundation

public enum RediscoverCollectionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case forgottenFavorites
    case fromYourPast
    case recentlyRediscovered
    case artistsYouUsedToLove
    case previousObsessions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .forgottenFavorites: return "Forgotten Favorites"
        case .fromYourPast: return "From Your Past"
        case .recentlyRediscovered: return "Recently Rediscovered"
        case .artistsYouUsedToLove: return "Artists You Used to Love"
        case .previousObsessions: return "Your Previous Obsessions"
        }
    }

    public var systemImage: String {
        switch self {
        case .forgottenFavorites: return "heart.circle"
        case .fromYourPast: return "clock.arrow.circlepath"
        case .recentlyRediscovered: return "arrow.uturn.backward.circle"
        case .artistsYouUsedToLove: return "music.microphone.circle"
        case .previousObsessions: return "repeat.circle"
        }
    }
}

public struct RediscoverCollection: Codable, Hashable, Identifiable, Sendable {
    public var kind: RediscoverCollectionKind
    public var subtitle: String
    public var songs: [Song]
    public var artists: [String]

    public var id: String { kind.rawValue }
    public var title: String { kind.title }

    public init(kind: RediscoverCollectionKind, subtitle: String, songs: [Song], artists: [String] = []) {
        self.kind = kind
        self.subtitle = subtitle
        self.songs = songs
        self.artists = artists
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(RediscoverCollectionKind.self, forKey: .kind)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        songs = try c.decodeIfPresent([Song].self, forKey: .songs) ?? []
        artists = try c.decodeIfPresent([String].self, forKey: .artists) ?? []
    }
}

public struct RediscoverLibraryFacts: Sendable {
    public var likedIds: Set<String>
    public var addedDates: [String: Date]
    public var playlistSongs: [String: (song: Song, playlistCreatedAt: Date)]

    public init(
        likedIds: Set<String> = [], addedDates: [String: Date] = [:],
        playlistSongs: [String: (song: Song, playlistCreatedAt: Date)] = [:]
    ) {
        self.likedIds = likedIds
        self.addedDates = addedDates
        self.playlistSongs = playlistSongs
    }

    public init(store: LibraryStore) {
        likedIds = Set(store.liked.map(\.videoId))
        addedDates = store.songAddedDates
        var songs: [String: (song: Song, playlistCreatedAt: Date)] = [:]
        for playlist in store.playlists {
            for song in playlist.songs {
                if let existing = songs[song.videoId], existing.playlistCreatedAt <= playlist.createdAt { continue }
                songs[song.videoId] = (song, playlist.createdAt)
            }
        }
        playlistSongs = songs
    }
}

public struct RediscoverPayload: Codable, Sendable, Equatable {
    public var collections: [RediscoverCollection]
    public var fingerprint: String
    public var generatedAt: Date

    public init(collections: [RediscoverCollection], fingerprint: String, generatedAt: Date) {
        self.collections = collections
        self.fingerprint = fingerprint
        self.generatedAt = generatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collections = try c.decodeIfPresent([RediscoverCollection].self, forKey: .collections) ?? []
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint) ?? ""
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? .distantPast
    }
}

public enum RediscoverGenerator {
    public static let minimumSongs = 3
    public static let maxAge: TimeInterval = 12 * 3_600
    public static let forgottenAfter: TimeInterval = 30 * 86_400
    public static let pastFirstPlayedBefore: TimeInterval = 180 * 86_400
    public static let pastQuietFor: TimeInterval = 60 * 86_400
    public static let rediscoveredWithin: TimeInterval = 14 * 86_400
    public static let artistQuietFor: TimeInterval = 45 * 86_400
    public static let artistMinimumPlays = 5
    public static let obsessionQuietFor: TimeInterval = 21 * 86_400
    public static let obsessionMinimumRepeats = 3

    public static func fingerprint(memory: MusicMemorySnapshot, libraryFingerprint: String, now: Date) -> String {
        let day = Int(now.timeIntervalSince1970 / 86_400)
        return CacheStorage.fnv1a("\(memory.isEnabled)|\(memory.tracks.count)|\(memory.totalPlays / 10)|\(libraryFingerprint)|\(day)")
    }

    public static func needsRefresh(_ payload: RediscoverPayload?, fingerprint: String, now: Date) -> Bool {
        guard let payload else { return true }
        return payload.fingerprint != fingerprint || now.timeIntervalSince(payload.generatedAt) > maxAge
    }

    public static func collections(
        memory: MusicMemorySnapshot, library: RediscoverLibraryFacts = RediscoverLibraryFacts(), now: Date = Date(), limit: Int = 30
    ) -> [RediscoverCollection] {
        guard memory.isEnabled, !memory.tracks.isEmpty else { return [] }
        let tracks = memory.tracks.values.filter { $0.feedback >= 0 && !$0.song.videoId.isEmpty }
        var used = Set<String>()
        var result: [RediscoverCollection] = []

        func enjoyment(_ track: TrackMemory) -> Double {
            Double(track.completions) * 2 + Double(track.plays) + Double(track.repeats)
                + (track.isLiked || library.likedIds.contains(track.song.videoId) ? 4 : 0)
                + Double(track.feedback) * 3 - Double(track.skips) * 1.5
        }

        func ordered(_ candidates: [TrackMemory], by areInOrder: (TrackMemory, TrackMemory) -> Bool) -> [TrackMemory] {
            candidates.sorted { areInOrder($0, $1) || (!areInOrder($1, $0) && $0.song.videoId < $1.song.videoId) }
        }

        func add(_ kind: RediscoverCollectionKind, _ subtitle: String, _ songs: [Song], artists: [String] = [], exclusive: Bool = true) {
            var seen = Set<String>()
            let unique = songs.filter { seen.insert($0.videoId).inserted && (!exclusive || !used.contains($0.videoId)) }
            let trimmed = Array(unique.prefix(limit))
            guard trimmed.count >= minimumSongs else { return }
            if exclusive { used.formUnion(trimmed.map(\.videoId)) }
            result.append(RediscoverCollection(kind: kind, subtitle: subtitle, songs: trimmed, artists: artists))
        }

        let rediscovered = ordered(
            tracks.filter { track in
                guard let at = track.rediscoveredAt else { return false }
                return now.timeIntervalSince(at) <= rediscoveredWithin && at <= now
            }
        ) { ($0.rediscoveredAt ?? .distantPast) > ($1.rediscoveredAt ?? .distantPast) }
        add(.recentlyRediscovered, "Back in your rotation after a long break", rediscovered.map(\.song), exclusive: false)
        let rediscoveredIds = Set(rediscovered.map(\.song.videoId))

        let quiet = tracks.filter { $0.plays > 0 && !rediscoveredIds.contains($0.song.videoId) }

        let obsessions = ordered(
            quiet.filter {
                $0.repeats >= obsessionMinimumRepeats && now.timeIntervalSince($0.lastPlayedAt) >= obsessionQuietFor && $0.skipRate < 0.5
            }
        ) { $0.repeats > $1.repeats }
        add(.previousObsessions, "Songs you once played on repeat", obsessions.map(\.song))

        let forgotten = ordered(
            quiet.filter { track in
                let liked = track.isLiked || library.likedIds.contains(track.song.videoId)
                return (liked || track.completions >= 3 || track.feedback > 0)
                    && track.plays >= 2
                    && track.skipRate < 0.4
                    && now.timeIntervalSince(track.lastPlayedAt) >= forgottenAfter
            }
        ) { enjoyment($0) > enjoyment($1) }
        add(.forgottenFavorites, "Loved, but not played in over a month", forgotten.map(\.song))

        var byArtist: [String: (plays: Int, last: Date, tracks: [TrackMemory])] = [:]
        for track in tracks where track.plays > 0 {
            let key = MusicMemorySnapshot.artistKey(for: track.song)
            guard !key.isEmpty else { continue }
            var entry = byArtist[key] ?? (0, .distantPast, [])
            entry.plays += track.plays
            entry.last = max(entry.last, track.lastPlayedAt)
            entry.tracks.append(track)
            byArtist[key] = entry
        }
        let fadedArtists = byArtist
            .filter { $0.value.plays >= artistMinimumPlays && now.timeIntervalSince($0.value.last) >= artistQuietFor }
            .sorted { $0.value.plays == $1.value.plays ? $0.key < $1.key : $0.value.plays > $1.value.plays }
            .prefix(8)
        var artistSongs: [[Song]] = []
        var artistNames: [String] = []
        for (key, entry) in fadedArtists {
            let best = ordered(entry.tracks.filter { $0.skipRate < 0.5 }) { enjoyment($0) > enjoyment($1) }
            guard !best.isEmpty else { continue }
            artistSongs.append(best.prefix(4).map(\.song))
            artistNames.append(memory.artistNames[key] ?? MusicMemorySnapshot.primaryArtist(best[0].song.artist))
        }
        var interleaved: [Song] = []
        for position in 0..<(artistSongs.map(\.count).max() ?? 0) {
            for songs in artistSongs where position < songs.count { interleaved.append(songs[position]) }
        }
        add(.artistsYouUsedToLove, artistNames.prefix(3).joined(separator: ", "), interleaved, artists: artistNames, exclusive: false)

        var past = ordered(
            quiet.filter {
                let firstKnown = min($0.firstPlayedAt, library.addedDates[$0.song.videoId] ?? .distantFuture)
                return now.timeIntervalSince(firstKnown) >= pastFirstPlayedBefore
                    && now.timeIntervalSince($0.lastPlayedAt) >= pastQuietFor
                    && $0.completions >= 1 && $0.skipRate < 0.5
            }
        ) { $0.firstPlayedAt < $1.firstPlayedAt }.map(\.song)
        let blocked = Set(memory.tracks.values.filter { $0.feedback < 0 || $0.skipRate >= 0.5 }.map(\.song.videoId))
        let olderPlaylistSongs = library.playlistSongs.values
            .filter { entry in
                guard now.timeIntervalSince(entry.playlistCreatedAt) >= pastFirstPlayedBefore, !blocked.contains(entry.song.videoId) else { return false }
                guard let track = memory.tracks[entry.song.videoId], track.plays > 0 else { return false }
                return now.timeIntervalSince(track.lastPlayedAt) >= pastQuietFor && !rediscoveredIds.contains(entry.song.videoId)
            }
            .sorted { $0.playlistCreatedAt == $1.playlistCreatedAt ? $0.song.videoId < $1.song.videoId : $0.playlistCreatedAt < $1.playlistCreatedAt }
            .map(\.song)
        past.append(contentsOf: olderPlaylistSongs)
        add(.fromYourPast, "Played or saved more than six months ago", past)

        let order: [RediscoverCollectionKind] = [
            .forgottenFavorites, .fromYourPast, .recentlyRediscovered, .artistsYouUsedToLove, .previousObsessions,
        ]
        return result.sorted { (order.firstIndex(of: $0.kind) ?? 0) < (order.firstIndex(of: $1.kind) ?? 0) }
    }
}
