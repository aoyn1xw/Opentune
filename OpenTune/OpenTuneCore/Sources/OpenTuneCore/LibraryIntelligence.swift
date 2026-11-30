import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct LibraryQueryResult: Codable, Hashable, Sendable {
    public var matchedSongs: [Song]
    public var recommendedSongs: [Song]
    public var generatedPlaylists: [IntelligentMix]
    public var suggestedSmartPlaylist: SmartPlaylist?
    public var explanation: String
    public var usedFoundationModels: Bool
    public var excludedRecommendations: [ExcludedRecommendation]

    public init(
        matchedSongs: [Song],
        recommendedSongs: [Song] = [],
        generatedPlaylists: [IntelligentMix] = [],
        suggestedSmartPlaylist: SmartPlaylist? = nil,
        explanation: String,
        usedFoundationModels: Bool = false,
        excludedRecommendations: [ExcludedRecommendation] = []
    ) {
        self.matchedSongs = matchedSongs
        self.recommendedSongs = recommendedSongs
        self.generatedPlaylists = generatedPlaylists
        self.suggestedSmartPlaylist = suggestedSmartPlaylist
        self.explanation = explanation
        self.usedFoundationModels = usedFoundationModels
        self.excludedRecommendations = excludedRecommendations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        matchedSongs = try c.decodeIfPresent([Song].self, forKey: .matchedSongs) ?? []
        recommendedSongs = try c.decodeIfPresent([Song].self, forKey: .recommendedSongs) ?? []
        generatedPlaylists = try c.decodeIfPresent([IntelligentMix].self, forKey: .generatedPlaylists) ?? []
        suggestedSmartPlaylist = try c.decodeIfPresent(SmartPlaylist.self, forKey: .suggestedSmartPlaylist)
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation) ?? ""
        usedFoundationModels = try c.decodeIfPresent(Bool.self, forKey: .usedFoundationModels) ?? false
        excludedRecommendations = try c.decodeIfPresent([ExcludedRecommendation].self, forKey: .excludedRecommendations) ?? []
    }
}

