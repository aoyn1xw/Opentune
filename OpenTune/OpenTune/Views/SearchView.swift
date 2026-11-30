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

    /**
     * YouTube Music's search-filter parameters, which return a full page of one kind
     * of result instead of the mixed "All" page.
     */
    var innertubeParams: String? {
        switch self {
        case .songs: return MusicCatalogSearch.songsParams
        case .albums: return "EgWKAQIYAWoMEA4QChADEAQQCRAF"
        case .artists: return "EgWKAQIgAWoMEA4QChADEAQQCRAF"
        case .playlists: return "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU="
        case .all, .inLibrary: return nil
        }
    }
}

/** A search query waiting for the Search tab, which may not exist yet when the request arrives. */
@MainActor
enum PendingSearchQuery {
    private static var value: String?

    static func set(_ query: String?) {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        value = trimmed?.isEmpty == false ? trimmed : nil
    }

    static func take() -> String? {
        defer { value = nil }
        return value
    }
}

struct SearchView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute

    @State private var query = ""
    @State private var scope: SearchScope = .all
    @FocusState private var searchFocused: Bool
    @State private var results: [SearchResult] = []
    @State private var suggestions: [String] = []
    @State private var searching = false
    @State private var structuredError: StructuredNetworkError?
    @State private var searched = ""
    @State private var isOnline = true
    @State private var searchTask: Task<Void, Never>?
    /** Increments with every request; a response is applied only if it is still the latest. */
    @State private var requestToken = 0
    /** The query and scope the visible `results` belong to. */
    @State private var resultsKey = ""
    /** Token for the next page of a filtered search; nil when there's no more. */
    @State private var continuation: String?
    @State private var loadingMore = false
    /** A failed page keeps its token and shows a retry instead of ending pagination silently. */
    @State private var loadMoreError = false
    /** The keyboard is raised only on first appearance — not when returning from a pushed detail page. */
    @State private var didFocusOnce = false
    /** Provider shelves for the empty-state browse categories (Home's data, fetched once per presentation). */
    @State private var browseShelves: [HomeShelf] = []
    @State private var selectedBrowseShelf: HomeShelf?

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

    /** Liked, imported, downloaded, playlist and history songs, without repeats. */
    private var allLibrarySongsDeduplicated: [Song] { library.allLibrarySongs }

    private var offlineLibrarySongs: [Song] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return FuzzyMatcher.rank(allLibrarySongsDeduplicated, query: q) { song in
            [song.title, song.artist, song.albumName ?? "", song.genre ?? ""]
        }
    }

    private var offlineLibraryPlaylists: [LocalPlaylist] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return FuzzyMatcher.rank(library.playlists, query: q) { [$0.name, $0.description ?? ""] }
    }

    private var offlineLibrarySaved: [SavedCollection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return FuzzyMatcher.rank(library.saved, query: q) { [$0.title, $0.subtitle] }
    }

    /** Recent searches that start with or contain what's typed, for the suggestion list. */
    private var matchingRecentSearches: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return library.searches.filter { $0.localizedCaseInsensitiveContains(q) && $0.caseInsensitiveCompare(q) != .orderedSame }.prefix(3).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            scopeBar

            List {
                if query.isEmpty, searched.isEmpty {
                    recentSearchesSection
                    browseCategoriesSection
                }

                if scope == .inLibrary {
                    librarySearchResultsSection
                } else if !isOnline && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // Offline: fall back to the library so search still finds something playable.
                    Label("You're offline — showing matches from your library.", systemImage: "wifi.slash")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(AppTheme.subtle)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    librarySearchResultsSection
                } else if searching && filteredOnlineResults.isEmpty {
                    ContentUnavailableView {
                        ProgressView("Searching…")
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if let structuredError, structuredError != .offline {
                    ContentUnavailableView {
                        Label("Couldn't search", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(structuredError.userMessage)
                    } actions: {
                        Button("Try again") { submit() }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if !searched.isEmpty && filteredOnlineResults.isEmpty {
                    ContentUnavailableView(
                        "Nothing found for “\(searched)”",
                        systemImage: "magnifyingglass",
                        description: Text(scope == .all ? "Try a different spelling or search In Library." : "Try switching the filter to All.")
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(filteredOnlineResults) { r in
                        row(r)
                            .listRowBackground(Color.clear)
                    }
                    if continuation != nil {
                        HStack {
                            Spacer()
                            if loadingMore {
                                ProgressView("Loading more…")
                            } else if loadMoreError {
                                Button("Couldn't load more — Try again") {
                                    loadMoreError = false
                                    loadMore()
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(AppTheme.textAccent)
                            } else {
                                // An explicit footer row, like Home's: the
                                // spinner shows while the next page loads;
                                // the row's onAppear below fires loadMore.
                                ProgressView("Loading more…")
                            }
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        // Auto-pagination only: the old explicit button was
                        // unreachable (auto-load fired first) and could fire
                        // twice on scroll-back. A failed page doesn't re-fire
                        // on appear — the retry button is the only way back.
                        .onAppear { if !loadMoreError { loadMore() } }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .bottomScrollClearance()
        }
        .background(AppTheme.background)
        .sheet(item: $selectedBrowseShelf) { shelf in
            ShelfFullListView(title: shelf.title, items: shelf.items) { item in
                openShelfItem(item)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: scope == .inLibrary ? "Search your library" : "Songs, albums, artists")
        .accessibilityIdentifier("search-field")
        .searchFocused($searchFocused)
        .searchSuggestions {
            if scope != .inLibrary {
                ForEach(matchingRecentSearches, id: \.self) { s in
                    Label(s, systemImage: "clock.arrow.circlepath")
                        .searchCompletion(s)
                }
                ForEach(suggestions.filter { !matchingRecentSearches.contains($0) }, id: \.self) { s in
                    Label(s, systemImage: "magnifyingglass")
                        .searchCompletion(s)
                }
            }
        }
        .onSubmit(of: .search) { submit() }
        .onReceive(NotificationCenter.default.publisher(for: .openTuneFocusSearch)) { _ in
            DispatchQueue.main.async { consumePendingQuery() }
        }
        .onAppear {
            consumePendingQuery()
            // Search opens from Discover's toolbar to be typed in: focus the
            // field so the keyboard is already up — but only the first time.
            // Returning from a pushed detail page must not re-raise it.
            if !didFocusOnce {
                didFocusOnce = true
                searchFocused = true
            }
        }
        .onChange(of: query) { _, q in
            if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cancelInFlightSearch()
                searched = ""
                results = []
                continuation = nil
                resultsKey = ""
                suggestions = []
                structuredError = nil
            }
        }
        .onChange(of: scope) { _, newScope in
            // A filter change re-runs the current query with that filter's full results page.
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard newScope != .inLibrary, !trimmed.isEmpty else {
                cancelInFlightSearch()
                return
            }
            performSearch(trimmed)
        }
        .task(id: query) {
            // Debounce: wait for a pause in typing, then fetch suggestions and live results.
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, scope != .inLibrary else {
                suggestions = []
                return
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let online = await NetworkMonitor.shared.isOnline
            guard !Task.isCancelled else { return }
            guard online else {
                // Offline: don't leave the previous query's suggestions up.
                suggestions = []
                return
            }
            async let fetchedSuggestions = (try? await MusicCatalogSearch.shared.suggestions(trimmed)) ?? []
            if resultsKey != Self.key(trimmed, scope) {
                performSearch(trimmed)
            }
            let fetched = await fetchedSuggestions
            guard !Task.isCancelled, query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            suggestions = fetched
        }
        .task {
            for await status in await NetworkMonitor.shared.updates() {
                isOnline = status.isConnected
            }
        }
    }

    // MARK: - Subviews

    /** Browse categories for the empty state (no query, no recents): the provider shelves Home fetches, loaded once per presentation. Tapping a shelf opens its full list; until they load, and when the fetch fails or the device is offline, the plain search prompt shows. */
    private var browseCategoriesSection: some View {
        Group {
            if !browseShelves.isEmpty {
                Section("Browse") {
                    ForEach(browseShelves) { shelf in
                        Button {
                            selectedBrowseShelf = shelf
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(shelf.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(2)
                                    if !shelf.strapline.isEmpty {
                                        Text(shelf.strapline)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.subtle)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Search OpenTune",
                    systemImage: "magnifyingglass",
                    description: Text("Find songs, albums, artists, playlists, or search your offline library.")
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .task {
            // No loading placeholder: the search prompt shows until the
            // shelves arrive, then they take its place.
            guard browseShelves.isEmpty else { return }
            if let page = try? await MusicRepository.home() {
                browseShelves = page.shelves
            }
        }
    }

    private var scopeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.xs) {
                ForEach(SearchScope.allCases) { item in
                    FilterChip(title: item.rawValue, isSelected: scope == item) {
                        scope = item
                    }
                    .accessibilityIdentifier("search-scope-\(item.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))")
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
                // Eight, not all twenty: the full list pushed results off the first screen.
                ForEach(Array(library.searches.prefix(8)), id: \.self) { s in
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
                    .accessibilityLabel("Clear recent searches")
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var librarySearchResultsSection: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ranked once per body: each of these fuzzy-ranks the whole library,
        // and the computed properties used to be re-read per check and per row.
        let offlineLibrarySongs = self.offlineLibrarySongs
        let offlineLibraryPlaylists = self.offlineLibraryPlaylists
        let offlineLibrarySaved = self.offlineLibrarySaved
        if trimmed.isEmpty {
            ContentUnavailableView(
                "Search your library",
                systemImage: "square.stack.fill",
                description: Text("Typo-tolerant offline search across your liked songs, playlists, albums, and downloads.")
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else if offlineLibrarySongs.isEmpty && offlineLibraryPlaylists.isEmpty && offlineLibrarySaved.isEmpty {
            ContentUnavailableView(
                "No library matches",
                systemImage: "magnifyingglass",
                description: Text("No local songs, playlists, or saved albums matched “\(trimmed)”.")
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            if !offlineLibrarySongs.isEmpty {
                Section("Songs in Library") {
                    ForEach(offlineLibrarySongs.indexed) { entry in
                        let idx = entry.index
                        let song = entry.song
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
                                    Text(songCount(playlist.songs.count))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                Spacer()
                                Image(systemName: "chevron.forward")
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
                                Image(systemName: "chevron.forward")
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
            // A compact row at SongRow scale, not an 84pt glass card: the
            // old card dwarfed every track row beneath it.
            Button {
                Haptics.selection()
                player.play([song])
            } label: {
                HStack(spacing: AppSpacing.sm) {
                    Artwork(url: song.thumbnailUrl)
                        .frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(2)
                        HStack(spacing: 5) {
                            Text("Top result")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textAccent)
                            SubtitleLine(text: song.artist, explicit: song.isExplicit == true, font: .caption)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(AppTheme.textAccent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Top result: \(song.title) by \(song.artist)"))

        case let .track(song):
            SongRow(song: song) {
                player.play([song])
            }

        case let .browse(item):
            Button {
                Haptics.selection()
                // Route through BrowseType.of, like every other browse tap —
                // never the "UC" string-prefix heuristic.
                openRoute?(Route.of(browseId: item.browseId, title: item.title))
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
                    Image(systemName: "chevron.forward")
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Search Execution

    /** Routes a shelf item the way Home does: a browse id opens its page, a song plays. */
    private func openShelfItem(_ item: ShelfItem) {
        if let browseId = item.browseId {
            openRoute?(.of(browseId: browseId, title: item.title))
        } else if let song = item.song {
            player.play([song])
        }
    }

    private static func key(_ query: String, _ scope: SearchScope) -> String {
        scope.rawValue + "\u{1F}" + query.lowercased()
    }

    /** Runs a query handed over by Shortcuts, a widget or an opentune://search?q= link. */
    private func consumePendingQuery() {
        guard let q = PendingSearchQuery.take() else { return }
        query = q
        submit()
    }

    /** Runs the typed query now and remembers it in recent searches. */
    private func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        library.recordSearch(q)
        suggestions = []
        if scope == .inLibrary {
            searched = q
            return
        }
        if resultsKey != Self.key(q, scope) || structuredError != nil {
            performSearch(q)
        }
    }

    private func cancelInFlightSearch() {
        searchTask?.cancel()
        searchTask = nil
        requestToken += 1
        searching = false
    }

    /**
     * Fetches results for [q] in the current scope. Older requests are cancelled and,
     * because each carries a token, a slow older response can never replace newer results.
     */
    private func performSearch(_ q: String) {
        searchTask?.cancel()
        requestToken += 1
        let token = requestToken
        let requestScope = scope
        let key = Self.key(q, requestScope)
        searching = true
        structuredError = nil
        continuation = nil
        loadingMore = false
        loadMoreError = false

        searchTask = Task {
            let online = await NetworkMonitor.shared.isOnline
            guard !Task.isCancelled, token == requestToken else { return }
            isOnline = online
            guard online else {
                searched = q
                structuredError = .offline
                searching = false
                return
            }

            do {
                let fetched = try await Self.fetch(q, scope: requestScope)
                guard !Task.isCancelled, token == requestToken else { return }
                results = fetched.results
                continuation = fetched.continuation
                resultsKey = key
                searched = q
                structuredError = nil
            } catch {
                guard !Task.isCancelled, token == requestToken else { return }
                if (error as? CancellationError) == nil {
                    structuredError = StructuredNetworkError.from(error)
                    searched = q
                }
            }
            if token == requestToken { searching = false }
        }
    }

    /** A filter's full page (with its next-page token) when YouTube Music has one, else the mixed page narrowed by the filter. */
    private static func fetch(_ q: String, scope: SearchScope) async throws -> (results: [SearchResult], continuation: String?) {
        if let params = scope.innertubeParams {
            if let page = try? await MusicCatalogSearch.shared.page(q, params: params) {
                try Task.checkCancellation()
                if !page.results.isEmpty { return page }
            }
            try Task.checkCancellation()
        }
        return (try await MusicCatalogSearch.shared.results(q), nil)
    }

    /** Appends the next page of the visible filtered search, skipping anything already shown. The token is kept until a page succeeds: a failed page surfaces a retry instead of silently ending pagination. */
    private func loadMore() {
        guard let token = continuation, !loadingMore else { return }
        loadingMore = true
        let requestKey = resultsKey
        let requestToken = self.requestToken
        Task {
            defer { if requestToken == self.requestToken { loadingMore = false } }
            do {
                let page = try await MusicCatalogSearch.shared.more(token)
                guard requestToken == self.requestToken, requestKey == resultsKey else { return }
                let known = Set(results.map(\.id))
                results.append(contentsOf: page.results.filter { !known.contains($0.id) })
                continuation = page.results.isEmpty ? nil : page.continuation
                loadMoreError = false
            } catch {
                guard requestToken == self.requestToken, requestKey == resultsKey else { return }
                if error is CancellationError { return }
                loadMoreError = true
            }
        }
    }
}
