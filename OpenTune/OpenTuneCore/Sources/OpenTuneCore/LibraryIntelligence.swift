import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct LibraryQueryResult: Sendable {
    public var matchedSongs: [Song]
    public var suggestedSmartPlaylist: SmartPlaylist?
    public var explanation: String
    public var usedFoundationModels: Bool

    public init(
        matchedSongs: [Song],
        suggestedSmartPlaylist: SmartPlaylist? = nil,
        explanation: String,
        usedFoundationModels: Bool = false
    ) {
        self.matchedSongs = matchedSongs
        self.suggestedSmartPlaylist = suggestedSmartPlaylist
        self.explanation = explanation
        self.usedFoundationModels = usedFoundationModels
    }
}

/**
 * Deterministic natural-language library search and smart-playlist builder,
 * with optional Apple Foundation Models enhancement on iOS 26+ / macOS 26+.
 */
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

        // Check if query maps to a known collection/mix intent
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

        // Structured rule-based queries ("by <artist>", "genre:<g>", "short", "long", etc.)
        let built = buildSmartPlaylist(from: trimmed)
        if !built.rules.isEmpty {
            let evaluated = store.evaluate(built, now: now)
            return LibraryQueryResult(
                matchedSongs: evaluated,
                suggestedSmartPlaylist: built,
                explanation: "Matched \(evaluated.count) track(s) using smart rules."
            )
        }

        // Typo-tolerant free-text fallback across title, artist, album, and genre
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

        // Extract "by <artist>"
        if let byRange = lower.range(of: "by ") {
            let artistFragment = String(trimmed[byRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !artistFragment.isEmpty {
                rules.append(SmartPlaylistRule(field: .artist, comparison: .contains, value: artistFragment))
            }
        }

        // Extract "artist:<name>", "genre:<name>", "album:<name>"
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

    /**
     * Searches the library using Apple Foundation Models when available on iOS 26+ / macOS 26+,
     * falling back seamlessly to deterministic `search(_:in:now:)`.
     */
    public static func searchWithIntelligence(
        _ query: String,
        in store: LibraryStore,
        now: Date = Date()
    ) async -> LibraryQueryResult {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            if case .available = model.availability {
                do {
                    let session = LanguageModelSession(
                        instructions: "Extract concise music filter keywords (e.g. 'liked', 'downloaded', 'most played', 'forgotten', 'by <artist>', 'genre:<genre>') from the user's library search query. Reply with only the normalized filter phrase."
                    )
                    let response = try await session.respond(to: query)
                    let normalized = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !normalized.isEmpty {
                        var result = search(normalized, in: store, now: now)
                        if !result.matchedSongs.isEmpty {
                            result.usedFoundationModels = true
                            return result
                        }
                    }
                } catch {
                    // Fall back to deterministic search below
                }
            }
        }
        #endif
        return search(query, in: store, now: now)
    }
}

// MARK: - Typo-tolerant matching

/**
 * Small, dependency-free fuzzy matcher for offline library search. Every query
 * token must appear in the fields, either as a substring or as a word within a
 * small edit distance (1 for tokens up to 4 characters, 2 for longer ones).
 * Case, diacritics and punctuation are ignored.
 */
public enum FuzzyMatcher {
    /** Folds case and diacritics so "Beyoncé" and "beyonce" compare equal. */
    public static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func matches(query: String, in fields: [String]) -> Bool {
        score(query: query, in: fields) != nil
    }

    /**
     * Lower is better: 0 for an exact substring of the whole query, then the summed
     * edit distance of each token's best word. nil when some token has no close word.
     */
    public static func score(query: String, in fields: [String]) -> Int? {
        let q = normalize(query)
        guard !q.isEmpty else { return nil }
        let haystack = normalize(fields.joined(separator: " "))
        if haystack.contains(q) { return 0 }

        let tokens = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let words = haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !tokens.isEmpty, !words.isEmpty else { return nil }

        var total = 1
        for token in tokens {
            if haystack.contains(token) { continue }
            let allowed = maxDistance(for: token)
            // Partly typed words ("beatels" → "beatles", "queeen" → "queen") match at the
            // full allowance; a misspelt prefix of a longer word ("beatl" → "beatles") at one less.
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

    /** The items that match [query], best match first; ties keep their original order. */
    public static func rank<T>(_ items: [T], query: String, fields: (T) -> [String]) -> [T] {
        items.enumerated()
            .compactMap { offset, item in score(query: query, in: fields(item)).map { (offset, item, $0) } }
            .sorted { $0.2 != $1.2 ? $0.2 < $1.2 : $0.0 < $1.0 }
            .map(\.1)
    }

    static func maxDistance(for token: String) -> Int {
        switch token.count {
        case 0...2: return 0
        case 3...4: return 1
        default: return 2
        }
    }

    /** Edit distance between two strings, giving up early (returning limit + 1) once it exceeds [limit]. */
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

// MARK: - Duplicate detection

/** Finds library entries that are the same recording under different ids (e.g. a catalogue track and an import). */
public enum LibraryDuplicates {
    /** "Song (Official Audio)" by "Artist - Topic" and "song" by "artist" share one key. */
    public static func key(for song: Song) -> String {
        let cleaned = TrackNameCleaner.clean(title: song.title, artist: song.artist)
        let title = FuzzyMatcher.normalize(cleaned.title).filter { $0.isLetter || $0.isNumber }
        let artist = FuzzyMatcher.normalize(cleaned.artist).filter { $0.isLetter || $0.isNumber }
        return artist + "\u{1F}" + title
    }

    /** Groups of two or more distinct ids sharing a key, in first-seen order. */
    public static func groups(in songs: [Song]) -> [[Song]] {
        var order: [String] = []
        var buckets: [String: [Song]] = [:]
        for song in songs {
            let k = key(for: song)
            guard !k.hasSuffix("\u{1F}") else { continue } // no usable title
            if buckets[k] == nil { order.append(k) }
            if !(buckets[k]?.contains { $0.videoId == song.videoId } ?? false) {
                buckets[k, default: []].append(song)
            }
        }
        return order.compactMap { buckets[$0] }.filter { $0.count > 1 }
    }
}
