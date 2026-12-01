import Foundation

public enum MoodStationKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case lateNight, focus, workout, relax, energy, chill, discovery

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lateNight: return "Late Night"
        case .focus: return "Focus"
        case .workout: return "Workout"
        case .relax: return "Relax"
        case .energy: return "Energy"
        case .chill: return "Chill"
        case .discovery: return "Discovery"
        }
    }

    public var systemImage: String {
        switch self {
        case .lateNight: return "moon.stars.fill"
        case .focus: return "brain.head.profile"
        case .workout: return "figure.run"
        case .relax: return "leaf.fill"
        case .energy: return "bolt.fill"
        case .chill: return "cloud.fill"
        case .discovery: return "safari.fill"
        }
    }

    public var blurb: String {
        switch self {
        case .lateNight: return "Slow, low-lit music for after dark"
        case .focus: return "Steady music that stays out of the way"
        case .workout: return "Fast, driving tracks to keep you moving"
        case .relax: return "Soft, unhurried music to wind down"
        case .energy: return "Upbeat tracks to lift the room"
        case .chill: return "Easygoing music with a light groove"
        case .discovery: return "Music you haven't played, picked for your taste"
        }
    }

    var queryWord: String {
        switch self {
        case .lateNight: return "late night"
        case .focus: return "focus"
        case .workout: return "workout"
        case .relax: return "relaxing"
        case .energy: return "upbeat"
        case .chill: return "chill"
        case .discovery: return "new"
        }
    }

    var baseQueries: [String] {
        switch self {
        case .lateNight: return ["late night lo-fi soul", "midnight r&b slow jams", "late night ambient", "after hours jazz"]
        case .focus: return ["deep focus instrumental", "ambient study music", "lo-fi beats to focus", "modern classical piano"]
        case .workout: return ["high energy workout mix", "gym motivation hip hop", "running edm", "power rock workout"]
        case .relax: return ["relaxing acoustic songs", "calm piano", "peaceful ambient", "soft jazz evening"]
        case .energy: return ["feel good upbeat hits", "dance pop party", "high energy electro", "funk disco classics"]
        case .chill: return ["chill indie", "chill ambient beats", "mellow soul", "downtempo chillout"]
        case .discovery: return ["new music this week", "fresh finds indie", "rising artists", "new releases"]
        }
    }

    var keywords: [String] {
        switch self {
        case .lateNight:
            return ["lo fi", "lofi", "ambient", "soul", "r&b", "jazz", "night", "midnight", "slow", "dream", "downtempo", "neo soul", "trip hop", "nocturne"]
        case .focus:
            return ["instrumental", "ambient", "classical", "piano", "lo fi", "lofi", "study", "post rock", "soundtrack", "score", "minimal", "focus", "concentration"]
        case .workout:
            return ["workout", "dance", "edm", "hip hop", "rap", "rock", "metal", "drum and bass", "dnb", "house", "techno", "trap", "punk", "electro", "power", "gym", "hardstyle"]
        case .relax:
            return ["acoustic", "ambient", "soft", "folk", "piano", "jazz", "bossa", "classical", "easy listening", "unplugged", "calm", "lullaby", "new age", "relax", "sleep"]
        case .energy:
            return ["dance", "pop", "edm", "rock", "house", "electro", "funk", "upbeat", "party", "punk", "drum and bass", "reggaeton", "k pop", "disco", "latin"]
        case .chill:
            return ["chill", "lo fi", "lofi", "indie", "soul", "r&b", "downtempo", "bossa", "reggae", "dream pop", "acoustic", "mellow", "trip hop", "neo soul"]
        case .discovery:
            return []
        }
    }

    var contraKeywords: [String] {
        switch self {
        case .lateNight: return ["metal", "hardcore", "workout", "hardstyle", "punk", "gym"]
        case .focus: return ["live", "metal", "punk", "hardstyle", "party", "comedy"]
        case .workout: return ["acoustic", "ambient", "lullaby", "piano", "sleep", "classical", "unplugged"]
        case .relax: return ["metal", "hardcore", "workout", "drill", "hardstyle", "punk", "gym"]
        case .energy: return ["ambient", "lullaby", "sleep", "slow", "acoustic", "unplugged"]
        case .chill: return ["metal", "hardcore", "hardstyle", "drill", "punk", "gym"]
        case .discovery: return []
        }
    }

    var energyRange: ClosedRange<Double>? {
        switch self {
        case .lateNight: return 0...0.5
        case .focus: return 0.1...0.55
        case .workout: return 0.65...1
        case .relax: return 0...0.45
        case .energy: return 0.6...1
        case .chill: return 0.2...0.6
        case .discovery: return nil
        }
    }

    var tempoRange: ClosedRange<Double>? {
        switch self {
        case .lateNight: return 55...110
        case .focus: return 60...120
        case .workout: return 115...185
        case .relax: return 50...105
        case .energy: return 110...180
        case .chill: return 65...115
        case .discovery: return nil
        }
    }

    public static func suggested(forHour hour: Int) -> MoodStationKind {
        switch hour {
        case 5..<9: return .energy
        case 9..<17: return .focus
        case 17..<21: return .chill
        case 21..<23: return .relax
        default: return .lateNight
        }
    }

    public func localScore(for song: Song, analysis: TrackAudioAnalysis?, memory: MusicMemorySnapshot, now: Date) -> Double {
        let track = memory.isEnabled ? memory.tracks[song.videoId] : nil
        let preference = memory.preference(for: song, now: now)
        if self == .discovery {
            var score = 0.85 - min(0.6, Double(track?.plays ?? 0) * 0.15)
            score -= min(0.3, Double(track?.skips ?? 0) * 0.15)
            score += (preference - 0.5) * 0.3
            if let track, track.feedback < 0 { score -= 0.3 }
            return min(1, max(0, score))
        }
        var score = 0.5
        let text = IntelligenceText.songText(song)
        let hits = IntelligenceText.hits(keywords, inPadded: text)
        if hits > 0 { score += min(0.3, 0.18 + 0.06 * Double(hits - 1)) }
        let contra = IntelligenceText.hits(contraKeywords, inPadded: text)
        if contra > 0 { score -= min(0.3, 0.2 * Double(contra)) }
        if let analysis {
            if let range = energyRange {
                let energy = min(1, max(0, analysis.energy))
                if range.contains(energy) {
                    score += 0.2
                } else {
                    score -= min(0.25, 0.8 * min(abs(energy - range.lowerBound), abs(energy - range.upperBound)))
                }
            }
            if let range = tempoRange, let tempo = analysis.tempoBPM, tempo > 0 {
                let folded = [tempo, tempo * 2, tempo / 2].contains(where: range.contains)
                score += folded ? 0.08 : -0.08
            }
        } else {
            let seconds = Double(song.durationMs) / 1_000
            if seconds > 0 {
                if self == .workout || self == .energy, seconds <= 270 { score += 0.03 }
                if self == .focus || self == .relax || self == .lateNight, seconds >= 210 { score += 0.03 }
            }
        }
        score += (preference - 0.5) * 0.3
        if let track {
            if self == .lateNight, track.lateNightPlays > 0 { score += min(0.2, 0.08 * Double(track.lateNightPlays)) }
            if self == .focus || self == .relax, track.skips == 0, track.completions >= 2 { score += 0.05 }
            if track.feedback < 0 { score -= 0.3 }
        }
        return min(1, max(0, score))
    }
}