public enum LibraryIntelligence {
    public static func search(
        _ query: String,
        in store: LibraryStore,
        now: Date = Date()
    ) -> LibraryQueryResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return LibraryQueryResult(matchedSongs: [], explanation: "Enter a query to search your library.")
        }

        let lower = trimmed.lowercased()

        if lower.contains("most played") || lower.contains("top tracks") || lower.contains("heavy rotation") {
            let sp = buildSmartPlaylist(from: trimmed, name: "Most Played")
            let songs = store.evaluate(sp, now: now).sorted {
                store.playCount(for: $0.videoId) > store.playCount(for: $1.videoId)
            }
            return LibraryQueryResult(
                matchedSongs: songs,
                suggestedSmartPlaylist: sp,
                explanation: "Matched your most-played tracks."
            )
        }

        if lower.contains("forgotten") || lower.contains("rediscover") {
            let sp = buildSmartPlaylist(from: trimmed, name: "Forgotten Favorites")
            let songs = store.evaluate(sp, now: now)
            return LibraryQueryResult(
                matchedSongs: songs,
                suggestedSmartPlaylist: sp,
                explanation: "Matched tracks you haven't played in over 30 days."
            )
        }

        if lower.contains("late night") || lower.contains("chill") || lower.contains("relax") {
            let mixes = RecommendationEngine.generateMixes(from: store, now: now)
            if let mix = mixes.first(where: { $0.type == .lateNightMix || $0.type == .relaxationMix }) {
                return LibraryQueryResult(
                    matchedSongs: mix.songs,
                    suggestedSmartPlaylist: buildSmartPlaylist(from: trimmed, name: mix.title),
                    explanation: "Matched tracks suited for late-night or relaxed listening."
                )
            }
        }

        if lower.contains("unplayed") || lower.contains("never played") {
            let sp = buildSmartPlaylist(from: trimmed, name: "Unplayed Library")
            let songs = store.evaluate(sp, now: now)
            return LibraryQueryResult(
                matchedSongs: songs,
                suggestedSmartPlaylist: sp,
                explanation: "Matched songs in your library with zero plays."
            )
        }

        if lower.contains("downloaded") || lower.contains("offline") {
            let sp = buildSmartPlaylist(from: trimmed, name: "Offline Downloads")
            let songs = store.evaluate(sp, now: now)
            return LibraryQueryResult(
                matchedSongs: songs,
                suggestedSmartPlaylist: sp,
                explanation: "Matched tracks available offline."
            )
        }

        if lower.contains("liked") || lower.contains("favorite") {
            let sp = buildSmartPlaylist(from: trimmed, name: "Liked Songs")
            let songs = store.evaluate(sp, now: now)
            return LibraryQueryResult(
                matchedSongs: songs,
                suggestedSmartPlaylist: sp,
                explanation: "Matched your liked songs."
            )
        }

        let built = buildSmartPlaylist(from: trimmed)
        if !built.rules.isEmpty {
            let evaluated = store.evaluate(built, now: now)
            return LibraryQueryResult(
                matchedSongs: evaluated,
                suggestedSmartPlaylist: built,
                explanation: "Matched \(evaluated.count) track(s) using smart rules."
            )
        }

        let matches = FuzzyMatcher.rank(store.allLibrarySongs(), query: trimmed) { song in
            [song.title, song.artist, song.albumName ?? "", song.genre ?? ""]
        }
        return LibraryQueryResult(
            matchedSongs: matches,
            suggestedSmartPlaylist: nil,
            explanation: "Matched \(matches.count) track(s) in your library."
        )
    }

    public static func buildSmartPlaylist(from prompt: String, name: String? = nil) -> SmartPlaylist {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        var rules: [SmartPlaylistRule] = []
        var matchAll = true

        if lower.contains("most played") || lower.contains("top tracks") || lower.contains("heavy rotation") {
            rules.append(SmartPlaylistRule(field: .playCount, comparison: .atLeast, value: "2"))
        }
        if lower.contains("forgotten") || lower.contains("rediscover") {
            rules.append(SmartPlaylistRule(field: .playCount, comparison: .atLeast, value: "1"))
            rules.append(SmartPlaylistRule(field: .lastPlayed, comparison: .olderThanDays, value: "30"))
        }
        if lower.contains("unplayed") || lower.contains("never played") {
            rules.append(SmartPlaylistRule(field: .playCount, comparison: .equals, value: "0"))
        }
        if lower.contains("liked") || lower.contains("favorite") {
            rules.append(SmartPlaylistRule(field: .isLiked, comparison: .isTrue))
        }
        if lower.contains("downloaded") || lower.contains("offline") {
            rules.append(SmartPlaylistRule(field: .isDownloaded, comparison: .isTrue))
        }
        if lower.contains("recently added") || lower.contains("new") {
            rules.append(SmartPlaylistRule(field: .dateAdded, comparison: .withinDays, value: "14"))
        }
        if lower.contains("short") {
            rules.append(SmartPlaylistRule(field: .duration, comparison: .lessThan, value: "180"))
        }
        if lower.contains("long") {
            rules.append(SmartPlaylistRule(field: .duration, comparison: .greaterThan, value: "300"))
        }
        if lower.contains("late night") || lower.contains("chill") || lower.contains("relax") {
            rules.append(SmartPlaylistRule(field: .skipCount, comparison: .atMost, value: "1"))
        }
        if lower.contains("recently discovered") || lower.contains("new discoveries") {
            rules.append(SmartPlaylistRule(field: .recentlyDiscovered, comparison: .withinDays, value: "30"))
        }
        if lower.contains("on repeat") || lower.contains("frequently played") {
            rules.append(SmartPlaylistRule(field: .listeningFrequency, comparison: .atLeast, value: "2"))
        }
        if lower.contains(" or ") {
            matchAll = false
        }

        if let byRange = lower.range(of: "by ") {
            let artistFragment = String(trimmed[byRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !artistFragment.isEmpty {
                rules.append(SmartPlaylistRule(field: .artist, comparison: .contains, value: artistFragment))
            }
        }

        for prefix in ["artist:", "genre:", "album:"] {
            if let range = lower.range(of: prefix) {
                let value = String(trimmed[range.upperBound...])
                    .components(separatedBy: " ")
                    .first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !value.isEmpty {
                    let field: SmartPlaylistRule.Field
                    switch prefix {
                    case "artist:": field = .artist
                    case "genre:": field = .genre
                    default: field = .album
                    }
                    rules.append(SmartPlaylistRule(field: field, comparison: .contains, value: value))
                }
            }
        }

        let resolvedName = name ?? (trimmed.isEmpty ? "Smart Playlist" : trimmed.capitalized)
        return SmartPlaylist(
            id: "spl-" + UUID().uuidString.prefix(8).lowercased(),
            name: resolvedName,
            rules: rules,
            matchAll: matchAll
        )
    }

    public static func generateActivityPlaylists(
        for store: LibraryStore,
        source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        now: Date = Date(),
        limitPerPlaylist: Int = 20
    ) async -> [IntelligentMix] {
        await generateActivityPlaylistsWithVerification(
            for: store, source: source, now: now, limitPerPlaylist: limitPerPlaylist
        ).mixes
    }

    public static func generateActivityPlaylistsWithVerification(
        for store: LibraryStore,
        source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        now: Date = Date(),
        limitPerPlaylist: Int = 20
    ) async -> (mixes: [IntelligentMix], excluded: [ExcludedRecommendation]) {
        let (mixes, _) = await RecommendationEngine.generatePersonalizedMixes(
            from: store,
            source: source,
            now: now,
            limitPerMix: limitPerPlaylist
        )
        let profile = RecommendationEngine.buildTasteProfile(from: store, now: now)
        return verifyFreshMixes(mixes, seeds: profile.seedSongs)
    }

    private static func verifyFreshMixes(
        _ mixes: [IntelligentMix], seeds: [Song]
    ) -> (mixes: [IntelligentMix], excluded: [ExcludedRecommendation]) {
        let freshTypes: Set<IntelligentMixType> = [
            .recommendedForYou, .discoveryMix, .activityMix, .artistRadioMix, .genreExplorerMix,
        ]
        var verified: [IntelligentMix] = []
        var excluded: [ExcludedRecommendation] = []
        for mix in mixes {
            guard freshTypes.contains(mix.type) else {
                verified.append(mix)
                continue
            }
            let (kept, dropped) = RecordingMetadataVerifier.verifyRecommendations(mix.songs, againstSeeds: seeds)
            excluded.append(contentsOf: dropped)
            guard !kept.isEmpty else { continue }
            verified.append(IntelligentMix(
                id: mix.id, type: mix.type, title: mix.title, subtitle: mix.subtitle, songs: kept, seedArtists: mix.seedArtists
            ))
        }
        return (verified, excluded)
    }

    public static func searchWithIntelligence(
        _ query: String,
        in store: LibraryStore,
        source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        now: Date = Date(),
        priority: BackgroundWorkPriority = .userRequested
    ) async -> LibraryQueryResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return LibraryQueryResult(matchedSongs: [], explanation: "Enter a prompt to discover new music or build a playlist.")
        }

        let useGlobalCache = source is InnertubeRecommendationSource
        let cacheKey = IntelligenceCache.makeKey(
            query: trimmed,
            libraryFingerprint: store.libraryFingerprint,
            historyRevision: store.historyCount
        )
        if useGlobalCache, let cached = await IntelligenceCache.shared.cachedQueryResult(forKey: cacheKey, allowStale: false) {
            return cached.result
        }

        return await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: priority) {
            let lower = trimmed.lowercased()
            let isExplicitLibraryFilter = isLibraryFilterQuery(lower)
            let isDiscoveryPrompt = isDiscoveryIntent(lower)

            var usedFM = false
            var fmSearchQueries: [String] = []
            var fmPlaylistTitle: String?

            var localResult = search(trimmed, in: store, now: now)
            let profile = RecommendationEngine.buildTasteProfile(from: store, now: now)
            let allowFM: Bool
            if priority <= .userRequested {
                allowFM = true
            } else {
                allowFM = await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI()
            }

            #if canImport(FoundationModels)
            if allowFM, #available(iOS 26.0, macOS 26.0, *) {
                let model = SystemLanguageModel.default
                if case .available = model.availability {
                    let artistContext = profile.topArtists.prefix(3).map(\.artist).joined(separator: ", ")
                    let genreContext = profile.topGenres.prefix(2).map(\.genre).joined(separator: ", ")

                    if isExplicitLibraryFilter && !isDiscoveryPrompt {
                        if localResult.matchedSongs.isEmpty {
                            do {
                                let session = LanguageModelSession(
                                    instructions: "Extract concise music filter keywords (e.g. 'liked', 'downloaded', 'most played', 'forgotten', 'by <artist>', 'genre:<genre>') from the user's library search query. Reply with only the normalized filter phrase."
                                )
                                let response = try await session.respond(to: trimmed)
                                let normalized = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !normalized.isEmpty {
                                    let fmLocal = search(normalized, in: store, now: now)
                                    if !fmLocal.matchedSongs.isEmpty {
                                        localResult = fmLocal
                                        localResult.usedFoundationModels = true
                                        if useGlobalCache {
                                            await IntelligenceCache.shared.storeQueryResult(localResult, forKey: cacheKey)
                                        }
                                        return localResult
                                    }
                                }
                            } catch {
                            }
                        }
                    } else {
                        do {
                            let session = LanguageModelSession(
                                instructions: """
                                You are a music discovery assistant. Given a user request and their top artists/genres, reply with exactly 3 lines:
                                TITLE: <short 2-4 word playlist title>
                                QUERY1: <concise YouTube Music search query for new songs>
                                QUERY2: <second diverse YouTube Music search query>
                                """
                            )
                            let prompt = "Request: \(trimmed)\nTop artists: \(artistContext)\nTop genres: \(genreContext)"
                            let response = try await session.respond(to: prompt)
                            let lines = response.content.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            for line in lines {
                                if line.uppercased().hasPrefix("TITLE:") {
                                    let t = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !t.isEmpty { fmPlaylistTitle = t }
                                } else if line.uppercased().hasPrefix("QUERY1:") || line.uppercased().hasPrefix("QUERY2:") {
                                    let q = String(line.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !q.isEmpty { fmSearchQueries.append(q) }
                                }
                            }
                            if !fmSearchQueries.isEmpty { usedFM = true }
                        } catch {
                        }
                    }
                }
            }
            #endif

            if isExplicitLibraryFilter && !isDiscoveryPrompt && !localResult.matchedSongs.isEmpty {
                if useGlobalCache {
                    await IntelligenceCache.shared.storeQueryResult(localResult, forKey: cacheKey)
                }
                return localResult
            }

            if isGenericRecommendationPrompt(lower) {
                let (mixes, fresh) = await RecommendationEngine.generatePersonalizedMixes(
                    from: store,
                    source: source,
                    now: now,
                    limitPerMix: 20
                )
                let unownedMixes = mixes.filter {
                    $0.type == .recommendedForYou || $0.type == .discoveryMix || $0.type == .activityMix || $0.type == .artistRadioMix || $0.type == .genreExplorerMix
                }
                let (verifiedFresh, excludedFresh) = RecordingMetadataVerifier.verifyRecommendations(fresh, againstSeeds: profile.seedSongs)
                let (verifiedMixes, excludedFromMixes) = verifyFreshMixes(unownedMixes, seeds: profile.seedSongs)
                var seenExcluded = Set<String>()
                let excluded = (excludedFresh + excludedFromMixes).filter { seenExcluded.insert($0.song.videoId).inserted }
                let summaryArtists = profile.topArtists.prefix(2).map(\.artist).joined(separator: " & ")
                let explanation: String
                if fresh.isEmpty {
                    explanation = "Connect to the internet to discover new tracks outside your library."
                } else if verifiedFresh.isEmpty {
                    explanation = "The new tracks found were versions of songs already in your library."
                } else if summaryArtists.isEmpty {
                    explanation = "Found \(verifiedFresh.count) new track(s) not in your library and \(verifiedMixes.count) ready-made playlist(s)."
                } else {
                    explanation = "Picked \(verifiedFresh.count) new track(s) based on \(summaryArtists) — excluding songs already in your library."
                }
                let output = LibraryQueryResult(
                    matchedSongs: [],
                    recommendedSongs: verifiedFresh,
                    generatedPlaylists: verifiedMixes,
                    suggestedSmartPlaylist: nil,
                    explanation: explanation,
                    usedFoundationModels: false,
                    excludedRecommendations: excluded
                )
                if useGlobalCache && !verifiedFresh.isEmpty {
                    await IntelligenceCache.shared.storeQueryResult(output, forKey: cacheKey)
                }
                return output
            }

            let queries = fmSearchQueries.isEmpty ? buildDiscoveryQueries(from: trimmed, profile: profile) : fmSearchQueries
            let seedSong = findSeedSong(for: trimmed, in: store, profile: profile)

            var fetched: [Song] = []
            await withTaskGroup(of: [Song].self) { group in
                for q in queries.prefix(3) {
                    group.addTask {
                        (try? await source.searchSongs(q)) ?? []
                    }
                }
                if let seedSong {
                    group.addTask {
                        (try? await source.radio(after: seedSong)) ?? []
                    }
                }
                for await batch in group {
                    fetched.append(contentsOf: batch)
                }
            }

            let freshRecommended = RecommendationEngine.filterNewRecommendations(fetched, excluding: profile, limit: 25)
            let playlistTitle = fmPlaylistTitle ?? derivePlaylistTitle(from: trimmed)

            let (verifiedRecommended, excluded) = RecordingMetadataVerifier.verifyRecommendations(
                freshRecommended, againstSeeds: seedSong.map { [$0] } ?? []
            )

            var generatedPlaylists: [IntelligentMix] = []
            if !verifiedRecommended.isEmpty {
                generatedPlaylists.append(
                    IntelligentMix(
                        id: "ai-\(playlistTitle.lowercased().replacingOccurrences(of: " ", with: "-"))",
                        type: .recommendedForYou,
                        title: playlistTitle,
                        subtitle: "Generated from \"\(trimmed)\" — all new tracks",
                        songs: verifiedRecommended,
                        seedArtists: Array(profile.topArtists.prefix(3).map(\.artist))
                    )
                )
            }

            let explanation: String
            if !verifiedRecommended.isEmpty {
                explanation = "Recommended \(verifiedRecommended.count) new track(s) outside your library for \"\(trimmed)\"."
            } else if !freshRecommended.isEmpty {
                explanation = "The new tracks found for \"\(trimmed)\" were versions of songs already in your library."
            } else if !localResult.matchedSongs.isEmpty {
                if useGlobalCache {
                    await IntelligenceCache.shared.storeQueryResult(localResult, forKey: cacheKey)
                }
                return localResult
            } else {
                explanation = "No new tracks found for \"\(trimmed)\". Try another mood, artist, or genre."
            }

            let finalResult = LibraryQueryResult(
                matchedSongs: isExplicitLibraryFilter ? localResult.matchedSongs : [],
                recommendedSongs: verifiedRecommended,
                generatedPlaylists: generatedPlaylists,
                suggestedSmartPlaylist: localResult.suggestedSmartPlaylist,
                explanation: explanation,
                usedFoundationModels: usedFM,
                excludedRecommendations: excluded
            )
            if useGlobalCache && (!verifiedRecommended.isEmpty || !finalResult.matchedSongs.isEmpty) {
                await IntelligenceCache.shared.storeQueryResult(finalResult, forKey: cacheKey)
            }
            return finalResult
        }
    }

    private static func isLibraryFilterQuery(_ lower: String) -> Bool {
        let libraryKeywords = [
            "most played", "top tracks", "heavy rotation",
            "forgotten", "rediscover", "unplayed", "never played",
            "downloaded", "offline", "liked", "favorite",
            "recently added", "recently discovered", "on repeat",
            "frequently played", "artist:", "genre:", "album:"
        ]
        return libraryKeywords.contains { lower.contains($0) }
    }

    private static func isDiscoveryIntent(_ lower: String) -> Bool {
        let discoveryKeywords = [
            "recommend", "new", "discover", "fresh", "similar",
            "like ", "playlist", "mix", "vibe", "mood",
            "surprise", "explore", "outside my library", "unowned",
            "for me", "for my"
        ]
        return discoveryKeywords.contains { lower.contains($0) }
    }

    private static func isGenericRecommendationPrompt(_ lower: String) -> Bool {
        let genericPhrases = [
            "new for me", "for me", "recommend", "recommendations",
            "discover", "surprise me", "what should i listen to",
            "songs i might like", "something new", "made for me"
        ]
        if genericPhrases.contains(lower) { return true }
        return (lower.contains("recommend") || lower.contains("songs i might like") || lower.contains("made for me"))
            && !lower.contains("similar to") && !lower.contains("like ")
    }

    private static func buildDiscoveryQueries(from prompt: String, profile: ListeningTasteProfile) -> [String] {
        let fillerWords: Set<String> = [
            "recommend", "recommendations", "songs", "tracks", "music", "playlist",
            "make", "me", "a", "an", "the", "for", "new", "fresh", "find", "give",
            "some", "similar", "to", "like", "vibes", "mix", "with", "of"
        ]
        let tokens = prompt.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !fillerWords.contains($0) }
        let cleaned = tokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let core = cleaned.isEmpty ? prompt : cleaned

        var queries: [String] = [core]
        if let topArtist = profile.topArtists.first?.artist,
           !core.localizedCaseInsensitiveContains(topArtist) {
            queries.append("\(core) \(topArtist)")
        }
        if let topGenre = profile.topGenres.first?.genre,
           !core.localizedCaseInsensitiveContains(topGenre) {
            queries.append("\(topGenre) \(core)")
        }
        return Array(NSOrderedSet(array: queries).array.compactMap { $0 as? String })
    }

    private static func findSeedSong(for prompt: String, in store: LibraryStore, profile: ListeningTasteProfile) -> Song? {
        let all = store.allLibrarySongs().filter { !$0.isLocalTrack && !$0.videoId.isEmpty }
        if let directMatch = FuzzyMatcher.rank(all, query: prompt, fields: { [$0.title, $0.artist, $0.genre ?? ""] }).first {
            return directMatch
        }
        return profile.seedSongs.first
    }

    private static func derivePlaylistTitle(from prompt: String) -> String {
        let lower = prompt.lowercased()
        let stripped = lower
            .replacingOccurrences(of: "make me a ", with: "")
            .replacingOccurrences(of: "recommend ", with: "")
            .replacingOccurrences(of: "playlist", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = stripped.isEmpty ? prompt : stripped
        return base.capitalized
    }
}

