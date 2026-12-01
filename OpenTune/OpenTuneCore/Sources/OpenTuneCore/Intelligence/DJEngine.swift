import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct DJIntent: Codable, Hashable, Sendable {
    public enum Action: String, Codable, Sendable {
        case steer, moreLikeThis, somethingDifferent, unheardRecently, discover, familiar
    }

    public var action: Action
    public var mood: MoodStationKind?
    public var genres: [String]
    public var artists: [String]
    public var decade: Int?
    public var terms: String
    public var instruction: String

    public init(
        action: Action = .steer, mood: MoodStationKind? = nil, genres: [String] = [], artists: [String] = [],
        decade: Int? = nil, terms: String = "", instruction: String = ""
    ) {
        self.action = action
        self.mood = mood
        self.genres = genres
        self.artists = artists
        self.decade = decade
        self.terms = terms
        self.instruction = instruction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decodeIfPresent(Action.self, forKey: .action) ?? .steer
        mood = try c.decodeIfPresent(MoodStationKind.self, forKey: .mood)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        artists = try c.decodeIfPresent([String].self, forKey: .artists) ?? []
        decade = try c.decodeIfPresent(Int.self, forKey: .decade)
        terms = try c.decodeIfPresent(String.self, forKey: .terms) ?? ""
        instruction = try c.decodeIfPresent(String.self, forKey: .instruction) ?? ""
    }

    public var isOpen: Bool {
        action == .steer && mood == nil && genres.isEmpty && artists.isEmpty && decade == nil && terms.isEmpty
    }

    public var isFullyRecognized: Bool { terms.isEmpty }
}

public enum DJIntentParser {
    public static let fillerWords: Set<String> = [
        "play", "something", "some", "music", "songs", "song", "tracks", "track", "give", "me", "a", "an", "the", "mix",
        "switch", "to", "put", "on", "i", "want", "please", "of", "more", "with", "and", "now", "lets", "let", "s", "can",
        "you", "like", "for", "my", "it", "this", "that", "is", "in", "get", "need", "hear", "listen", "playlist", "vibes",
        "vibe", "stuff", "really", "just", "make", "us", "go", "t", "ve", "have", "been", "be", "do", "would", "could", "up",
        "bit", "little", "kind", "sort", "radio", "station", "tunes", "from", "by", "but", "only", "recently", "lately",
        "right", "today", "tonight", "feel", "feeling", "mood", "im", "m", "am", "are", "how", "about", "maybe", "again",
        "completely", "totally", "too", "very", "one", "ones", "heard", "played", "start", "queue", "next", "dj", "hey",
    ]

    static let actions: [(DJIntent.Action, [String])] = [
        (.moreLikeThis, [
            "more music like this", "more songs like this", "more like this", "more of this", "like this one", "like this",
            "similar to this", "same vibe", "more of the same", "keep this going", "keep it going", "like the current song",
        ]),
        (.somethingDifferent, [
            "completely different", "totally different", "something different", "something else", "anything else",
            "change it up", "switch it up", "mix it up", "surprise me", "different",
        ]),
        (.unheardRecently, [
            "haven t heard recently", "havent heard recently", "haven t heard in a while", "haven t heard lately",
            "haven t heard", "havent heard", "haven t played", "havent played", "not heard recently", "not played recently",
            "in a while", "in a long time", "forgotten", "forgot about", "rediscover", "old favorites", "old favourites",
        ]),
        (.discover, [
            "never heard", "something new", "new music", "new songs", "new artists", "discover", "discovery", "unfamiliar", "fresh",
        ]),
        (.familiar, [
            "my favorites", "my favourites", "favorites", "favourites", "songs i love", "my library", "liked songs",
            "my likes", "most played", "familiar",
        ]),
    ]

