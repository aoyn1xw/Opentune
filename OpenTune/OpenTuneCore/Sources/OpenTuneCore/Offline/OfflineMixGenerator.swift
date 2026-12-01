import Foundation

public enum OfflineMixKind: Hashable, Sendable, Codable, Identifiable {
    case personal
    case mood(MoodStationKind)
    case favorites
    case notPlayedLately

    public var id: String {
        switch self {
        case .personal: return "offline-personal"
        case let .mood(mood): return "offline-mood-\(mood.rawValue)"
        case .favorites: return "offline-favorites"
        case .notPlayedLately: return "offline-not-played-lately"
        }
    }

    public var mood: MoodStationKind? {
        if case let .mood(mood) = self { return mood }
        return nil
    }
}

public struct OfflineMix: Codable, Hashable, Sendable, Identifiable {
    public var kind: OfflineMixKind
    public var title: String
    public var subtitle: String
    public var systemImage: String
    public var songs: [Song]

    public var id: String { kind.id }

    public init(kind: OfflineMixKind, title: String, subtitle: String, systemImage: String, songs: [Song]) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.songs = songs
    }
}

public struct OfflineMixInput: Sendable {
    public var tracks: [VerifiedLocalTrack]
    public var memory: MusicMemorySnapshot
    public var playCounts: [String: Int]
    public var lastPlayed: [String: Date]
    public var likedIds: Set<String>
    public var analysis: [String: TrackAudioAnalysis]
    public var now: Date

    public init(
        tracks: [VerifiedLocalTrack],
        memory: MusicMemorySnapshot = .empty,
        playCounts: [String: Int] = [:],
        lastPlayed: [String: Date] = [:],
        likedIds: Set<String> = [],
        analysis: [String: TrackAudioAnalysis] = [:],
        now: Date = Date()
    ) {
        self.tracks = tracks
        self.memory = memory
        self.playCounts = playCounts
        self.lastPlayed = lastPlayed
        self.likedIds = likedIds
        self.analysis = analysis
        self.now = now
    }

    public init(
        tracks: [VerifiedLocalTrack],
        memory: MusicMemorySnapshot = .empty,
        history: [PlayRecord],
        likedIds: Set<String> = [],
        analysis: [String: TrackAudioAnalysis] = [:],
        now: Date = Date()
    ) {
        var counts: [String: Int] = [:]
        var last: [String: Date] = [:]
        for record in history {
            let id = record.song.videoId
            counts[id, default: 0] += 1
            if let known = last[id] {
                if record.playedAt > known { last[id] = record.playedAt }
            } else {
                last[id] = record.playedAt
            }
        }
        self.init(tracks: tracks, memory: memory, playCounts: counts, lastPlayed: last, likedIds: likedIds, analysis: analysis, now: now)
    }
}

public enum OfflineMixGenerator {
    public static let minimumSongs = 5
    public static let maximumSongs = 40
    public static let moodThreshold = 0.55
    public static let favoritePlayCount = 3
    public static let notPlayedLatelyInterval: TimeInterval = 30 * 24 * 3600

    public typealias MoodScore = @Sendable (_ mood: MoodStationKind, _ song: Song) -> Double

    private struct Signal {
        var song: Song
        var plays: Int
        var lastPlayed: Date?
        var liked: Bool
        var feedback: Int
        var preference: Double
        var jitter: Double
        var artistKey: String
    }

    public static func generate(
        input: OfflineMixInput,
        mood: MoodStationKind? = nil,
        intelligentShuffle: Bool = false,
        seed: UInt64,
        moodScore: MoodScore? = nil
    ) -> [OfflineMix] {
        var rng = SeededRandomNumberGenerator(seed: seed)
        return generate(input: input, mood: mood, intelligentShuffle: intelligentShuffle, moodScore: moodScore, using: &rng)
    }