public struct MoodStation: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: MoodStationKind?
    public var name: String
    public var prompt: String
    public var queries: [String]
    public var moodHint: MoodStationKind?
    public var createdAt: Date
    public var boostedArtists: [String]
    public var blockedArtists: [String]
    public var blockedIds: [String]
    public var usedModel: Bool

    public init(
        id: String, kind: MoodStationKind?, name: String, prompt: String = "", queries: [String] = [],
        moodHint: MoodStationKind? = nil, createdAt: Date = Date(), boostedArtists: [String] = [],
        blockedArtists: [String] = [], blockedIds: [String] = [], usedModel: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.prompt = prompt
        self.queries = queries
        self.moodHint = moodHint
        self.createdAt = createdAt
        self.boostedArtists = boostedArtists
        self.blockedArtists = blockedArtists
        self.blockedIds = blockedIds
        self.usedModel = usedModel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(MoodStationKind.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? kind?.title ?? "Station"
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        queries = try c.decodeIfPresent([String].self, forKey: .queries) ?? []
        moodHint = try c.decodeIfPresent(MoodStationKind.self, forKey: .moodHint)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        boostedArtists = try c.decodeIfPresent([String].self, forKey: .boostedArtists) ?? []
        blockedArtists = try c.decodeIfPresent([String].self, forKey: .blockedArtists) ?? []
        blockedIds = try c.decodeIfPresent([String].self, forKey: .blockedIds) ?? []
        usedModel = try c.decodeIfPresent(Bool.self, forKey: .usedModel) ?? false
    }

    public static func builtIn(_ kind: MoodStationKind) -> MoodStation {
        MoodStation(id: kind.rawValue, kind: kind, name: kind.title, createdAt: .distantPast)
    }

    public static func custom(prompt: String, queries: [String] = [], name: String? = nil, usedModel: Bool = false, now: Date = Date()) -> MoodStation {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let intent = DJIntentParser.parse(trimmed)
        let fallbackName = trimmed.split(whereSeparator: \.isWhitespace).prefix(4).joined(separator: " ").capitalized
        let plan = queries.isEmpty ? DJEngine.searchQueries(for: intent, memory: .empty, variation: 0) : queries
        return MoodStation(
            id: "custom-" + UUID().uuidString.lowercased(), kind: nil,
            name: (name?.isEmpty == false ? name : nil) ?? (fallbackName.isEmpty ? "My Station" : fallbackName),
            prompt: trimmed, queries: plan.isEmpty ? ["\(trimmed) music"] : plan, moodHint: intent.mood, createdAt: now, usedModel: usedModel
        )
    }

    public var isCustom: Bool { kind == nil }
    public var systemImage: String { kind?.systemImage ?? "dot.radiowaves.left.and.right" }
    public var blurb: String { kind?.blurb ?? prompt }

    public var promptTokens: [String] {
        IntelligenceText.normalized(prompt).split(separator: " ").map(String.init)
            .filter { $0.count > 2 && !DJIntentParser.fillerWords.contains($0) }
    }

    public func score(for song: Song, analysis: TrackAudioAnalysis?, memory: MusicMemorySnapshot, now: Date) -> Double {
        if let kind { return kind.localScore(for: song, analysis: analysis, memory: memory, now: now) }
        let tokens = promptTokens
        let text = IntelligenceText.songText(song)
        var score = 0.4 + (memory.preference(for: song, now: now) - 0.5) * 0.3
        if !tokens.isEmpty {
            score += 0.4 * Double(IntelligenceText.hits(tokens, inPadded: text)) / Double(tokens.count)
        }
        if let moodHint {
            score = 0.5 * score + 0.5 * moodHint.localScore(for: song, analysis: analysis, memory: memory, now: now)
        }
        if memory.isEnabled, let track = memory.tracks[song.videoId], track.feedback < 0 { score -= 0.3 }
        return min(1, max(0, score))
    }
}