public enum FuzzyMatcher {
    private static let normLock = NSLock()
    private nonisolated(unsafe) static var normCache: [String: String] = [:]

    public static func purgeCache() {
        normLock.withLock { normCache.removeAll() }
    }

    public static func normalize(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        if s.count <= 96, let hit = normLock.withLock({ normCache[s] }) {
            return hit
        }
        var asciiOnly = true
        for byte in s.utf8 where byte >= 0x80 {
            asciiOnly = false
            break
        }
        let result: String
        if asciiOnly {
            result = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            result = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.count <= 96 {
            normLock.withLock {
                if normCache.count >= 8_192 { normCache.removeAll(keepingCapacity: true) }
                normCache[s] = result
            }
        }
        return result
    }

    public static func matches(query: String, in fields: [String]) -> Bool {
        score(query: query, in: fields) != nil
    }

    public static func score(query: String, in fields: [String]) -> Int? {
        let q = normalize(query)
        guard !q.isEmpty else { return nil }
        let tokens = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return scorePreprocessed(normalizedQuery: q, queryTokens: tokens, in: fields)
    }

    private static func scorePreprocessed(normalizedQuery q: String, queryTokens tokens: [String], in fields: [String]) -> Int? {
        let haystack = normalize(fields.joined(separator: " "))
        if haystack.contains(q) { return 0 }

        let words = haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !tokens.isEmpty, !words.isEmpty else { return nil }

        var total = 1
        for token in tokens {
            if haystack.contains(token) { continue }
            let allowed = maxDistance(for: token)
            let prefixAllowed = max(0, allowed - 1)
            var best: Int?
            for word in words {
                if abs(word.count - token.count) <= allowed {
                    let d = levenshtein(token, word, limit: allowed)
                    if d <= allowed { best = min(best ?? .max, d) }
                }
                if word.count > token.count, prefixAllowed > 0 {
                    let d = levenshtein(token, String(word.prefix(token.count)), limit: prefixAllowed)
                    if d <= prefixAllowed { best = min(best ?? .max, d) }
                }
            }
            guard let found = best else { return nil }
            total += found
        }
        return total
    }

    public static func rank<T>(_ items: [T], query: String, fields: (T) -> [String]) -> [T] {
        let q = normalize(query)
        guard !q.isEmpty else { return [] }
        let tokens = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let scored: [(offset: Int, item: T, score: Int)] = items.enumerated().compactMap { offset, item in
            guard let s = scorePreprocessed(normalizedQuery: q, queryTokens: tokens, in: fields(item)) else { return nil }
            return (offset: offset, item: item, score: s)
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score < $1.score : $0.offset < $1.offset }
            .map(\.item)
    }

    static func maxDistance(for token: String) -> Int {
        switch token.count {
        case 0...2: return 0
        case 3...4: return 1
        default: return 2
        }
    }

    public static func levenshtein(_ lhs: String, _ rhs: String, limit: Int = .max) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            var rowMin = curr[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                rowMin = min(rowMin, curr[j])
            }
            if limit != .max && rowMin > limit { return limit + 1 }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}

public enum LibraryDuplicates {
    private static let keyLock = NSLock()
    private nonisolated(unsafe) static var keyCache: [String: String] = [:]

