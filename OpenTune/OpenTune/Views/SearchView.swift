import OpenTuneCore
import SwiftUI

enum SearchScope: String, CaseIterable, Identifiable {
    case all = "All"
    case songs = "Songs"
    case albums = "Albums"
    case artists = "Artists"
    case playlists = "Playlists"
    case inLibrary = "In Library"

    var id: String { rawValue }
}

struct SearchView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute

    @State private var query = ""
    @State private var scope: SearchScope = .all
    @State private var results: [SearchResult] = []
    @State private var suggestions: [String] = []
    @State private var searching = false
    @State private var structuredError: StructuredNetworkError?
    @State private var searched = ""
    @State private var isOnline = true
    @State private var searchTask: Task<Void, Never>?

    private var filteredOnlineResults: [SearchResult] {
        switch scope {
        case .all:
            return results
        case .songs:
            return results.filter {
                if case .topTrack = $0 { return true }
                if case .track = $0 { return true }
                return false
            }
        case .albums:
            return results.filter {
                if case let .browse(item) = $0 { return item.type == .album }
                return false
            }
        case .artists:
            return results.filter {
                if case let .browse(item) = $0 { return item.type == .artist }
                return false
            }
        case .playlists:
            return results.filter {
                if case let .browse(item) = $0 { return item.type == .playlist }
                return false
            }
        case .inLibrary:
            return []
        }
    }

    private var allLibrarySongsDeduplicated: [Song] {
        var seen = Set<String>()
        var combined: [Song] = []
        let sources = library.liked + library.downloads.map(\.song) + library.playlists.flatMap(\.songs) + library.recent
        for song in sources where seen.insert(song.videoId).inserted {
            combined.append(song)
        }
        return combined
    }

    private var offlineLibrarySongs: [Song] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return allLibrarySongsDeduplicated.filter { song in
            Self.fuzzyMatches(query: q, in: [song.title, song.artist, song.albumName ?? "", song.genre ?? ""])
        }
    }

    private var offlineLibraryPlaylists: [LocalPlaylist] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return library.playlists.filter { playlist in
            Self.fuzzyMatches(query: q, in: [playlist.name, playlist.description ?? ""])
        }
    }

    private var offlineLibrarySaved: [SavedCollection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return library.saved.filter { item in
            Self.fuzzyMatches(query: q, in: [item.title, item.subtitle])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            scopeBar

            List {
                if query.isEmpty, searched.isEmpty {
                    recentSearchesSection
                    if library.searches.isEmpty {
                        EmptyState(
                            systemImage: "magnifyingglass",
                            title: "Search OpenTune",
                            message: "Find songs, albums, artists, playlists, or search your offline library."
                        )
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }

                if scope != .inLibrary, !query.isEmpty, query != searched, !suggestions.isEmpty {
                    Section("Suggestions") {
                        ForEach(suggestions, id: \.self) { s in
                            Button {
                                Haptics.selection()
                                query = s
                                submit()
                            } label: {
                                Label(s, systemImage: "magnifyingglass")
                                    .foregroundStyle(AppTheme.primaryText)
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                }

                if scope == .inLibrary {
                    librarySearchResultsSection
                } else if searching {
                    LoadingState(message: "Searching…")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if !isOnline && !searched.isEmpty && results.isEmpty {
                    OfflineState(
                        title: "You're offline",
                        message: "Switch to “In Library” above to search your saved and downloaded music."
                    ) {
                        submit()
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if let structuredError {
                    ErrorState(message: structuredError.userMessage) {
                        submit()
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if !searched.isEmpty && filteredOnlineResults.isEmpty {
                    EmptyState(
                        systemImage: "magnifyingglass",
                        title: "Nothing found for “\(searched)”",
                        message: scope == .all ? "Try a different spelling or search In Library." : "Try switching the filter to All."
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(filteredOnlineResults) { r in
                        row(r)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background(AppTheme.background)
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Songs, albums, artists")
        .onSubmit(of: .search, submit)
        .onChange(of: query) { q in
            if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchTask?.cancel()
                searched = ""
                results = []
                suggestions = []
                structuredError = nil
            }
        }
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != searched, scope != .inLibrary else {
                suggestions = []
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let online = await NetworkMonitor.shared.isOnline
            guard online, !Task.isCancelled else { return }
            let fetched = (try? await MusicRepository.suggestions(trimmed)) ?? []
            guard !Task.isCancelled else { return }
            suggestions = fetched
        }
        .task {
            for await status in await NetworkMonitor.shared.updates() {
                isOnline = status.isConnected
            }
        }
    }

    // MARK: - Subviews

    private var scopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.xs) {
                ForEach(SearchScope.allCases) { item in
                    let isSelected = scope == item
                    Button {
                        Haptics.selection()
                        scope = item
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? .white : AppTheme.primaryText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? AnyShapeStyle(AppTheme.accent) : AnyShapeStyle(AppTheme.card),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal)
            .padding(.vertical, AppSpacing.xs)
        }
    }

    @ViewBuilder
    private var recentSearchesSection: some View {
        if !library.searches.isEmpty {
            Section {
                ForEach(library.searches, id: \.self) { s in
                    Button {
                        Haptics.selection()
                        query = s
                        submit()
                    } label: {
                        Label(s, systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(AppTheme.primaryText)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            library.removeSearch(s)
                        } label: {
                            Label("Remove", systemImage: "xmark")
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Recent searches")
                    Spacer()
                    Button("Clear") {
                        library.clearSearches()
                    }
                    .font(.caption)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var librarySearchResultsSection: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            EmptyState(
                systemImage: "square.stack.fill",
                title: "Search your library",
                message: "Typo-tolerant offline search across your liked songs, playlists, albums, and downloads."
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else if offlineLibrarySongs.isEmpty && offlineLibraryPlaylists.isEmpty && offlineLibrarySaved.isEmpty {
            EmptyState(
                systemImage: "magnifyingglass",
                title: "No library matches",
                message: "No local songs, playlists, or saved albums matched “\(trimmed)”."
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            if !offlineLibrarySongs.isEmpty {
                Section("Songs in Library") {
                    ForEach(Array(offlineLibrarySongs.enumerated()), id: \.element.videoId) { idx, song in
                        SongRow(song: song) {
                            player.play(offlineLibrarySongs, from: idx)
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            if !offlineLibraryPlaylists.isEmpty {
                Section("Playlists") {
                    ForEach(offlineLibraryPlaylists) { playlist in
                        Button {
                            openRoute?(.playlist(id: playlist.id))
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                PlaylistCover(playlist: playlist)
                                    .frame(width: 48, height: 48)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.primaryText)
                                    Text("\(playlist.songs.count) songs")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            if !offlineLibrarySaved.isEmpty {
                Section("Saved Albums & Playlists") {
                    ForEach(offlineLibrarySaved) { saved in
                        Button {
                            openRoute?(.of(browseId: saved.browseId, title: saved.title))
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                Artwork(url: saved.thumbnailUrl)
                                    .frame(width: 48, height: 48)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.primaryText)
                                    Text(saved.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ r: SearchResult) -> some View {
        switch r {
        case let .topTrack(song):
            Button {
                Haptics.selection()
                player.play([song])
            } label: {
                HStack(spacing: 14) {
                    Artwork(url: song.thumbnailUrl, size: Art.card, corner: 10)
                        .frame(width: 84, height: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Top result")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                        Text(song.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(2)
                        SubtitleLine(text: song.artist, explicit: song.isExplicit == true)
                    }
                    Spacer()
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(AppTheme.accent)
                }
                .padding(AppSpacing.sm)
                .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Top result: \(song.title) by \(song.artist)")

        case let .track(song):
            SongRow(song: song) {
                player.play([song])
            }

        case let .browse(item):
            Button {
                Haptics.selection()
                openRoute?(item.type == .artist || item.browseId.hasPrefix("UC") ? .artist(browseId: item.browseId) : .collection(browseId: item.browseId, title: item.title))
            } label: {
                HStack(spacing: AppSpacing.sm) {
                    Artwork(url: item.thumbnailUrl, circle: item.type == .artist)
                        .frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(1)
                        SubtitleLine(text: item.subtitle, explicit: item.explicit)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Search Execution

    private func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        searched = q
        library.recordSearch(q)
        suggestions = []

        if scope == .inLibrary {
            return
        }

        searchTask?.cancel()
        searching = true
        structuredError = nil

        searchTask = Task {
            defer {
                if !Task.isCancelled {
                    searching = false
                }
            }

            let online = await NetworkMonitor.shared.isOnline
            guard !Task.isCancelled else { return }
            isOnline = online
            guard online else {
                structuredError = .offline
                return
            }

            do {
                let fetched = try await MusicRepository.search(q)
                guard !Task.isCancelled else { return }
                results = fetched
                structuredError = nil
            } catch {
                guard !Task.isCancelled else { return }
                structuredError = StructuredNetworkError.from(error)
            }
        }
    }

    // MARK: - Typo-Tolerant Offline Matching

    private static func fuzzyMatches(query: String, in fields: [String]) -> Bool {
        let normalizedQuery = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let haystack = fields.joined(separator: " ").lowercased()
        if haystack.contains(normalizedQuery) {
            return true
        }

        let queryTokens = normalizedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let haystackWords = haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !queryTokens.isEmpty, !haystackWords.isEmpty else { return false }

        return queryTokens.allSatisfy { token in
            if haystack.contains(token) { return true }
            let maxDistance = token.count <= 4 ? 1 : 2
            return haystackWords.contains { word in
                abs(word.count - token.count) <= maxDistance && levenshtein(token, word) <= maxDistance
            }
        }
    }

    private static func levenshtein(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