    static let moods: [(MoodStationKind, [String])] = [
        (.lateNight, ["late night", "latenight", "midnight", "after hours", "night time", "nighttime", "night"]),
        (.workout, ["workout", "work out", "gym", "running", "run", "cardio", "training", "exercise"]),
        (.focus, ["deep work", "focus", "focused", "study", "studying", "concentrate", "concentration", "coding", "working", "reading"]),
        (.relax, ["wind down", "relax", "relaxing", "relaxed", "calm", "calming", "unwind", "peaceful", "sleep", "sleepy", "soothing"]),
        (.energy, ["high energy", "feel good", "energetic", "energy", "upbeat", "hype", "pump", "pumped", "party", "uplifting", "lively", "happy"]),
        (.chill, ["laid back", "easy going", "chill", "chilled", "chillout", "mellow", "easygoing", "lounge"]),
    ]

    public static let genres: [(name: String, phrases: [String])] = [
        ("Drum & Bass", ["drum and bass", "drum & bass", "dnb"]),
        ("Bossa Nova", ["bossa nova", "bossa"]),
        ("Hip-Hop", ["hip hop", "hiphop", "rap"]),
        ("K-Pop", ["k pop", "kpop"]),
        ("J-Pop", ["j pop", "jpop"]),
        ("Lo-fi", ["lo fi", "lofi"]),
        ("R&B", ["r&b", "r & b", "rnb"]),
        ("Soundtrack", ["film score", "soundtrack", "soundtracks"]),
        ("Reggaeton", ["reggaeton"]),
        ("Latin", ["latin", "latino", "latina"]),
        ("Salsa", ["salsa"]),
        ("Bachata", ["bachata"]),
        ("Afrobeats", ["afrobeats", "afrobeat"]),
        ("Electronic", ["electronic", "electronica", "edm"]),
        ("Synthwave", ["synthwave"]),
        ("House", ["house"]),
        ("Techno", ["techno"]),
        ("Trap", ["trap"]),
        ("Dance", ["dance"]),
        ("Disco", ["disco"]),
        ("Indie", ["indie"]),
        ("Alternative", ["alternative"]),
        ("Metal", ["metal"]),
        ("Punk", ["punk"]),
        ("Rock", ["rock"]),
        ("Pop", ["pop"]),
        ("Jazz", ["jazz"]),
        ("Classical", ["classical"]),
        ("Opera", ["opera"]),
        ("Folk", ["folk"]),
        ("Country", ["country"]),
        ("Reggae", ["reggae"]),
        ("Soul", ["soul"]),
        ("Funk", ["funk"]),
        ("Blues", ["blues"]),
        ("Gospel", ["gospel"]),
        ("Ambient", ["ambient"]),
        ("Acoustic", ["acoustic"]),
        ("Instrumental", ["instrumental", "instrumentals"]),
    ]

    static let decadeWords: [String: Int] = [
        "fifties": 1950, "sixties": 1960, "seventies": 1970, "eighties": 1980, "nineties": 1990, "noughties": 2000,
    ]

    public static func genrePhrases(for name: String) -> [String] {
        let key = IntelligenceText.normalized(name)
        if let match = genres.first(where: { IntelligenceText.normalized($0.name) == key || $0.phrases.contains(key) }) {
            return match.phrases
        }
        return key.isEmpty ? [] : [key]
    }

    public static func parse(_ text: String, knownArtists: [String] = []) -> DJIntent {
        let instruction = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var working = IntelligenceText.padded(instruction)
        var intent = DJIntent(instruction: instruction)

        func consume(_ phrase: String) -> Bool {
            let needle = " " + phrase + " "
            guard working.contains(needle) else { return false }
            working = working.replacingOccurrences(of: needle, with: " | ")
            return true
        }

        for artist in knownArtists.sorted(by: { $0.count > $1.count }) {
            let phrase = IntelligenceText.normalized(artist)
            guard phrase.count >= 3, !fillerWords.contains(phrase), consume(phrase) else { continue }
            intent.artists.append(artist)
            if intent.artists.count == 3 { break }
        }
        for (action, phrases) in actions where intent.action == .steer {
            for phrase in phrases where consume(phrase) {
                intent.action = action
                break
            }
        }
        for (mood, phrases) in moods where intent.mood == nil {
            for phrase in phrases where consume(phrase) {
                intent.mood = mood
                break
            }
        }
        for genre in genres {
            for phrase in genre.phrases where consume(phrase) {
                if !intent.genres.contains(genre.name) { intent.genres.append(genre.name) }
            }
        }

        var residual: [String] = []
        for token in working.split(separator: " ").map(String.init) where token != "|" {
            if intent.decade == nil, let decade = decade(from: token) {
                intent.decade = decade
            } else if !fillerWords.contains(token) {
                residual.append(token)
            }
        }
        intent.terms = residual.joined(separator: " ")
        return intent
    }