    public static func generate<R: RandomNumberGenerator>(
        input: OfflineMixInput,
        mood: MoodStationKind? = nil,
        intelligentShuffle: Bool = false,
        moodScore: MoodScore? = nil,
        using rng: inout R
    ) -> [OfflineMix] {
        let signals = buildSignals(input, using: &rng)
        guard signals.count >= minimumSongs else { return [] }
        let scorer = moodScore ?? defaultMoodScore(input)
        let kinds: [OfflineMixKind] = mood.map { [.mood($0)] }
            ?? ([.personal] + MoodStationKind.allCases.map(OfflineMixKind.mood) + [.favorites, .notPlayedLately])
        return kinds.compactMap { build($0, signals: signals, input: input, intelligentShuffle: intelligentShuffle, moodScore: scorer) }
    }

    public static func mix(
        _ kind: OfflineMixKind,
        input: OfflineMixInput,
        intelligentShuffle: Bool = false,
        seed: UInt64,
        moodScore: MoodScore? = nil
    ) -> OfflineMix? {
        var rng = SeededRandomNumberGenerator(seed: seed)
        let signals = buildSignals(input, using: &rng)
        guard signals.count >= minimumSongs else { return nil }
        return build(kind, signals: signals, input: input, intelligentShuffle: intelligentShuffle, moodScore: moodScore ?? defaultMoodScore(input))
    }

    public static func order(_ songs: [Song], intelligent: Bool, memory: MusicMemorySnapshot, now: Date = Date()) -> [Song] {
        guard intelligent, songs.count > 1 else { return songs }
        let ordered = IntelligentShuffle.order(songs, after: nil, memory: memory, now: now)
        guard ordered.count == songs.count, Set(ordered.map(\.videoId)) == Set(songs.map(\.videoId)) else { return songs }
        return ordered
    }

    public static func spreadArtists(_ songs: [Song]) -> [Song] {
        guard songs.count > 2 else { return songs }
        var remaining = songs
        var result: [Song] = []
        result.reserveCapacity(songs.count)
        var previous: String?
        while !remaining.isEmpty {
            let index = remaining.firstIndex { artistKey($0.artist) != previous } ?? 0
            let next = remaining.remove(at: index)
            previous = artistKey(next.artist)
            result.append(next)
        }
        return result
    }

    public static func usesMemory(_ memory: MusicMemorySnapshot) -> Bool {
        memory.isEnabled && !memory.tracks.isEmpty
    }

    static func artistKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func defaultMoodScore(_ input: OfflineMixInput) -> MoodScore {
        let analysis = input.analysis
        let memory = input.memory
        let now = input.now
        return { mood, song in
            mood.localScore(for: song, analysis: analysis[song.videoId], memory: memory, now: now)
        }
    }

    private static func buildSignals<R: RandomNumberGenerator>(_ input: OfflineMixInput, using rng: inout R) -> [Signal] {
        let useMemory = usesMemory(input.memory)
        var seen = Set<String>()
        var signals: [Signal] = []
        signals.reserveCapacity(input.tracks.count)
        for track in input.tracks.sorted(by: { $0.song.videoId < $1.song.videoId }) {
            let song = track.song
            guard !song.videoId.isEmpty, seen.insert(song.videoId).inserted else { continue }
            let remembered = useMemory ? input.memory.tracks[song.videoId] : nil
            let localLast = input.lastPlayed[song.videoId]
            let rememberedLast = (remembered?.plays ?? 0) > 0 ? remembered?.lastPlayedAt : nil
            let lastPlayed: Date? = switch (localLast, rememberedLast) {
            case let (a?, b?): max(a, b)
            case let (a?, nil): a
            case let (nil, b?): b
            case (nil, nil): nil
            }
            signals.append(Signal(
                song: song,
                plays: max(input.playCounts[song.videoId] ?? 0, remembered?.plays ?? 0),
                lastPlayed: lastPlayed,
                liked: input.likedIds.contains(song.videoId),
                feedback: remembered?.feedback ?? 0,
                preference: useMemory ? min(1, max(0, input.memory.preference(for: song, now: input.now))) : 0.5,
                jitter: Double.random(in: 0..<1, using: &rng),
                artistKey: artistKey(song.artist)
            ))
        }
        return signals
    }

