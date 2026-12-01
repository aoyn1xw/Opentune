import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct PlaylistGenerationRequest: Hashable, Sendable {
    public enum Scope: String, CaseIterable, Sendable {
        case newMusic
        case library
        case both
    }

    public enum Length: String, CaseIterable, Sendable {
        case automatic
        case short
        case medium
        case long
        case extended

        public var targetCount: Int? {
            switch self {
            case .automatic: return nil
            case .short: return 15
            case .medium: return 30
            case .long: return 50
            case .extended: return 100
            }
        }
    }

    public enum TrackLength: String, CaseIterable, Sendable {
        case any
        case short
        case standard
        case long

        func allows(_ durationMs: Int64) -> Bool {
            guard durationMs > 0 else { return true }
            switch self {
            case .any: return true
            case .short: return durationMs < 180_000
            case .standard: return durationMs >= 150_000 && durationMs <= 300_000
            case .long: return durationMs > 300_000
            }
        }
    }

    public var prompt: String
    public var genres: [String]
    public var moods: [String]
    public var languages: [String]
    public var eras: [String]
    public var activity: String?
    public var scope: Scope
    public var length: Length
    public var trackLength: TrackLength
    public var allowExplicit: Bool

    public init(
        prompt: String = "", genres: [String] = [], moods: [String] = [], languages: [String] = [], eras: [String] = [],
        activity: String? = nil, scope: Scope = .newMusic, length: Length = .automatic, trackLength: TrackLength = .any,
        allowExplicit: Bool = true
    ) {
        self.prompt = prompt
        self.genres = genres
        self.moods = moods
        self.languages = languages
        self.eras = eras
        self.activity = activity
        self.scope = scope
        self.length = length
        self.trackLength = trackLength
        self.allowExplicit = allowExplicit
    }

    public var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var hasContent: Bool {
        !trimmedPrompt.isEmpty || !genres.isEmpty || !moods.isEmpty || !languages.isEmpty || !eras.isEmpty || activity != nil
    }

    var filterSummary: String {
        var parts: [String] = []
        if !moods.isEmpty { parts.append(moods.joined(separator: ", ")) }
        if !genres.isEmpty { parts.append(genres.joined(separator: ", ")) }
        if !languages.isEmpty { parts.append(languages.joined(separator: ", ")) }
        if !eras.isEmpty { parts.append(eras.joined(separator: ", ")) }
        if let activity { parts.append(activity) }
        return parts.joined(separator: " · ")
    }

    var eraYearRanges: [ClosedRange<Int>] {
        eras.compactMap { era in
            let digits = era.filter(\.isNumber)
            guard digits.count == 4, let start = Int(digits) else { return nil }
            return start...(start + 9)
        }
    }
}

public struct GeneratedPlaylist: Hashable, Sendable {
    public var title: String
    public var summary: String
    public var songs: [Song]
    public var usedFoundationModels: Bool
    public var note: String?

    public init(title: String, summary: String, songs: [Song], usedFoundationModels: Bool = false, note: String? = nil) {
        self.title = title
        self.summary = summary
        self.songs = songs
        self.usedFoundationModels = usedFoundationModels
        self.note = note
    }
}

public enum PlaylistGenerator {
    public static let minimumSongs = 5
    static let maxQueries = 8

    private struct Plan {
        var title: String?
        var summary: String?
        var queries: [String] = []
        var count: Int?
        var usedModel = false
    }

