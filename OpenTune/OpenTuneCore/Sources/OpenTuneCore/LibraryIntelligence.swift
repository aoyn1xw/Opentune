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

        // Free-text fallback across title, artist, album, and genre
        let tokens = lower.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let all = store.allLibrarySongs()
        let matches = all.filter { song in
            let haystack = [song.title, song.artist, song.albumName ?? "", song.genre ?? ""]
                .joined(separator: " ")
                .lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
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