    static func decade(from token: String) -> Int? {
        if let word = decadeWords[token] { return word }
        guard token.hasSuffix("s"), let number = Int(token.dropLast()) else { return nil }
        if (1900...2090).contains(number), number % 10 == 0 { return number }
        guard token.count == 3, number % 10 == 0, (0...90).contains(number) else { return nil }
        return number >= 30 ? 1900 + number : 2000 + number
    }
}

public struct DJDirection: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String
    public var intent: DJIntent
    public var seed: Song?
    public var avoidArtists: [String]
    public var avoidGenres: [String]
    public var queries: [String]
    public var usedModel: Bool

    public init(
        title: String, detail: String, intent: DJIntent, seed: Song? = nil, avoidArtists: [String] = [],
        avoidGenres: [String] = [], queries: [String] = [], usedModel: Bool = false
    ) {
        self.title = title
        self.detail = detail
        self.intent = intent
        self.seed = seed
        self.avoidArtists = avoidArtists
        self.avoidGenres = avoidGenres
        self.queries = queries
        self.usedModel = usedModel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "For You"
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        intent = try c.decodeIfPresent(DJIntent.self, forKey: .intent) ?? DJIntent()
        seed = try c.decodeIfPresent(Song.self, forKey: .seed)
        avoidArtists = try c.decodeIfPresent([String].self, forKey: .avoidArtists) ?? []
        avoidGenres = try c.decodeIfPresent([String].self, forKey: .avoidGenres) ?? []
        queries = try c.decodeIfPresent([String].self, forKey: .queries) ?? []
        usedModel = try c.decodeIfPresent(Bool.self, forKey: .usedModel) ?? false
    }
}

public struct DJPlan: Sendable, Equatable {
    public var queries: [String]
    public var radioSeeds: [Song]
    public var libraryShare: Double
    public var newOnly: Bool

    public var usesCatalog: Bool { !queries.isEmpty || !radioSeeds.isEmpty }
}

public struct DJReason: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case similarToSeed, foundBySearch, notPlayedRecently, fitsMood, likedSong, oftenFinished, favoriteArtist, fromLibrary, matchesRequest
    }

    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct DJPick: Codable, Hashable, Sendable, Identifiable {
    public var song: Song
    public var reason: DJReason
    public var isNew: Bool

    public var id: String { song.videoId }

    public init(song: Song, reason: DJReason, isNew: Bool) {
        self.song = song
        self.reason = reason
        self.isNew = isNew
    }
}

public struct DJSessionState: Codable, Sendable, Equatable {
    public var direction: DJDirection
    public var picks: [DJPick]
    public var signals: SessionSignals
    public var variation: Int
    public var savedAt: Date

    public init(direction: DJDirection, picks: [DJPick], signals: SessionSignals, variation: Int, savedAt: Date) {
        self.direction = direction
        self.picks = picks
        self.signals = signals
        self.variation = variation
        self.savedAt = savedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        direction = try c.decode(DJDirection.self, forKey: .direction)
        picks = try c.decodeIfPresent([DJPick].self, forKey: .picks) ?? []
        signals = try c.decodeIfPresent(SessionSignals.self, forKey: .signals) ?? SessionSignals()
        variation = try c.decodeIfPresent(Int.self, forKey: .variation) ?? 0
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? .distantPast
    }
}

public struct DJModelPlan: Sendable, Equatable {
    public var title: String?
    public var queries: [String]

    public init(title: String? = nil, queries: [String]) {
        self.title = title
        self.queries = queries
    }