public struct MoodStationLibrary: Codable, Sendable, Equatable {
    public var custom: [MoodStation]
    public var builtIn: [MoodStation]

    public init(custom: [MoodStation] = [], builtIn: [MoodStation] = []) {
        self.custom = custom
        self.builtIn = builtIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        custom = try c.decodeIfPresent([MoodStation].self, forKey: .custom) ?? []
        builtIn = try c.decodeIfPresent([MoodStation].self, forKey: .builtIn) ?? []
    }

    public var all: [MoodStation] {
        MoodStationKind.allCases.map { kind in builtIn.first { $0.kind == kind } ?? .builtIn(kind) } + custom
    }

    public func station(_ id: String) -> MoodStation? {
        all.first { $0.id == id }
    }

    public mutating func update(_ station: MoodStation) {
        if station.isCustom {
            if let index = custom.firstIndex(where: { $0.id == station.id }) { custom[index] = station } else { custom.append(station) }
        } else if let index = builtIn.firstIndex(where: { $0.id == station.id }) {
            builtIn[index] = station
        } else {
            builtIn.append(station)
        }
    }

    public mutating func remove(_ id: String) {
        custom.removeAll { $0.id == id }
    }
}

public enum MoodStationEngine {
    public static let batchSize = 12
    public static let refillThreshold = 4
    public static let familiarThreshold = 0.58
    public static let maxPerArtist = 2