    public static func purgeCache() {
        keyLock.withLock { keyCache.removeAll() }
    }

    public static func key(for song: Song) -> String {
        let lookup = "\(song.title)\u{1F}\(song.artist)"
        if let hit = keyLock.withLock({ keyCache[lookup] }) {
            return hit
        }
        let cleaned = TrackNameCleaner.clean(title: song.title, artist: song.artist)
        let title = FuzzyMatcher.normalize(cleaned.title).filter { $0.isLetter || $0.isNumber }
        let artist = FuzzyMatcher.normalize(cleaned.artist).filter { $0.isLetter || $0.isNumber }
        let computed = artist + "\u{1F}" + title
        keyLock.withLock {
            if keyCache.count >= 8_192 { keyCache.removeAll(keepingCapacity: true) }
            keyCache[lookup] = computed
        }
        return computed
    }

    public static func groups(in songs: [Song]) -> [[Song]] {
        var order: [String] = []
        var buckets: [String: [Song]] = [:]
        for song in songs {
            let k = key(for: song)
            guard !k.hasSuffix("\u{1F}") else { continue }
            if buckets[k] == nil { order.append(k) }
            if !(buckets[k]?.contains { $0.videoId == song.videoId } ?? false) {
                buckets[k, default: []].append(song)
            }
        }
        return order.compactMap { buckets[$0] }.filter { $0.count > 1 }
    }
}