    public static func parse(_ text: String, maxQueries: Int = 5) -> DJModelPlan? {
        var title: String?
        var queries: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let label = line[..<colon].uppercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"“”"))
            guard !value.isEmpty, value.count <= 80 else { continue }
            if label.hasSuffix("TITLE") {
                title = value
            } else if label.contains("QUERY"), !queries.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                queries.append(value)
            }
        }
        guard !queries.isEmpty else { return nil }
        return DJModelPlan(title: title, queries: Array(queries.prefix(maxQueries)))
    }
}

public enum DJModelPlanner {
    public static var isModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    public static func plan(instruction: String, current: Song?, memory: MusicMemorySnapshot) async -> DJModelPlan? {
        #if canImport(FoundationModels)
        guard await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI() else { return nil }
        if #available(iOS 26.0, macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
            var lines = ["Request: \(instruction)"]
            if let current { lines.append("Now playing: \(current.title) by \(current.artist)") }
            let artists = memory.topArtists(limit: 3).joined(separator: ", ")
            if !artists.isEmpty { lines.append("Listener's top artists: \(artists)") }
            let genres = memory.topGenres(limit: 2).joined(separator: ", ")
            if !genres.isEmpty { lines.append("Listener's top genres: \(genres)") }
            let prompt = lines.joined(separator: "\n")
            return await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: .userRequested) {
                let instructions = """
                You steer a music DJ. Turn the listener's request into search queries for a music catalogue. \
                Reply with these lines and nothing else:
                TITLE: <2-4 word name for this musical direction>
                QUERY: <a concise music search query>
                Write between 3 and 5 QUERY lines that differ from each other. Never invent song titles.
                """
                do {
                    let session = LanguageModelSession(instructions: instructions)
                    let response = try await session.respond(to: prompt)
                    return DJModelPlan.parse(response.content)
                } catch {
                    return nil
                }
            }
        }
        #endif
        return nil
    }
}

public enum DJEngine {
    public static let batchSize = 20
    public static let refillThreshold = 5
    public static let maxPerArtist = 2
    public static let unheardAfter: TimeInterval = 30 * 86_400

    static let broadGenres = [
        "Jazz", "Latin", "Classical", "Afrobeats", "Country", "Reggae", "Electronic", "Folk", "Soul", "Rock",
        "Hip-Hop", "Bossa Nova", "Funk", "Blues", "Indie", "K-Pop",
    ]