    public static func generate(
        _ request: PlaylistGenerationRequest,
        in store: LibraryStore,
        source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        now: Date = Date()
    ) async -> GeneratedPlaylist {
        guard request.hasContent else {
            return GeneratedPlaylist(title: "", summary: "", songs: [], note: "Describe the playlist or pick at least one filter.")
        }
        return await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: .userRequested) {
            let profile = RecommendationEngine.buildTasteProfile(from: store, now: now)
            let plan = await makePlan(for: request, profile: profile)
            let fallback = fallbackQueries(for: request, profile: profile)
            let queries = plan.queries.isEmpty ? fallback : plan.queries

            var librarySongs: [Song] = []
            if request.scope != .newMusic {
                librarySongs = applyFilters(libraryMatches(for: request, in: store, now: now), request: request)
            }

            var catalogSongs: [Song] = []
            if request.scope != .library {
                let seeds = seedSongs(for: request, in: store, profile: profile)
                var fetched = await collect(queries: Array(queries.prefix(maxQueries)), radioSeeds: seeds, source: source)
                catalogSongs = catalogCandidates(fetched, request: request, profile: profile, seeds: seeds)
                if catalogSongs.count + librarySongs.count < minimumSongs {
                    let extra = (fallback + broadeningQueries(for: request.trimmedPrompt, profile: profile)).filter { !queries.contains($0) }
                    fetched += await collect(queries: Array(extra.prefix(maxQueries)), radioSeeds: [], source: source)
                    catalogSongs = catalogCandidates(fetched, request: request, profile: profile, seeds: seeds)
                }
            }

            if request.scope != .library, !catalogSongs.isEmpty {
                let memory = await MusicMemoryStore.shared.snapshot()
                catalogSongs = RecommendationEngine.personalize(catalogSongs, memory: memory, now: now)
            }
            var songs = merge(librarySongs, catalogSongs)
            let target = request.length.targetCount ?? plan.count.map { max(minimumSongs, $0) }
            if let target, songs.count > target { songs = Array(songs.prefix(target)) }

            let title = plan.title ?? defaultTitle(for: request)
            let summary = plan.summary ?? defaultSummary(for: request)
            var note: String?
            if songs.isEmpty {
                note = request.scope == .library
                    ? "Nothing in your library matched. Try fewer filters or include new music."
                    : "No songs were found for this. Check your connection or try fewer filters."
            } else if songs.count < minimumSongs {
                note = "Only \(songs.count) \(songs.count == 1 ? "song" : "songs") matched. Loosen the filters for a fuller playlist."
            }
            return GeneratedPlaylist(title: title, summary: summary, songs: songs, usedFoundationModels: plan.usedModel, note: note)
        }
    }

    static func collect(queries: [String], radioSeeds: [Song], source: RecommendationCatalogSource) async -> [Song] {
        var batches: [(order: Int, songs: [Song])] = []
        await withTaskGroup(of: (Int, [Song]).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask { (index, (try? await source.searchSongCatalog(query)) ?? []) }
            }
            for (index, seed) in radioSeeds.enumerated() {
                group.addTask { (queries.count + index, (try? await source.radio(after: seed)) ?? []) }
            }
            for await (order, songs) in group {
                batches.append((order, songs))
            }
        }
        let lists = batches.sorted { $0.order < $1.order }.map(\.songs)
        var merged: [Song] = []
        var seen = Set<String>()
        let longest = lists.map(\.count).max() ?? 0
        for position in 0..<longest {
            for list in lists where position < list.count {
                let song = list[position]
                if seen.insert(song.videoId).inserted { merged.append(song) }
            }
        }
        return merged
    }

    static func broadeningQueries(for prompt: String, profile: ListeningTasteProfile) -> [String] {
        var queries: [String] = []
        let core = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !core.isEmpty {
            queries.append("\(core) songs")
            queries.append("\(core) playlist")
            queries.append("best \(core)")
        }
        for genre in profile.topGenres.prefix(2).map(\.genre) {
            queries.append(core.isEmpty ? "\(genre) essentials" : "\(genre) \(core)")
        }
        return queries
    }

    private static func catalogCandidates(
        _ fetched: [Song], request: PlaylistGenerationRequest, profile: ListeningTasteProfile, seeds: [Song]
    ) -> [Song] {
        let fresh: [Song]
        if request.scope == .newMusic {
            fresh = RecommendationEngine.filterNewRecommendations(fetched, excluding: profile)
        } else {
            var seenIds = Set<String>()
            var seenKeys = Set<String>()
            fresh = fetched.filter { song in
                guard !song.videoId.isEmpty, !profile.skippedVideoIds.contains(song.videoId), seenIds.insert(song.videoId).inserted else { return false }
                let key = LibraryDuplicates.key(for: song)
                return key.hasSuffix("\u{1F}") || seenKeys.insert(key).inserted
            }
        }
        let verified = request.scope == .newMusic
            ? RecordingMetadataVerifier.verifyRecommendations(fresh, againstSeeds: seeds).0
            : fresh
        return applyFilters(verified, request: request)
    }

    private static func applyFilters(_ songs: [Song], request: PlaylistGenerationRequest) -> [Song] {
        let ranges = request.eraYearRanges
        return songs.filter { song in
            if !request.allowExplicit, song.isExplicit == true { return false }
            if !request.trackLength.allows(song.durationMs) { return false }
            if !ranges.isEmpty, let year = song.releaseYear, !ranges.contains(where: { $0.contains(year) }) { return false }
            return true
        }
    }

    private static func merge(_ library: [Song], _ catalog: [Song]) -> [Song] {
        guard !library.isEmpty else { return catalog }
        guard !catalog.isEmpty else { return library }
        var merged: [Song] = []
        var seen = Set<String>()
        for position in 0..<max(library.count, catalog.count) {
            for list in [catalog, library] where position < list.count {
                if seen.insert(list[position].videoId).inserted { merged.append(list[position]) }
            }
        }
        return merged
    }

    private static func libraryMatches(for request: PlaylistGenerationRequest, in store: LibraryStore, now: Date) -> [Song] {
        let all = store.allLibrarySongs()
        var ordered: [Song] = []
        var seen = Set<String>()
        func add(_ songs: [Song]) {
            for song in songs where seen.insert(song.videoId).inserted { ordered.append(song) }
        }
        let prompt = request.trimmedPrompt
        if !prompt.isEmpty {
            add(LibraryIntelligence.search(prompt, in: store, now: now).matchedSongs)
        }
        for genre in request.genres {
            add(FuzzyMatcher.rank(all, query: genre) { [$0.genre ?? ""] })
        }
        if !request.eraYearRanges.isEmpty {
            add(all.filter { song in song.releaseYear.map { year in request.eraYearRanges.contains { $0.contains(year) } } ?? false })
        }
        if ordered.isEmpty, prompt.isEmpty, request.genres.isEmpty, request.eraYearRanges.isEmpty {
            add(all.sorted { store.playCount(for: $0.videoId) > store.playCount(for: $1.videoId) })
        }
        return ordered
    }

    private static func seedSongs(for request: PlaylistGenerationRequest, in store: LibraryStore, profile: ListeningTasteProfile) -> [Song] {
        let prompt = request.trimmedPrompt
        guard !prompt.isEmpty else { return [] }
        let all = store.allLibrarySongs().filter { !$0.isLocalTrack && !$0.videoId.isEmpty }
        return Array(FuzzyMatcher.rank(all, query: prompt) { [$0.title, $0.artist] }.prefix(1))
    }

    private static func fallbackQueries(for request: PlaylistGenerationRequest, profile: ListeningTasteProfile) -> [String] {
        let prompt = request.trimmedPrompt
        let genres = request.genres.isEmpty ? [""] : request.genres
        let languages = request.languages.isEmpty ? [""] : request.languages
        let eras = request.eras.isEmpty ? [""] : request.eras
        let mood = request.moods.joined(separator: " ")
        var queries: [String] = []
        for genre in genres {
            for language in languages {
                for era in eras {
                    let parts = [mood, language, genre, era, prompt, request.activity ?? ""]
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    guard !parts.isEmpty else { continue }
                    let hasSubject = !genre.isEmpty || !prompt.isEmpty
                    queries.append(parts.joined(separator: " ") + (hasSubject ? " songs" : " music"))
                }
            }
        }
        if let activity = request.activity, !genres.allSatisfy(\.isEmpty) {
            queries.append("\(activity) \(genres.first ?? "") playlist".replacingOccurrences(of: "  ", with: " "))
        }
        if !prompt.isEmpty, let artist = profile.topArtists.first?.artist, request.scope != .library,
           request.genres.isEmpty, request.languages.isEmpty {
            queries.append("\(prompt) \(artist)")
        }
        return Array(NSOrderedSet(array: queries).array.compactMap { $0 as? String }.prefix(maxQueries))
    }

    private static func defaultTitle(for request: PlaylistGenerationRequest) -> String {
        let prompt = request.trimmedPrompt
        if !prompt.isEmpty {
            let words = prompt.split(whereSeparator: \.isWhitespace).prefix(5).joined(separator: " ")
            return words.capitalized
        }
        let parts = [request.moods.first, request.genres.first ?? request.languages.first, request.eras.first].compactMap { $0 }
        return parts.isEmpty ? (request.activity ?? "Generated Playlist") : parts.joined(separator: " ") + " Mix"
    }

    private static func defaultSummary(for request: PlaylistGenerationRequest) -> String {
        let filters = request.filterSummary
        let prompt = request.trimmedPrompt
        if prompt.isEmpty { return filters }
        return filters.isEmpty ? prompt : "\(prompt) — \(filters)"
    }

    private static func makePlan(for request: PlaylistGenerationRequest, profile: ListeningTasteProfile) async -> Plan {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *), case .available = SystemLanguageModel.default.availability {
            var lines: [String] = []
            if !request.trimmedPrompt.isEmpty { lines.append("Request: \(request.trimmedPrompt)") }
            if !request.genres.isEmpty { lines.append("Genres: \(request.genres.joined(separator: ", "))") }
            if !request.moods.isEmpty { lines.append("Moods: \(request.moods.joined(separator: ", "))") }
            if !request.languages.isEmpty { lines.append("Song languages: \(request.languages.joined(separator: ", "))") }
            if !request.eras.isEmpty { lines.append("Eras: \(request.eras.joined(separator: ", "))") }
            if let activity = request.activity { lines.append("Activity: \(activity)") }
            if request.scope != .library {
                let artists = profile.topArtists.prefix(3).map(\.artist).joined(separator: ", ")
                if !artists.isEmpty { lines.append("Listener's top artists: \(artists)") }
            }
            let instructions = """
            You plan music playlists. Reply with these lines and nothing else:
            TITLE: <2-4 word playlist title>
            DESCRIPTION: <one short sentence describing the playlist>
            COUNT: <how many songs this playlist should have to feel complete, at least \(minimumSongs)>
            QUERY: <a concise music search query>
            Write between 3 and \(maxQueries) QUERY lines. Each query must respect every genre, mood, language and era given, \
            and the queries must differ from each other so the playlist has variety.
            """
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: lines.joined(separator: "\n"))
                var plan = Plan()
                for raw in response.content.split(whereSeparator: \.isNewline) {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let label = line[..<colon].uppercased()
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    guard !value.isEmpty else { continue }
                    if label.hasPrefix("TITLE") {
                        plan.title = value
                    } else if label.hasPrefix("DESCRIPTION") {
                        plan.summary = value
                    } else if label.hasPrefix("COUNT") {
                        plan.count = Int(value.filter(\.isNumber))
                    } else if label.hasPrefix("QUERY") {
                        plan.queries.append(value)
                    }
                }
                if !plan.queries.isEmpty {
                    plan.usedModel = true
                    return plan
                }
            } catch {
            }
        }
        #endif
        return Plan()
    }
}