    public static func queries(for station: MoodStation, memory: MusicMemorySnapshot, round: Int, limit: Int = 3) -> [String] {
        var pool: [String]
        if let kind = station.kind {
            pool = kind.baseQueries
            let genres = memory.topGenres(limit: 2)
            let artists = memory.topArtists(limit: 3)
            if kind == .discovery {
                var personal: [String] = []
                if let artist = artists.first { personal.append("\(artist) similar artists") }
                if let genre = genres.first { personal.append("new \(genre) music") }
                if artists.count > 1 { personal.append("artists like \(artists[1])") }
                pool = personal + pool
            } else if let genre = genres.first {
                pool.insert("\(genre) \(kind.queryWord)", at: 1)
            }
        } else {
            pool = station.queries
            let core = station.prompt
            if !core.isEmpty {
                pool += ["\(core) songs", "\(core) playlist", "best \(core)"]
            }
        }
        var seen = Set<String>()
        pool = pool.filter { seen.insert($0.lowercased()).inserted }
        guard !pool.isEmpty else { return [] }
        let count = min(limit, pool.count)
        let start = (max(0, round) * count) % pool.count
        return (0..<count).map { pool[(start + $0) % pool.count] }
    }

    public static func newShare(for station: MoodStation, memory: MusicMemorySnapshot) -> Double {
        if station.kind == .discovery { return 1 }
        guard memory.isEnabled, memory.livePlays >= 10 else { return 0.5 }
        return min(0.7, max(0.3, 0.3 + memory.discoveryRate * 0.4))
    }

    public static func familiar(
        for station: MoodStation, library: [Song], analyses: [String: TrackAudioAnalysis] = [:], memory: MusicMemorySnapshot,
        signals: SessionSignals = SessionSignals(), now: Date = Date(), limit: Int = 60
    ) -> [Song] {
        guard station.kind != .discovery else { return [] }
        let blockedArtists = Set(station.blockedArtists)
        let blockedIds = Set(station.blockedIds)
        var seen = Set<String>()
        var scored: [(song: Song, score: Double)] = []
        for song in library where !song.videoId.isEmpty && seen.insert(song.videoId).inserted {
            guard !blockedIds.contains(song.videoId), !signals.isBlocked(song),
                  !blockedArtists.contains(MusicMemorySnapshot.artistKey(for: song)) else { continue }
            let score = station.score(for: song, analysis: analyses[song.videoId], memory: memory, now: now)
            if score >= familiarThreshold { scored.append((song, score)) }
        }
        IntelligenceText.sortByScore(&scored)
        return scored.prefix(limit).map(\.song)
    }

    public static func radioSeeds(for station: MoodStation, familiar: [Song], signals: SessionSignals, limit: Int = 2) -> [Song] {
        var seeds: [Song] = []
        var seen = Set<String>()
        for song in signals.likedSongs + signals.completedSongs.prefix(1) + familiar
        where !song.isLocalTrack && !signals.isBlocked(song) && seen.insert(song.videoId).inserted {
            seeds.append(song)
            if seeds.count >= limit { break }
        }
        return seeds
    }