    private static func personalScore(_ signal: Signal, now: Date) -> Double {
        let affinity: Double = min(1, log2(1 + Double(signal.plays)) / 5)
        let rest: Double
        if let last = signal.lastPlayed {
            rest = min(1, max(0, now.timeIntervalSince(last) / (24 * 3600)))
        } else {
            rest = 0.6
        }
        let liked: Double = signal.liked ? 0.15 : 0
        let feedback: Double = 0.15 * Double(signal.feedback)
        var score: Double = 0.4 * signal.preference
        score += 0.25 * affinity
        score += liked
        score += 0.1 * rest
        score += feedback
        score += 0.08 * signal.jitter
        return score
    }

    private static func build(
        _ kind: OfflineMixKind,
        signals: [Signal],
        input: OfflineMixInput,
        intelligentShuffle: Bool,
        moodScore: MoodScore
    ) -> OfflineMix? {
        let now = input.now
        let ranked: [(signal: Signal, score: Double)]
        let title: String
        let subtitle: String
        let systemImage: String

        switch kind {
        case .personal:
            ranked = signals.filter { $0.feedback >= 0 }.map { ($0, personalScore($0, now: now)) }
            title = "Offline Mix"
            subtitle = usesMemory(input.memory) ? "Picked from your downloads with Music Memory" : "Picked from your downloads and listening history"
            systemImage = "arrow.down.circle.fill"
        case let .mood(mood):
            ranked = signals.compactMap { signal in
                guard signal.feedback >= 0 else { return nil }
                let score = moodScore(mood, signal.song)
                guard score.isFinite, score >= moodThreshold else { return nil }
                let fit: Double = 0.7 * min(1, score)
                return (signal, fit + 0.3 * personalScore(signal, now: now))
            }
            title = "\(mood.title) Offline"
            subtitle = "Downloaded songs that fit \(mood.title)"
            systemImage = mood.systemImage
        case .favorites:
            ranked = signals
                .filter { $0.feedback >= 0 && ($0.liked || $0.feedback > 0 || $0.plays >= favoritePlayCount) }
                .map { signal in
                    let liked: Double = signal.liked ? 3 : 0
                    let score: Double = Double(signal.plays) + liked + Double(signal.feedback) * 2 + 0.5 * signal.jitter
                    return (signal, score)
                }
            title = "Offline Favorites"
            subtitle = "Your most loved downloaded songs"
            systemImage = "heart.fill"
        case .notPlayedLately:
            ranked = signals.compactMap { signal in
                guard signal.feedback >= 0 else { return nil }
                guard let last = signal.lastPlayed else { return (signal, 0.5 * signal.jitter) }
                let idle = now.timeIntervalSince(last)
                guard idle >= notPlayedLatelyInterval else { return nil }
                let age: Double = min(1, idle / (365 * 24 * 3600))
                return (signal, 1 + age + 0.2 * signal.jitter)
            }
            title = "Not Played Lately"
            subtitle = "Downloads you haven't heard in a while"
            systemImage = "clock.arrow.circlepath"
        }

        guard ranked.count >= minimumSongs else { return nil }
        let sorted = ranked.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.signal.song.videoId < $1.signal.song.videoId
        }
        let limit = min(maximumSongs, sorted.count)
        let artistCap = max(3, limit / 4)
        var perArtist: [String: Int] = [:]
        var picked: [Song] = []
        var overflow: [Song] = []
        picked.reserveCapacity(limit)
        for entry in sorted {
            if perArtist[entry.signal.artistKey, default: 0] < artistCap {
                perArtist[entry.signal.artistKey, default: 0] += 1
                picked.append(entry.signal.song)
            } else {
                overflow.append(entry.signal.song)
            }
            if picked.count == limit { break }
        }
        if picked.count < limit {
            picked.append(contentsOf: overflow.prefix(limit - picked.count))
        }
        guard picked.count >= minimumSongs else { return nil }
        let spread = spreadArtists(picked)
        let songs = order(spread, intelligent: intelligentShuffle, memory: input.memory, now: now)
        return OfflineMix(kind: kind, title: title, subtitle: subtitle, systemImage: systemImage, songs: songs)
    }
}
