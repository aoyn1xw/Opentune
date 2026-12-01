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
    @Environment(\.dismiss) private var dismiss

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
    @State private var requestToken = 0
    @State private var resultsKey = ""
    @State private var continuation: String?
    @State private var loadingMore = false
    @State private var loadMoreError = false
    @State private var didFocusOnce = false
    @State private var browseShelves: [HomeShelf] = []
    @State private var selectedBrowseShelf: HomeShelf?
    @State private var librarySearchMemo = LibrarySearchMemo()

    private final class LibrarySearchMemo {
        var key = ""
        var songs: [Song] = []
        var playlists: [LocalPlaylist] = []
        var saved: [SavedCollection] = []
    }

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

    private var allLibrarySongsDeduplicated: [Song] { library.allLibrarySongs }

    private func resolvedLibraryMatches(for rawQuery: String) -> (songs: [Song], playlists: [LocalPlaylist], saved: [SavedCollection]) {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], [], []) }
        let key = "\(library.revision)|\(q)"
        if librarySearchMemo.key == key {
            return (librarySearchMemo.songs, librarySearchMemo.playlists, librarySearchMemo.saved)
        }
        let rankedSongs = FuzzyMatcher.rank(allLibrarySongsDeduplicated, query: q) { song in
            [song.title, song.artist, song.albumName ?? "", song.genre ?? ""]
        }
        let rankedPlaylists = FuzzyMatcher.rank(library.playlists, query: q) { [$0.name, $0.description ?? ""] }
        let rankedSaved = FuzzyMatcher.rank(library.saved, query: q) { [$0.title, $0.subtitle] }
        librarySearchMemo.key = key
        librarySearchMemo.songs = rankedSongs
        librarySearchMemo.playlists = rankedPlaylists
        librarySearchMemo.saved = rankedSaved
        return (rankedSongs, rankedPlaylists, rankedSaved)
    }

    private var matchingRecentSearches: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return library.searches.filter { $0.localizedCaseInsensitiveContains(q) && $0.caseInsensitiveCompare(q) != .orderedSame }.prefix(3).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            scopeBar

            List {
                suggestionsSection

                if query.isEmpty, searched.isEmpty {
                    recentSearchesSection
                    browseCategoriesSection
                }

                if scope == .inLibrary {
                    librarySearchResultsSection
                } else if !isOnline && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
                                ProgressView("Loading more…")
                            }
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .onAppear { if !loadMoreError { loadMore() } }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .bottomScrollClearance()
        }
        .background(AppTheme.background)
        .sheet(item: $selectedBrowseShelf) { shelf in
            ShelfFullListView(title: shelf.title, items: shelf.items) { item in
                openShelfItem(item)
            }
        }
        .navigationTitle("Search")
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: .openTuneFocusSearch)) { _ in
            DispatchQueue.main.async { consumePendingQuery() }
        }
        .onAppear {
            consumePendingQuery()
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
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard newScope != .inLibrary, !trimmed.isEmpty else {
                cancelInFlightSearch()
                return
            }
            performSearch(trimmed)
        }
        .task(id: query) {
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

    private var searchHeader: some View {
        HStack(spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
                    .accessibilityHidden(true)
                TextField(scope == .inLibrary ? "Search your library" : "Songs, albums, artists", text: $query)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($searchFocused)
                    .onSubmit { submit() }
                    .accessibilityIdentifier("search-field")
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(AppTheme.subtle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, AppSpacing.sm)
            .frame(minHeight: 44)
            .liquidGlass(in: Capsule(), interactive: true)

            if searchFocused {
                Button {
                    searchFocused = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .liquidGlass(in: Circle(), interactive: true)
                .accessibilityLabel("Hide keyboard")
                .accessibilityIdentifier("search-hide-keyboard")
                .transition(.scale.combined(with: .opacity))
            }

            Button {
                searchFocused = false
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Close search")
            .accessibilityIdentifier("search-close")
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.top, AppSpacing.xs)
        .padding(.bottom, AppSpacing.xxs)
        .animation(.snappy(duration: 0.2), value: searchFocused)
    }

    @ViewBuilder
    private var suggestionsSection: some View {
        if searchFocused, scope != .inLibrary, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let recents = matchingRecentSearches
            let remote = Array(suggestions.filter { !recents.contains($0) }.prefix(max(0, 6 - recents.count)))
            if !recents.isEmpty || !remote.isEmpty {
                Section {
                    ForEach(recents, id: \.self) { text in
                        suggestionRow(text, systemImage: "clock.arrow.circlepath")
                    }
                    ForEach(remote, id: \.self) { text in
                        suggestionRow(text, systemImage: "magnifyingglass")
                    }
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    private func suggestionRow(_ text: String, systemImage: String) -> some View {
        Button {
            Haptics.selection()
            query = text
            submit()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: systemImage)
                    .foregroundStyle(AppTheme.subtle)
                    .frame(width: 22)
                Text(text)
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left")
                    .font(.caption)
                    .foregroundStyle(AppTheme.tertiaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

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
            guard browseShelves.isEmpty else { return }
            if let cached = await MusicRepository.cachedHome(allowStale: true) {
                browseShelves = cached.shelves
                if cached.isFresh { return }
            }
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
        let matches = resolvedLibraryMatches(for: trimmed)
        let offlineLibrarySongs = matches.songs
        let offlineLibraryPlaylists = matches.playlists
        let offlineLibrarySaved = matches.saved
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

    private func consumePendingQuery() {
        guard let q = PendingSearchQuery.take() else { return }
        query = q
        submit()
    }

    private func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchFocused = false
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