    public static func batch(
        for station: MoodStation, familiar: [Song], discovered: [CatalogCandidate], exclude: Set<String>,
        memory: MusicMemorySnapshot, signals: SessionSignals = SessionSignals(), analyses: [String: TrackAudioAnalysis] = [:],
        after current: Song? = nil, now: Date = Date(), size: Int = batchSize, seed: UInt64 = 0
    ) -> [Song] {
        var generator = SeededGenerator(seed: seed)
        let blockedArtists = Set(station.blockedArtists)
        let boostedArtists = Set(station.boostedArtists)
        let blockedIds = Set(station.blockedIds)
        let familiarIds = Set(familiar.map(\.videoId))

        func eligible(_ song: Song) -> Bool {
            guard !song.videoId.isEmpty, !exclude.contains(song.videoId), !blockedIds.contains(song.videoId) else { return false }
            guard !signals.isBlocked(song), !blockedArtists.contains(MusicMemorySnapshot.artistKey(for: song)) else { return false }
            if memory.isEnabled, let track = memory.tracks[song.videoId], track.feedback < 0 { return false }
            return true
        }

        let calendar = Calendar.current
        let context = calendar.dateComponents([.weekday, .hour], from: now)

        func score(_ song: Song, bonus: Double) -> Double {
            var value = station.score(for: song, analysis: analyses[song.videoId], memory: memory, now: now) + bonus
            if memory.isEnabled, let track = memory.tracks[song.videoId], track.plays > 0 {
                let last = calendar.dateComponents([.weekday, .hour], from: track.lastPlayedAt)
                if last.weekday == context.weekday { value += 0.03 }
                if let hour = context.hour, let previous = last.hour {
                    let distance = abs(hour - previous)
                    if min(distance, 24 - distance) <= 2 { value += 0.04 }
                }
            }
            value += signals.adjustment(for: song)
            if boostedArtists.contains(MusicMemorySnapshot.artistKey(for: song)) { value += 0.2 }
            return value + Double.random(in: -0.04...0.04, using: &generator)
        }

        var seen = Set<String>()
        var known: [(song: Song, score: Double)] = []
        for song in familiar where station.kind != .discovery && eligible(song) && seen.insert(song.videoId).inserted {
            known.append((song, score(song, bonus: 0)))
        }
        var fresh: [(song: Song, score: Double)] = []
        for candidate in discovered where eligible(candidate.song) && !familiarIds.contains(candidate.song.videoId) {
            if station.kind == .discovery, memory.isEnabled, (memory.tracks[candidate.song.videoId]?.plays ?? 0) > 0 { continue }
            guard seen.insert(candidate.song.videoId).inserted else { continue }
            fresh.append((candidate.song, score(candidate.song, bonus: 0.1 * candidate.rankScore)))
        }
        IntelligenceText.sortByScore(&known)
        IntelligenceText.sortByScore(&fresh)

        let wantedFresh = min(fresh.count, Int((Double(size) * newShare(for: station, memory: memory)).rounded()))
        let wantedKnown = min(known.count, size - wantedFresh)
        var artistCounts: [String: Int] = [:]
        var picked: [(song: Song, score: Double)] = []

        func take(_ pool: [(song: Song, score: Double)], _ count: Int) {
            var taken = 0
            for entry in pool where taken < count {
                guard !picked.contains(where: { $0.song.videoId == entry.song.videoId }) else { continue }
                let key = MusicMemorySnapshot.artistKey(for: entry.song)
                guard artistCounts[key, default: 0] < maxPerArtist else { continue }
                artistCounts[key, default: 0] += 1
                picked.append(entry)
                taken += 1
            }
        }

        take(fresh, wantedFresh)
        take(known, wantedKnown)
        if picked.count < size { take(fresh, size - picked.count) }
        if picked.count < size { take(known, size - picked.count) }
        IntelligenceText.sortByScore(&picked)
        return IntelligentShuffle.spread(picked.map(\.song), after: current)
    }
}