    public static func searchQueries(for intent: DJIntent, memory: MusicMemorySnapshot, variation: Int, limit: Int = 6) -> [String] {
        var queries: [String] = []
        let decade = intent.decade.map { "\($0)s" }
        func join(_ parts: [String?]) -> String {
            parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        switch intent.action {
        case .moreLikeThis, .unheardRecently, .familiar:
            break
        case .somethingDifferent:
            let usual = Set(memory.rankedGenres(limit: 5).map(\.key))
            let named = Set(intent.genres.map(MusicMemorySnapshot.key))
            let pool = intent.genres.isEmpty
                ? broadGenres.filter { !usual.contains(MusicMemorySnapshot.key($0)) }
                : broadGenres.filter { named.contains(MusicMemorySnapshot.key($0)) } + intent.genres
            let genres = pool.isEmpty ? broadGenres : pool
            for offset in 0..<2 {
                let genre = genres[(max(0, variation) * 2 + offset) % genres.count]
                queries.append("\(genre) essentials")
                queries.append("best \(genre) songs")
            }
        case .discover:
            for genre in intent.genres.prefix(2) { queries.append(join(["new", genre, intent.mood?.queryWord, "music"])) }
            for artist in memory.topArtists(limit: 2) { queries.append("\(artist) similar artists") }
            if intent.genres.isEmpty, let genre = memory.topGenres(limit: 1).first { queries.append("new \(genre) music") }
            queries += ["new music this week", "rising artists"]
        case .steer:
            for genre in intent.genres.prefix(3) {
                queries.append(join([decade, genre, intent.mood?.queryWord, "music"]))
                queries.append(join(["best", decade, genre, "songs"]))
            }
            if intent.genres.isEmpty, let mood = intent.mood {
                let station = MoodStation.builtIn(mood)
                queries += MoodStationEngine.queries(for: station, memory: memory, round: variation).map { join([decade, $0]) }
            }
            for artist in intent.artists {
                queries.append(artist)
                queries.append("\(artist) similar artists")
            }
            if !intent.terms.isEmpty {
                queries.append(join([intent.terms, intent.genres.first, "songs"]))
                queries.append(join([intent.terms, "music"]))
            }
            if queries.isEmpty, let decade {
                queries += ["\(decade) hits", "best of the \(decade)"]
            }
        }
        var seen = Set<String>()
        return Array(queries.filter { seen.insert($0.lowercased()).inserted }.prefix(limit))
    }

    public static func direction(
        for intent: DJIntent, current: Song?, memory: MusicMemorySnapshot, variation: Int = 0, modelPlan: DJModelPlan? = nil
    ) -> DJDirection {
        var intent = intent
        if intent.action == .moreLikeThis, current == nil { intent.action = .steer }
        let queries = modelPlan?.queries ?? searchQueries(for: intent, memory: memory, variation: variation)
        switch intent.action {
        case .moreLikeThis:
            let seed = current
            return DJDirection(
                title: "More Like \(seed?.title ?? "This")",
                detail: seed.map { "Music similar to \($0.title) by \($0.artist)" } ?? "",
                intent: intent, seed: seed
            )
        case .somethingDifferent:
            var avoid = memory.rankedArtists(limit: 10).map(\.key)
            var avoidGenres: [String] = []
            if let current {
                avoid.append(MusicMemorySnapshot.artistKey(for: current))
                if let genre = current.genre, !genre.isEmpty { avoidGenres.append(MusicMemorySnapshot.key(genre)) }
            }
            return DJDirection(
                title: "Something Different",
                detail: current.map { "A change from \(MusicMemorySnapshot.primaryArtist($0.artist)) and your usual artists" }
                    ?? "Away from your usual artists",
                intent: intent, avoidArtists: avoid, avoidGenres: avoidGenres, queries: queries
            )
        case .unheardRecently:
            return DJDirection(title: "Not Heard Lately", detail: "Songs you enjoyed but haven't played recently", intent: intent)
        case .discover:
            return DJDirection(title: "New Discoveries", detail: "Music you haven't played, based on your taste", intent: intent, queries: queries)
        case .familiar:
            return DJDirection(title: "Your Favorites", detail: "Songs you play and like the most", intent: intent)
        case .steer:
            if intent.isOpen {
                return DJDirection(title: "For You", detail: "Your favorites mixed with new finds", intent: intent, queries: queries)
            }
            var parts: [String] = []
            if let decade = intent.decade { parts.append(decade % 100 == 0 ? "\(decade)s" : "\(decade % 100)s") }
            parts += intent.genres.prefix(2)
            if let mood = intent.mood { parts.append(mood.title) }
            parts += intent.artists.prefix(2)
            let composed = parts.isEmpty ? intent.terms.capitalized : parts.joined(separator: " ")
            return DJDirection(
                title: modelPlan?.title ?? (composed.isEmpty ? "For You" : composed),
                detail: "Following “\(intent.instruction)”",
                intent: intent, queries: queries, usedModel: modelPlan != nil
            )
        }
    }

    public static func favorites(in memory: MusicMemorySnapshot, limit: Int, variation: Int = 0, now: Date) -> [Song] {
        guard memory.isEnabled else { return [] }
        let eligible = memory.tracks.values
            .filter { $0.plays > 0 && $0.feedback >= 0 && $0.skipRate < 0.3 && !$0.song.isLocalTrack }
            .map(\.song)
        var seenArtists = Set<String>()
        var distinct: [Song] = []
        for song in IntelligenceText.ranked(eligible, memory: memory, now: now)
        where seenArtists.insert(MusicMemorySnapshot.artistKey(for: song)).inserted {
            distinct.append(song)
            if distinct.count >= 8 { break }
        }
        guard !distinct.isEmpty else { return [] }
        return (0..<min(limit, distinct.count)).map { distinct[(max(0, variation) + $0) % distinct.count] }
    }

    public static func plan(
        for direction: DJDirection, library: [Song], memory: MusicMemorySnapshot, signals: SessionSignals = SessionSignals(),
        variation: Int = 0, now: Date = Date(), calendar: Calendar = .current
    ) -> DJPlan {
        let intent = direction.intent
        switch intent.action {
        case .moreLikeThis:
            var queries: [String] = []
            if let seed = direction.seed { queries.append("\(MusicMemorySnapshot.primaryArtist(seed.artist)) similar artists") }
            return DJPlan(queries: queries, radioSeeds: direction.seed.map { [$0] } ?? [], libraryShare: 0.25, newOnly: false)
        case .somethingDifferent:
            return DJPlan(queries: direction.queries, radioSeeds: [], libraryShare: 0, newOnly: false)
        case .unheardRecently, .familiar:
            return DJPlan(queries: [], radioSeeds: [], libraryShare: 1, newOnly: false)
        case .discover:
            return DJPlan(
                queries: direction.queries, radioSeeds: favorites(in: memory, limit: 2, variation: variation, now: now),
                libraryShare: 0, newOnly: true
            )
        case .steer:
            if intent.isOpen {
                let mood = MoodStationKind.suggested(forHour: calendar.component(.hour, from: now))
                var queries = Array(searchQueries(for: DJIntent(action: .discover), memory: memory, variation: variation).prefix(2))
                queries += MoodStationEngine.queries(for: .builtIn(mood), memory: memory, round: variation, limit: 1)
                let seeds = Array((signals.likedSongs.prefix(1) + favorites(in: memory, limit: 2, variation: variation, now: now)).prefix(3))
                return DJPlan(queries: queries, radioSeeds: seeds, libraryShare: 0.5, newOnly: false)
            }
            var seeds: [Song] = []
            let artistKeys = Set(intent.artists.map(MusicMemorySnapshot.key))
            if !artistKeys.isEmpty {
                seeds = Array(library.filter { !$0.isLocalTrack && artistKeys.contains(MusicMemorySnapshot.artistKey(for: $0)) }.prefix(2))
            }
            return DJPlan(queries: direction.queries, radioSeeds: seeds, libraryShare: 0.4, newOnly: false)
        }
    }

    public static func libraryCandidates(
        for direction: DJDirection, library: [Song], memory: MusicMemorySnapshot,
        analyses: [String: TrackAudioAnalysis] = [:], now: Date = Date(), limit: Int = 120
    ) -> [CatalogCandidate] {
        let intent = direction.intent
        guard intent.action != .discover, intent.action != .somethingDifferent else { return [] }
        var pool: [Song] = []
        var seen = Set<String>()
        for song in library where !song.videoId.isEmpty && seen.insert(song.videoId).inserted { pool.append(song) }
        if memory.isEnabled {
            for track in memory.tracks.values.sorted(by: { $0.song.videoId < $1.song.videoId })
            where track.plays > 0 && track.feedback >= 0 && seen.insert(track.song.videoId).inserted {
                pool.append(track.song)
            }
        }

        let genrePhrases = intent.genres.map(DJIntentParser.genrePhrases)
        let artistKeys = Set(intent.artists.map(MusicMemorySnapshot.key))
        let termTokens = intent.terms.split(separator: " ").map(String.init)
        let seedArtist = direction.seed.map { MusicMemorySnapshot.artistKey(for: $0) }
        let seedGenre = direction.seed?.genre.map(MusicMemorySnapshot.key)

        func matches(_ song: Song) -> Bool {
            let track = memory.isEnabled ? memory.tracks[song.videoId] : nil
            switch intent.action {
            case .unheardRecently:
                guard let track, track.plays > 0 else { return !memory.isEnabled || memory.tracks[song.videoId] == nil }
                return now.timeIntervalSince(track.lastPlayedAt) >= unheardAfter && track.skipRate < 0.5
            case .familiar:
                return true
            case .moreLikeThis:
                guard song.videoId != direction.seed?.videoId else { return false }
                if MusicMemorySnapshot.artistKey(for: song) == seedArtist { return true }
                return seedGenre != nil && song.genre.map(MusicMemorySnapshot.key) == seedGenre
            case .steer:
                if intent.isOpen { return true }
                let text = IntelligenceText.songText(song)
                for phrases in genrePhrases where IntelligenceText.hits(phrases, inPadded: text) == 0 { return false }
                if !artistKeys.isEmpty, !artistKeys.contains(MusicMemorySnapshot.artistKey(for: song)) { return false }
                if let decade = intent.decade {
                    guard let year = song.releaseYear, (decade..<(decade + 10)).contains(year) else { return false }
                }
                if let mood = intent.mood,
                   mood.localScore(for: song, analysis: analyses[song.videoId], memory: memory, now: now) < MoodStationEngine.familiarThreshold {
                    return false
                }
                if !termTokens.isEmpty, IntelligenceText.hits(termTokens, inPadded: text) == 0 { return false }
                return true
            case .discover, .somethingDifferent:
                return false
            }
        }

        let ranked = Array(IntelligenceText.ranked(pool.filter(matches), memory: memory, now: now).prefix(limit))
        return ranked.enumerated().map { CatalogCandidate(song: $1, source: .library, rank: $0, poolSize: ranked.count) }
    }

    public static func select(
        candidates: [CatalogCandidate], direction: DJDirection, plan: DJPlan, memory: MusicMemorySnapshot,
        signals: SessionSignals = SessionSignals(), libraryIds: Set<String> = [], exclude: Set<String> = [],
        analyses: [String: TrackAudioAnalysis] = [:], after current: Song? = nil, count: Int = batchSize,
        now: Date = Date(), seed: UInt64 = 0
    ) -> [DJPick] {
        var generator = SeededGenerator(seed: seed)
        let intent = direction.intent
        let avoidArtists = Set(direction.avoidArtists)
        let avoidGenres = Set(direction.avoidGenres)
        let namedArtists = Set(intent.artists.map(MusicMemorySnapshot.key))
        let genrePhrases = intent.genres.flatMap(DJIntentParser.genrePhrases)

        struct Scored {
            var candidate: CatalogCandidate
            var score: Double
            var known: Bool
            var track: TrackMemory?
            var moodScore: Double?
        }

        var seen = Set<String>()
        var known: [Scored] = []
        var fresh: [Scored] = []
        for candidate in candidates {
            let song = candidate.song
            let artist = MusicMemorySnapshot.artistKey(for: song)
            guard !song.videoId.isEmpty, !exclude.contains(song.videoId), !seen.contains(song.videoId) else { continue }
            guard !avoidArtists.contains(artist) else { continue }
            if let genre = song.genre, avoidGenres.contains(MusicMemorySnapshot.key(genre)) { continue }
            if signals.isBlocked(song), !namedArtists.contains(artist) { continue }
            let track = memory.isEnabled ? memory.tracks[song.videoId] : nil
            if let track, track.feedback < 0 { continue }
            let isKnown = (track?.plays ?? 0) > 0 || libraryIds.contains(song.videoId) || candidate.source == .library
            if plan.newOnly, isKnown { continue }
            seen.insert(song.videoId)

            var score = (memory.preference(for: song, now: now) - 0.5) * 0.8
            score += 0.35 * candidate.rankScore
            var moodScore: Double?
            if let mood = intent.mood {
                let value = mood.localScore(for: song, analysis: analyses[song.videoId], memory: memory, now: now)
                moodScore = value
                score += (value - 0.5) * 0.9
            }
            if !genrePhrases.isEmpty, IntelligenceText.hits(genrePhrases, inPadded: IntelligenceText.songText(song)) > 0 { score += 0.3 }
            score += signals.adjustment(for: song)
            switch intent.action {
            case .unheardRecently:
                if let track, track.plays > 0 {
                    score += min(0.5, now.timeIntervalSince(track.lastPlayedAt) / (180 * 86_400))
                }
            case .familiar:
                if isKnown { score += 0.3 }
            case .discover:
                if !isKnown { score += 0.3 }
            default:
                break
            }
            score += Double.random(in: -0.04...0.04, using: &generator)
            let entry = Scored(candidate: candidate, score: score, known: isKnown, track: track, moodScore: moodScore)
            if isKnown { known.append(entry) } else { fresh.append(entry) }
        }
        let byScore: (Scored, Scored) -> Bool = {
            $0.score == $1.score ? $0.candidate.song.videoId < $1.candidate.song.videoId : $0.score > $1.score
        }
        known.sort(by: byScore)
        fresh.sort(by: byScore)

        let wantedKnown = min(known.count, Int((Double(count) * plan.libraryShare).rounded()))
        let wantedFresh = min(fresh.count, count - wantedKnown)
        var artistCounts: [String: Int] = [:]
        var picked: [Scored] = []
        var pickedIds = Set<String>()

        func take(_ pool: [Scored], _ wanted: Int) {
            var taken = 0
            for entry in pool where taken < wanted {
                let song = entry.candidate.song
                guard !pickedIds.contains(song.videoId) else { continue }
                let artist = MusicMemorySnapshot.artistKey(for: song)
                if !namedArtists.contains(artist), artistCounts[artist, default: 0] >= maxPerArtist { continue }
                artistCounts[artist, default: 0] += 1
                pickedIds.insert(song.videoId)
                picked.append(entry)
                taken += 1
            }
        }

        take(known, wantedKnown)
        take(fresh, wantedFresh)
        if picked.count < count { take(fresh, count - picked.count) }
        if picked.count < count { take(known, count - picked.count) }
        picked.sort(by: byScore)

        var byId: [String: Scored] = [:]
        for entry in picked { byId[entry.candidate.song.videoId] = entry }
        return IntelligentShuffle.spread(picked.map(\.candidate.song), after: current).compactMap { song in
            guard let entry = byId[song.videoId] else { return nil }
            return DJPick(
                song: song,
                reason: reason(for: entry.candidate, track: entry.track, known: entry.known, moodScore: entry.moodScore, direction: direction, memory: memory, now: now),
                isNew: !entry.known
            )
        }
    }

    public static func reason(
        for candidate: CatalogCandidate, track: TrackMemory?, known: Bool, moodScore: Double?, direction: DJDirection,
        memory: MusicMemorySnapshot, now: Date
    ) -> DJReason {
        let song = candidate.song
        if direction.intent.action == .unheardRecently, let track, track.plays > 0 {
            return DJReason(kind: .notPlayedRecently, text: "Not played in \(elapsedText(since: track.lastPlayedAt, now: now))")
        }
        switch candidate.source {
        case let .radio(seed):
            return DJReason(kind: .similarToSeed, text: "Similar to \(seed.title) by \(MusicMemorySnapshot.primaryArtist(seed.artist))")
        case let .search(query):
            return DJReason(kind: .foundBySearch, text: known ? "Matches “\(query)”" : "New find for “\(query)”")
        case .library:
            if let mood = direction.intent.mood, let moodScore, moodScore >= MoodStationEngine.familiarThreshold {
                return DJReason(kind: .fitsMood, text: "From your music — fits \(mood.title)")
            }
            if !direction.intent.isOpen, direction.intent.action == .steer {
                return DJReason(kind: .matchesRequest, text: "From your music — matches \(direction.title)")
            }
            if let track, track.isLiked { return DJReason(kind: .likedSong, text: "You liked this song") }
            if let track, track.completions >= 3 {
                return DJReason(kind: .oftenFinished, text: "You've played this through \(track.completions) times")
            }
            let artistKey = MusicMemorySnapshot.artistKey(for: song)
            if memory.isEnabled, (memory.artistAffinity[artistKey] ?? 0) >= 0.3 {
                return DJReason(kind: .favoriteArtist, text: "You often listen to \(memory.artistNames[artistKey] ?? MusicMemorySnapshot.primaryArtist(song.artist))")
            }
            return DJReason(kind: .fromLibrary, text: "From your music")
        }
    }

    public static func elapsedText(since date: Date, now: Date) -> String {
        let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
        if days < 14 { return days == 1 ? "1 day" : "\(days) days" }
        if days < 60 { return "\(days / 7) weeks" }
        if days < 365 { return "\(days / 30) months" }
        return days < 730 ? "over a year" : "\(days / 365) years"
    }
}
