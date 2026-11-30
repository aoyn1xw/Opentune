import OpenTuneCore
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/** Unified music library with playlists, folders, smart playlists, local imports, collections, and statistics. */
struct LibraryView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var openShare: OpenShareCenter
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openLibraryDestination) private var openLibraryDestination

    /** The section to open once, for iPad sidebar destinations; nil keeps the persisted tab. */
    var initialSection: Tab? = nil

    @AppStorage("library.tab") private var tabRaw = Tab.playlists.rawValue
    @AppStorage("library.layoutGrid") private var isGrid = false
    @AppStorage("library.sortField") private var sortFieldRaw = SortField.title.rawValue
    @AppStorage("library.sortAscending") private var sortAscending = true

    @State private var searchText = ""
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []
    /** Whether the one-time initial section was applied; coming back from a pushed detail must not re-apply it. */
    @State private var appliedInitialSection = false

    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var editingSmartPlaylist: SmartPlaylist?
    /** The one presented sheet: a single enum-driven router, so two sheets can never race. */
    @State private var activeSheet: LibrarySheet?
    /** Which section the Recents tab shows. */
    @State private var recentsSection: RecentsSection = .added

    @State private var showAudioImporter = false
    @State private var showBackupExporter = false
    @State private var showBackupImporter = false
    @State private var backupDocument = LibraryBackupDocument(data: Data())
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var confirmClearHistory = false
    @State private var renamingFolder: PlaylistFolder?
    @State private var folderName = ""
    /** The persistent download queue, for the Downloads tab's job rows. */
    @State private var downloadJobs: [DownloadJob] = []
    /** The last filtered + sorted song list; see `memoizedSongs`. */
    @State private var songListMemo = SongListMemo()

    /** One remembered song list and the inputs it was built from. A class so storing into it during `body` is not a state change. */
    private final class SongListMemo {
        var key = ""
        var songs: [Song] = []
    }

    /**
     * A filtered / sorted song list, rebuilt only when what it depends on
     * changes: the library, the sort, or the search text. Sorting a few
     * thousand songs with a localized comparison takes long enough to drop
     * frames, and `body` runs for every selection tap and every download
     * progress tick — it must not re-sort each time.
     */
    private func memoizedSongs(_ kind: String, _ build: () -> [Song]) -> [Song] {
        let key = "\(kind)|\(library.revision)|\(sortFieldRaw)|\(sortAscending)|\(searchText)"
        if songListMemo.key == key { return songListMemo.songs }
        let songs = build()
        songListMemo.key = key
        songListMemo.songs = songs
        return songs
    }

    private struct ExportingPlaylist: Identifiable {
        let id: String
    }

    private struct EditingTrack: Identifiable {
        let id: String
    }

    enum Tab: String, CaseIterable, Identifiable {
        case playlists = "Playlists"
        case songs = "Songs"
        case albums = "Albums"
        case artists = "Artists"
        case favorites = "Favorites"
        case downloads = "Downloads"
        /** Recently Added + Recently Played + Most Played + History, one tab with an internal picker. */
        case recents = "Recents"
        case statistics = "Statistics"
        /**
         * Kept only because the iPad sidebar maps its Recently Played
         * destination to it (`AppTab.librarySection`); on appear it is
         * translated to `.recents` with the Played section selected, and it
         * never appears in the chip strip.
         */
        case recentlyPlayed = "Recently Played"

        var id: String { rawValue }

        /** The tabs the chip strip shows; the rest live under Playlists or Recents. */
        static var displayedTabs: [Tab] {
            [.playlists, .songs, .albums, .artists, .favorites, .downloads, .recents, .statistics]
        }

        var supportsSongSelection: Bool {
            switch self {
            case .songs, .favorites, .downloads, .recents, .recentlyPlayed:
                return true
            default:
                return false
            }
        }
    }

    /** The internal sections of the Recents tab. */
    enum RecentsSection: String, CaseIterable, Identifiable {
        case added = "Added"
        case played = "Played"
        case mostPlayed = "Most Played"
        case history = "History"
        var id: String { rawValue }
    }

    /** Every sheet LibraryView presents, through one router. */
    private enum LibrarySheet: Identifiable {
        case createPlaylist
        case smartPlaylistEditor
        case bulkPlaylistPicker
        case duplicates
        case storage
        case editingTrack(EditingTrack)
        case exportingPlaylist(ExportingPlaylist)
        case recentCollection(RecentAlbumCollection)

        var id: String {
            switch self {
            case .createPlaylist: return "createPlaylist"
            case .smartPlaylistEditor: return "smartPlaylistEditor"
            case .bulkPlaylistPicker: return "bulkPlaylistPicker"
            case .duplicates: return "duplicates"
            case .storage: return "storage"
            case .editingTrack(let track): return "editingTrack-\(track.id)"
            case .exportingPlaylist(let item): return "exportingPlaylist-\(item.id)"
            case .recentCollection(let collection): return "recentCollection-\(collection.id)"
            }
        }
    }

    enum SortField: String, CaseIterable, Identifiable {
        case title = "Title"
        case artist = "Artist"
        case album = "Album"
        case dateAdded = "Date Added"
        case playCount = "Play Count"
        var id: String { rawValue }
    }

    private var currentTab: Tab { Tab(rawValue: tabRaw) ?? .playlists }
    private var sortField: SortField { SortField(rawValue: sortFieldRaw) ?? .title }

    /** Sorting only applies on the tabs that sort by the chosen field. */
    private var sortAppliesToCurrentTab: Bool {
        switch currentTab {
        case .songs, .favorites, .downloads: return true
        default: return false
        }
    }

    private var supportedAudioTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        if let flac = UTType(filenameExtension: "flac") { types.append(flac) }
        if let aac = UTType(filenameExtension: "aac") { types.append(aac) }
        return types
    }

    var body: some View {
        VStack(spacing: 0) {
            tabChips

            contentArea
        }
        .background(AppTheme.background)
        .navigationTitle("Library")
        // The search field is per-tab: Statistics never reads it, so it stays
        // off there instead of filtering nothing with no feedback.
        .modifier(LibrarySearchModifier(text: $searchText, enabled: currentTab != .statistics))
        .toolbar { toolbarContent }
        .onChange(of: tabRaw) {
            isSelecting = false
            selectedIds.removeAll()
        }
        .onAppear {
            if !appliedInitialSection, let initialSection {
                appliedInitialSection = true
                // The sidebar's Recently Played destination is the Recents
                // tab with the Played section selected.
                if initialSection == .recentlyPlayed {
                    recentsSection = .played
                    tabRaw = Tab.recents.rawValue
                } else {
                    tabRaw = initialSection.rawValue
                }
            }
        }
        .confirmationDialog("Clear listening history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { library.clearHistory() }
        }
        .alert("New Folder", isPresented: $showNewFolderAlert) {
            TextField("Folder Name", text: $newFolderName)
            Button("Create") {
                library.createFolder(newFolderName)
                newFolderName = ""
            }
            Button("Cancel", role: .cancel) { newFolderName = "" }
        }
        .alert("Couldn't Complete That", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        // Download failures surface in the Downloads tab's failed list, not
        // as a single overwritten alert string (see downloadsView).
        // One enum-driven sheet router: the old eight `.sheet` modifiers
        // could silently drop a second sheet presented while one was up.
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createPlaylist:
                CreatePlaylistView()
            case .smartPlaylistEditor:
                SmartPlaylistEditorSheet(existing: editingSmartPlaylist) { name, rules, matchAll in
                    if var existing = editingSmartPlaylist {
                        existing.name = name
                        existing.rules = rules
                        existing.matchAll = matchAll
                        library.updateSmartPlaylist(existing)
                    } else {
                        library.createSmartPlaylist(name: name, rules: rules, matchAll: matchAll)
                    }
                    editingSmartPlaylist = nil
                }
            case .bulkPlaylistPicker:
                BulkPlaylistPicker(songs: selectedSongsForCurrentTab) {
                    isSelecting = false
                    selectedIds.removeAll()
                }
            case .duplicates:
                LibraryDuplicatesSheet()
            case .storage:
                LibraryStorageSheet()
            case .editingTrack(let track):
                TrackMetadataEditor(videoId: track.id)
            case .exportingPlaylist(let item):
                NavigationStack {
                    TransferExportView(preselected: [item.id], showsDoneButton: true)
                }
            case .recentCollection(let collection):
                RecentCollectionSheet(collection: collection)
            }
        }
        .fileImporter(
            isPresented: $showAudioImporter,
            allowedContentTypes: supportedAudioTypes,
            allowsMultipleSelection: true
        ) { result in
            handleAudioImport(result)
        }
        .fileExporter(
            isPresented: $showBackupExporter,
            document: backupDocument,
            contentType: .json,
            defaultFilename: "OpenTune-Library-Backup"
        ) { result in
            if case .success = result {
                Haptics.notification(.success)
                statusBanner = "Library backup exported."
            }
        }
        // The multi-select bar floats over content instead of pushing it.
        .safeAreaInset(edge: .bottom) {
            if isSelecting, currentTab.supportsSongSelection {
                bulkActionBar
            }
        }
        // Confirmation feedback is a transient toast over the content, not a
        // banner pinned under the chips that occupies permanent chrome.
        .transientToast(message: $statusBanner)
        .alert("Rename Folder", isPresented: Binding(
            get: { renamingFolder != nil },
            set: { if !$0 { renamingFolder = nil } }
        )) {
            TextField("Folder Name", text: $folderName)
            Button("Save") {
                if let folder = renamingFolder { library.renameFolder(folder.id, to: folderName) }
                renamingFolder = nil
            }
            Button("Cancel", role: .cancel) { renamingFolder = nil }
        }
        .fileImporter(
            isPresented: $showBackupImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleBackupImport(result)
        }
    }

    // MARK: - Toolbar & Chips

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if currentTab.supportsSongSelection {
                Button {
                    Haptics.selection()
                    isSelecting.toggle()
                    if !isSelecting { selectedIds.removeAll() }
                } label: {
                    Text(isSelecting ? "Done" : "Select")
                        .font(.subheadline.weight(.medium))
                }
            }

            // The sort menu only exists on tabs where sorting applies; on
            // Playlists, Albums, Artists and the rest it silently did nothing.
            if sortAppliesToCurrentTab {
            Menu {
                SortBySection(sortFieldRaw: $sortFieldRaw, sortAscending: $sortAscending)

                Section("Layout") {
                    Button {
                        Haptics.selection()
                        isGrid.toggle()
                    } label: {
                        Label(isGrid ? "List View" : "Grid View", systemImage: isGrid ? "list.bullet" : "square.grid.2x2")
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .accessibilityLabel("Sort and layout")
            }
            }

            Menu {
                Button {
                    activeSheet = .createPlaylist
                } label: {
                    Label("New Playlist", systemImage: "music.note.list")
                }
                Button {
                    openShare.present()
                } label: {
                    Label(OpenShareEntry.title, systemImage: OpenShareEntry.symbol)
                }
                Button {
                    editingSmartPlaylist = nil
                    activeSheet = .smartPlaylistEditor
                } label: {
                    Label("New Smart Playlist", systemImage: "wand.and.stars")
                }
                Button {
                    showNewFolderAlert = true
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }

                Divider()

                Button {
                    showAudioImporter = true
                } label: {
                    Label("Import Audio Files", systemImage: "square.and.arrow.down")
                }

                Divider()

                Button {
                    backupDocument = LibraryBackupDocument(data: library.exportBackup())
                    showBackupExporter = true
                } label: {
                    Label("Export Backup", systemImage: "square.and.arrow.up")
                }
                Button {
                    showBackupImporter = true
                } label: {
                    Label("Import Backup", systemImage: "arrow.down.doc")
                }
                Button {
                    activeSheet = .duplicates
                } label: {
                    Label("Find Duplicates", systemImage: "square.on.square")
                }
                Button {
                    activeSheet = .storage
                } label: {
                    Label("Storage Usage", systemImage: "internaldrive")
                }
                // Clean Up used to live here too, deleting immediately with
                // only a toast afterwards. It now lives in the Storage sheet
                // alone, behind a confirmation, so the menu stays a set of
                // non-destructive destinations.

                Divider()

                // A button, not a NavigationLink: links inside a Menu never
                // fired, which is why Settings could not be opened from here.
                Button {
                    openSettings?()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel("Library options")
            }
        }
    }

    /** The category chips: only the 8 primary tabs — Recents and the
     Playlists browse rows absorb the other six categories, so the strip
     fits a 320pt screen without clipping. */
    private var tabChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppSpacing.xs) {
                    ForEach(Tab.displayedTabs) { tab in
                        FilterChip(title: tab.rawValue, isSelected: currentTab == tab || (tab == .recents && currentTab == .recentlyPlayed)) {
                            tabRaw = tab.rawValue
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(tab.id, anchor: .center)
                            }
                        }
                        .id(tab.id)
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.xs)
            }
        }
    }

    // MARK: - Content Router

    @ViewBuilder
    private var contentArea: some View {
        switch currentTab {
        case .statistics:
            StatisticsView()
        case .playlists:
            playlistsView
        case .songs:
            songSectionView(
                songs: memoizedSongs("songs") { filteredAndSorted(library.allLibrarySongs) },
                emptyTitle: "No songs in library",
                emptyMessage: "Like songs, save playlists, download tracks, or import local audio to build your library."
            )
        case .albums:
            albumsView
        case .artists:
            artistsView
        case .favorites:
            songSectionView(
                songs: memoizedSongs("favorites") { filteredAndSorted(library.liked) },
                emptyTitle: "No liked songs yet",
                emptyMessage: "Tap the heart in the player to keep a song here."
            )
        case .downloads:
            downloadsView
        case .recents:
            recentsView
        case .recentlyPlayed:
            // Unreachable through the chip strip (the sidebar translates it
            // to `.recents` on appear); kept so the switch stays exhaustive.
            recentsView
        }
    }

    /** Recently Added + Recently Played + Most Played + History, one tab. */
    private var recentsView: some View {
        VStack(spacing: 0) {
            Picker("Recents", selection: $recentsSection) {
                ForEach(RecentsSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.xs)

            switch recentsSection {
            case .added:
                let recentlyAdded = memoizedSongs("added") {
                    filteredSongs(library.allLibrarySongs.sorted {
                        (library.dateAdded(for: $0.videoId) ?? .distantPast) > (library.dateAdded(for: $1.videoId) ?? .distantPast)
                    })
                }
                songSectionView(
                    songs: recentlyAdded,
                    emptyTitle: "No recently added songs",
                    emptyMessage: "Songs you add or download will appear here."
                )
            case .played:
                // The grouped album view stays put in select mode too —
                // selection happens on its entries; it never flattens into
                // a different list just because selection is on.
                recentlyPlayedView
            case .mostPlayed:
                let mostPlayed = memoizedSongs("mostPlayed") {
                    filteredSongs(
                        library.allLibrarySongs
                            .filter { library.playCount(for: $0.videoId) > 0 }
                            .sorted { library.playCount(for: $0.videoId) > library.playCount(for: $1.videoId) }
                    )
                }
                songSectionView(
                    songs: mostPlayed,
                    emptyTitle: "No play counts yet",
                    emptyMessage: "Play tracks to see your most played songs ranked here."
                )
            case .history:
                historyView
            }
        }
    }

    // MARK: - Playlists & Folders

    private var playlistsView: some View {
        let filteredPlaylists = self.filteredPlaylists
        return List {
            // Shortcuts to the collections that are not chips above. Hidden
            // while searching, so results start at the top.
            if searchText.isEmpty {
                shortcutGrid
                    .listRowInsets(EdgeInsets(top: AppSpacing.xs, leading: AppSpacing.md, bottom: AppSpacing.sm, trailing: AppSpacing.md))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if !library.folders.isEmpty {
                Section {
                    ForEach(library.folders) { folder in
                        let folderPlaylists = filteredPlaylists.filter { $0.folderId == folder.id }
                        DisclosureGroup {
                            if folderPlaylists.isEmpty {
                                Text("No playlists in this folder")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            } else {
                                ForEach(folderPlaylists) { playlist in
                                    playlistRow(playlist)
                                }
                            }
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                Image(systemName: "folder.fill")
                                    .font(.title3)
                                    .foregroundStyle(AppTheme.textAccent)
                                    .frame(width: 56, height: 56)
                                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(1)
                                    Text("\(folderPlaylists.count) playlists")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            Button(role: .destructive) {
                                library.deleteFolder(folder.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                folderName = folder.name
                                renamingFolder = folder
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                        .contextMenu {
                            Button {
                                folderName = folder.name
                                renamingFolder = folder
                            } label: {
                                Label("Rename Folder", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                library.deleteFolder(folder.id)
                            } label: {
                                Label("Delete Folder", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    librarySectionHeader("Folders", count: library.folders.count)
                }
            }

            let rootPlaylists = filteredPlaylists.filter { playlist in playlist.folderId == nil || !library.folders.contains(where: { f in f.id == playlist.folderId }) }
            if !rootPlaylists.isEmpty {
                Section {
                    ForEach(rootPlaylists) { playlist in
                        playlistRow(playlist)
                    }
                } header: {
                    librarySectionHeader("Playlists", count: rootPlaylists.count)
                }
            }

            if library.playlists.isEmpty && library.folders.isEmpty {
                EmptyState(
                    systemImage: "music.note.list",
                    title: "No playlists yet",
                    message: "Create a playlist here or add songs from any track's menu.",
                    actionTitle: "New Playlist"
                ) {
                    activeSheet = .createPlaylist
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                // The empty library's one transfer entry point, via the
                // creation menu's destination — not a second full-width button.
                TransferOnboardingCard()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
    }

    /** A plain section header with the section's item count on the trailing edge. */
    private func librarySectionHeader(_ title: LocalizedStringKey, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
            Spacer()
            Text("\(count)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(AppTheme.subtle)
        }
        .textCase(nil)
        .padding(.vertical, AppSpacing.xxs)
    }

    /** Two columns of shortcut tiles above the playlists: one tap to the collections that have no chip. */
    private var shortcutGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: AppSpacing.sm), GridItem(.flexible())], spacing: AppSpacing.sm) {
            Button {
                Haptics.selection()
                tabRaw = Tab.favorites.rawValue
            } label: {
                LibraryShortcutTile(title: "Favorites", systemImage: "heart.fill", count: library.liked.count)
            }
            .buttonStyle(.plain)

            // Buttons that push by value, not NavigationLinks: several links
            // sharing one List row each grow a disclosure chevron.
            Button {
                Haptics.selection()
                openLibraryDestination?(.collections)
            } label: {
                LibraryShortcutTile(title: "Collections", systemImage: "square.stack.3d.up.fill", count: library.automaticCollections.count)
            }
            .buttonStyle(.plain)

            Button {
                Haptics.selection()
                openLibraryDestination?(.smartPlaylists)
            } label: {
                LibraryShortcutTile(title: "Smart Playlists", systemImage: "wand.and.stars", count: library.smartPlaylists.count)
            }
            .buttonStyle(.plain)

            Button {
                Haptics.selection()
                openLibraryDestination?(.imported)
            } label: {
                LibraryShortcutTile(title: "Imported", systemImage: "square.and.arrow.down.fill", count: library.importedTracks.count)
            }
            .buttonStyle(.plain)
        }
    }

    private func playlistRow(_ playlist: LocalPlaylist) -> some View {
        Button {
            openRoute?(.playlist(id: playlist.id))
        } label: {
            HStack(spacing: AppSpacing.sm) {
                PlaylistCover(playlist: playlist)
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    Text(songCount(playlist.songs.count))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .contextMenu {
            Button {
                library.duplicatePlaylist(playlist.id)
            } label: {
                Label("Duplicate", systemImage: "doc.on.doc")
            }
            Button {
                activeSheet = .exportingPlaylist(ExportingPlaylist(id: playlist.id))
            } label: {
                Label("Export…", systemImage: "square.and.arrow.up")
            }
            if !library.folders.isEmpty {
                Menu("Move to Folder") {
                    if playlist.folderId != nil {
                        Button("Remove from Folder") {
                            library.movePlaylist(playlist.id, toFolder: nil)
                        }
                    }
                    ForEach(library.folders) { folder in
                        Button(folder.name) {
                            library.movePlaylist(playlist.id, toFolder: folder.id)
                        }
                    }
                }
            }
            Button(role: .destructive) {
                library.deletePlaylist(playlist.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                library.deletePlaylist(playlist.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    // MARK: - Songs / Grid & List

    @ViewBuilder
    private var recentlyPlayedView: some View {
        let songs = filteredSongs(library.recent)
        let entries = RecentlyPlayedEntry.group(songs)

        Group {
            if entries.isEmpty {
                ScrollView {
                    EmptyState(
                        systemImage: "music.note",
                        title: "Nothing played recently",
                        message: "Your recent listening activity appears here."
                    )
                    .padding(.top, AppSpacing.xl)
                }
            } else if isGrid {
                ScrollView {
                    VStack(spacing: AppSpacing.md) {
                        playShuffleHeader(songs)
                            .padding(.horizontal, AppSpacing.md)

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150), spacing: AppSpacing.md)],
                            spacing: AppSpacing.md
                        ) {
                            ForEach(entries) { entry in
                                switch entry {
                                case .song(let song):
                                    Button {
                                        if isSelecting {
                                            toggleSelection(song.videoId)
                                        } else {
                                            Haptics.selection()
                                            if let index = songs.firstIndex(where: { $0.videoId == song.videoId }) {
                                                player.play(songs, from: index)
                                            } else {
                                                player.play([song])
                                            }
                                        }
                                    } label: {
                                        ZStack(alignment: .topTrailing) {
                                            MediaCard(
                                                title: song.title,
                                                subtitle: song.artist,
                                                thumbnailUrl: song.thumbnailUrl,
                                                explicit: song.isExplicit == true,
                                                width: nil
                                            )
                                            .padding(.top, 6)
                                            if isSelecting {
                                                SelectionCheckmark(isSelected: selectedIds.contains(song.videoId))
                                            }
                                        }
                                    }
                                    .modifier(SelectedAccessibility(selected: isSelecting && selectedIds.contains(song.videoId), title: song.title))
                                    .buttonStyle(.plain)

                                case .album(let collection):
                                    Button {
                                        if isSelecting {
                                            toggleAlbumSelection(collection)
                                        } else {
                                            Haptics.selection()
                                            if let albumId = collection.albumId {
                                                openRoute?(.collection(browseId: albumId, title: collection.title))
                                            } else {
                                                activeSheet = .recentCollection(collection)
                                            }
                                        }
                                    } label: {
                                        ZStack(alignment: .topTrailing) {
                                            RecentCollectionCard(collection: collection, width: nil)
                                            if isSelecting {
                                                SelectionCheckmark(isSelected: albumSongsSelected(collection))
                                            }
                                        }
                                    }
                                    .modifier(SelectedAccessibility(selected: isSelecting && albumSongsSelected(collection), title: collection.title))
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        if let albumId = collection.albumId {
                                            Button {
                                                openRoute?(.collection(browseId: albumId, title: collection.title))
                                            } label: {
                                                Label("Open Album", systemImage: "rectangle.stack")
                                            }
                                        }
                                        Button {
                                            activeSheet = .recentCollection(collection)
                                        } label: {
                                            Label("View Played Tracks", systemImage: "list.bullet")
                                        }
                                        Button {
                                            player.play(collection.songs, from: 0)
                                        } label: {
                                            Label("Play Recent Tracks", systemImage: "play.fill")
                                        }
                                        Button {
                                            player.play(collection.songs.shuffled(), from: 0)
                                        } label: {
                                            Label("Shuffle Recent Tracks", systemImage: "shuffle")
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, AppSpacing.md)
                    }
                    .padding(.vertical, AppSpacing.sm)
                }
                .bottomScrollClearance()
            } else {
                List {
                    playShuffleHeader(songs)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(entries) { entry in
                        switch entry {
                        case .song(let song):
                            SongRow(song: song, isSelected: isSelecting ? selectedIds.contains(song.videoId) : nil) {
                                if isSelecting {
                                    toggleSelection(song.videoId)
                                } else if let index = songs.firstIndex(where: { $0.videoId == song.videoId }) {
                                    player.play(songs, from: index)
                                } else {
                                    player.play([song])
                                }
                            }
                            .listRowBackground(Color.clear)

                        case .album(let collection):
                            DisclosureGroup {
                                ForEach(collection.songs.indexed) { entry in
                                    let index = entry.index
                                    let song = entry.song
                                    SongRow(song: song, isSelected: isSelecting ? selectedIds.contains(song.videoId) : nil) {
                                        if isSelecting {
                                            toggleSelection(song.videoId)
                                        } else {
                                            player.play(collection.songs, from: index)
                                        }
                                    }
                                    .listRowBackground(Color.clear)
                                }
                            } label: {
                                HStack(spacing: AppSpacing.sm) {
                                    ZStack(alignment: .bottomTrailing) {
                                        Artwork(url: collection.thumbnailUrl)
                                            .frame(width: 56, height: 56)

                                        Text("\(collection.songs.count)")
                                            .font(.caption2.weight(.bold).monospacedDigit())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            // Same black scrim as the grid
                                            // checkmark: white-on-material
                                            // washes out over bright art in
                                            // light mode.
                                            .background(.black.opacity(0.45), in: Capsule())
                                            .padding(3)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(collection.title)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(AppTheme.primaryText)
                                            .lineLimit(1)
                                        Text("\(collection.artist) · \(collection.songs.count) tracks")
                                            .font(.subheadline)
                                            .foregroundStyle(AppTheme.subtle)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if let albumId = collection.albumId {
                                        Button {
                                            Haptics.selection()
                                            openRoute?(.collection(browseId: albumId, title: collection.title))
                                        } label: {
                                            Image(systemName: "arrow.up.forward.square")
                                                .font(.body)
                                                .foregroundStyle(AppTheme.textAccent)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Open \(collection.title)")
                                    }
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .bottomScrollClearance()
            }
        }
    }

    @ViewBuilder
    private func songSectionView(songs: [Song], emptyTitle: String, emptyMessage: String) -> some View {
        if songs.isEmpty {
            ScrollView {
                EmptyState(systemImage: "music.note", title: emptyTitle, message: emptyMessage)
                    .padding(.top, AppSpacing.xl)
            }
        } else if isGrid {
            ScrollView {
                VStack(spacing: AppSpacing.md) {
                    playShuffleHeader(songs)
                        .padding(.horizontal, AppSpacing.md)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: AppSpacing.md)],
                        spacing: AppSpacing.md
                    ) {
                        ForEach(songs.indexed) { entry in
                            let index = entry.index
                            let song = entry.song
                            Button {
                                if isSelecting {
                                    toggleSelection(song.videoId)
                                } else {
                                    Haptics.selection()
                                    player.play(songs, from: index)
                                }
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    MediaCard(
                                        title: song.title,
                                        subtitle: song.artist,
                                        thumbnailUrl: song.thumbnailUrl,
                                        explicit: song.isExplicit == true,
                                        width: nil
                                    )
                                    if isSelecting {
                                        SelectionCheckmark(isSelected: selectedIds.contains(song.videoId))
                                    }
                                }
                            }
                            // Grid mode exposes selection state to VoiceOver
                            // (list mode already does, via SongRow); only
                            // when selected, so the card keeps its own label
                            // otherwise.
                            .modifier(SelectedAccessibility(selected: isSelecting && selectedIds.contains(song.videoId), title: song.title))
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, AppSpacing.md)
                }
                .padding(.vertical, AppSpacing.sm)
            }
            .bottomScrollClearance()
        } else {
            List {
                playShuffleHeader(songs)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                ForEach(songs.indexed) { entry in
                    let index = entry.index
                    let song = entry.song
                    SongRow(
                        song: song,
                        isSelected: isSelecting ? selectedIds.contains(song.videoId) : nil
                    ) {
                        if isSelecting {
                            toggleSelection(song.videoId)
                        } else {
                            player.play(songs, from: index)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .bottomScrollClearance()
        }
    }

    // MARK: - Albums & Artists

    private var albumsView: some View {
        // Grouped by albumId so two albums sharing a display name stay
        // separate; ID-less tracks fall back to a name key.
        let grouped = Dictionary(grouping: library.allLibrarySongs.filter { ($0.albumName ?? "").isEmpty == false }) {
            $0.albumId ?? "name:\($0.albumName ?? "")"
        }
        let albumKeys = grouped.keys.sorted {
            (grouped[$0]?.first?.albumName ?? "") < (grouped[$1]?.first?.albumName ?? "")
        }.filter {
            let name = grouped[$0]?.first?.albumName ?? ""
            return searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [name])
        }
        let savedFiltered = library.saved.filter {
            searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [$0.title, $0.subtitle])
        }

        return List {
            if !savedFiltered.isEmpty {
                Section("Saved Albums & Collections") {
                    ForEach(savedFiltered) { item in
                        Button {
                            openRoute?(.collection(browseId: item.browseId, title: item.title))
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                Artwork(url: item.thumbnailUrl)
                                    .frame(width: 56, height: 56)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.body.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                                    Text(item.subtitle).font(.subheadline).foregroundStyle(AppTheme.subtle).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .swipeActions {
                            Button(role: .destructive) { library.toggleSaved(item) } label: {
                                Label("Remove", systemImage: "heart.slash")
                            }
                        }
                    }
                }
            }

            if !albumKeys.isEmpty {
                Section("Library Albums") {
                    ForEach(albumKeys, id: \.self) { key in
                        let tracks = grouped[key] ?? []
                        let album = tracks.first?.albumName ?? ""
                        // A row always navigates: to the browse page when the
                        // album has an ID, to a local detail page otherwise —
                        // it never plays from the row.
                        Group {
                            if let albumId = tracks.first?.albumId {
                                NavigationLink(value: Route.collection(browseId: albumId, title: album)) {
                                    albumRow(tracks: tracks, title: album)
                                }
                            } else {
                                NavigationLink(value: LibraryDestination.localCollection(title: album, subtitle: tracks.first?.artist ?? "Various Artists", songs: tracks)) {
                                    albumRow(tracks: tracks, title: album)
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }

            if savedFiltered.isEmpty && albumKeys.isEmpty {
                EmptyState(
                    systemImage: "square.stack",
                    title: "No albums yet",
                    message: "Save albums or add tracks to your library to see them grouped here."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
    }

    private func albumRow(tracks: [Song], title: String) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: tracks.first?.thumbnailUrl)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                Text("\(tracks.first?.artist ?? "Various Artists") • \(songCount(tracks.count))")
                    .font(.subheadline).foregroundStyle(AppTheme.subtle).lineLimit(1)
            }
        }
    }

    private var artistsView: some View {
        // Grouped by artistId (name fallback for ID-less tracks) so same-name
        // artists stay separate and spelling variants split honestly.
        let grouped = Dictionary(grouping: library.allLibrarySongs.filter { !$0.artist.isEmpty }) {
            $0.artistId ?? "name:\($0.artist)"
        }
        let artistKeys = grouped.keys.sorted {
            (grouped[$0]?.first?.artist ?? "") < (grouped[$1]?.first?.artist ?? "")
        }.filter {
            let name = grouped[$0]?.first?.artist ?? ""
            return searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [name])
        }

        return List {
            if !library.savedArtists.isEmpty {
                Section("Followed Artists") {
                    ForEach(library.savedArtists) { artist in
                        NavigationLink(value: Route.artist(browseId: artist.browseId)) {
                            HStack(spacing: AppSpacing.sm) {
                                Artwork(url: artist.thumbnailUrl, circle: true)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(artist.name).font(.body.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                                    // SavedArtist carries no count; count the
                                    // library's tracks by this artist, and
                                    // drop the subtitle when there are none
                                    // rather than printing the literal word
                                    // "Artist" under every name.
                                    let trackCount = grouped[artist.browseId]?.count ?? 0
                                    if trackCount > 0 {
                                        Text(songCount(trackCount)).font(.subheadline).foregroundStyle(AppTheme.subtle)
                                    }
                                }
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }

            if artistKeys.isEmpty && library.savedArtists.isEmpty {
                EmptyState(
                    systemImage: "person.2",
                    title: "No artists yet",
                    message: "Songs in your library will be grouped by artist here."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(artistKeys, id: \.self) { key in
                    let tracks = grouped[key] ?? []
                    let artist = tracks.first?.artist ?? ""
                    // A row always navigates: to the artist page when there
                    // is an ID, to a local detail page otherwise.
                    Group {
                        if let artistId = tracks.first?.artistId {
                            NavigationLink(value: Route.artist(browseId: artistId)) {
                                artistRow(tracks: tracks, name: artist)
                            }
                        } else {
                            NavigationLink(value: LibraryDestination.localCollection(title: artist, subtitle: songCount(tracks.count), songs: tracks)) {
                                artistRow(tracks: tracks, name: artist)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
    }

    private func artistRow(tracks: [Song], name: String) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: tracks.first?.thumbnailUrl, circle: true)
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                Text(songCount(tracks.count)).font(.subheadline).foregroundStyle(AppTheme.subtle)
            }
        }
    }

    // MARK: - Downloads, History, Collections, Smart Playlists, Imported

    private var downloadsView: some View {
        let songs = memoizedSongs("downloads") { filteredAndSorted(library.downloads.map(\.song)) }
        let activeJobs = downloadJobs.filter { [.queued, .resolving, .downloading, .paused, .verifying].contains($0.state) }
        let failedJobs = downloadJobs.filter { $0.state == .failed }
        return List {
            if songs.isEmpty && activeJobs.isEmpty && failedJobs.isEmpty {
                EmptyState(
                    systemImage: "arrow.down.circle",
                    title: "Nothing downloaded",
                    message: "Choose Download in a song's menu to listen offline."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                if !activeJobs.isEmpty {
                    Section("Downloading") {
                        ForEach(activeJobs) { job in
                            downloadJobRow(job)
                        }
                        Button(role: .destructive) {
                            library.cancelAllDownloads()
                        } label: {
                            Label("Cancel All", systemImage: "xmark.circle")
                        }
                    }
                }

                if !failedJobs.isEmpty {
                    Section("Failed") {
                        ForEach(failedJobs) { job in
                            downloadJobRow(job)
                        }
                        Button {
                            library.retryFailedDownloads()
                        } label: {
                            Label("Retry All Failed", systemImage: "arrow.clockwise")
                        }
                    }
                }

                if !songs.isEmpty {
                    // The "N songs • X on device" line is metadata about the
                    // list, not a row in it — it lives in the section footer.
                    Section {
                        playShuffleHeader(songs)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)

                        ForEach(songs.indexed) { entry in
                            let index = entry.index
                            let song = entry.song
                            SongRow(
                                song: song,
                                isSelected: isSelecting ? selectedIds.contains(song.videoId) : nil
                            ) {
                                if isSelecting {
                                    toggleSelection(song.videoId)
                                } else {
                                    player.play(songs, from: index)
                                }
                            }
                            .listRowBackground(Color.clear)
                            .swipeActions {
                                Button(role: .destructive) {
                                    library.removeDownload(song.videoId)
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                    } footer: {
                        Text("\(songCount(songs.count)) • \(ByteCountFormatter.string(fromByteCount: library.downloadedBytes, countStyle: .file)) on device")
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .task {
            await refreshDownloadJobs()
        }
        .onChange(of: library.downloading) {
            Task { await refreshDownloadJobs() }
        }
        .onChange(of: library.downloads) {
            Task { await refreshDownloadJobs() }
        }
    }

    private func refreshDownloadJobs() async {
        downloadJobs = await library.downloadJobs()
    }

    /** One in-flight or failed download: progress, state, attempts, error, and its own retry/cancel. */
    private func downloadJobRow(_ job: DownloadJob) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: job.song.thumbnailUrl)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.song.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Text(downloadJobSubtitle(job))
                    .font(.caption)
                    .foregroundStyle(job.state == .failed ? AppTheme.destructive : AppTheme.subtle)
                    .lineLimit(2)
                if job.state == .downloading {
                    ProgressView(value: job.progress)
                        .tint(AppTheme.accent)
                        .accessibilityLabel("Download progress \(Int(job.progress * 100)) percent")
                }
            }
            Spacer(minLength: 0)
            // One treatment for the row's actions: Retry, Resume and Cancel
            // are all small bordered buttons (Cancel used to be a lone icon).
            if job.state == .failed {
                Button("Retry") {
                    // A failed job re-enqueues as a fresh attempt.
                    library.download(job.song)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if job.state == .paused, job.pausedByUser {
                Button("Resume") {
                    library.download(job.song)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("Cancel") {
                    library.cancelDownload(job.videoId)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Cancel download of \(job.song.title)")
            }
        }
        .listRowBackground(Color.clear)
    }

    private func downloadJobSubtitle(_ job: DownloadJob) -> String {
        let state: String = switch job.state {
        case .queued: "Queued"
        case .resolving: "Finding stream…"
        case .downloading: job.expectedBytes != nil ? "Downloading — \(Int(job.progress * 100))%" : "Downloading…"
        case .paused: job.pausedByUser ? "Paused" : "Waiting for a connection…"
        case .verifying: "Verifying…"
        case .failed: job.lastError ?? "Download failed"
        case .completed: "Downloaded"
        case .cancelled: "Cancelled"
        }
        if job.attempts > 1, job.state != .completed {
            return "\(state) • attempt \(job.attempts)"
        }
        return state
    }

    private var historyView: some View {
        let records = library.history.filter {
            searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [$0.song.title, $0.song.artist, $0.song.albumName ?? ""])
        }

        return List {
            if records.isEmpty {
                EmptyState(
                    systemImage: "clock.arrow.circlepath",
                    title: "Nothing played yet",
                    message: "Songs you listen to show up here and stay on your device."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                    SongRow(song: record.song, isSelected: isSelecting ? selectedIds.contains(record.song.videoId) : nil) {
                        if isSelecting {
                            toggleSelection(record.song.videoId)
                        } else {
                            player.play([record.song])
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    Button("Clear History", role: .destructive) {
                        confirmClearHistory = true
                    }
                } footer: {
                    Text("History is stored only on this device.")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
    }

/** Collections, reached from the Playlists tab's Browse section. */
struct CollectionsListView: View {
    @EnvironmentObject private var library: Library

    @State private var searchText = ""

    var body: some View {
        let collections = library.automaticCollections.filter {
            searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [$0.title, $0.subtitle])
        }

        List {
            if collections.isEmpty {
                EmptyState(
                    systemImage: "sparkles.rectangle.stack",
                    title: "No automatic collections yet",
                    message: "Listen to and like songs to generate Top Tracks, Forgotten Favorites, and more."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(collections) { collection in
                    NavigationLink(value: LibraryDestination.automaticCollection(collection)) {
                        HStack(spacing: AppSpacing.sm) {
                            Artwork(url: collection.songs.first?.thumbnailUrl)
                                .frame(width: 56, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(collection.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text("\(collection.subtitle) • \(songCount(collection.songs.count))")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .navigationTitle("Collections")
        .searchable(text: $searchText, prompt: "Search collections")
    }
}

/** Smart playlists, reached from the Playlists tab's Browse section. */
struct SmartPlaylistsListView: View {
    @EnvironmentObject private var library: Library

    @State private var searchText = ""
    @State private var editingSmartPlaylist: SmartPlaylist?
    @State private var showEditor = false

    var body: some View {
        let filtered = library.smartPlaylists.filter {
            searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [$0.name])
        }

        List {
            if filtered.isEmpty {
                EmptyState(
                    systemImage: "wand.and.stars",
                    title: "No smart playlists",
                    message: "Build rule-based playlists that update automatically as your library grows.",
                    actionTitle: "Create Smart Playlist"
                ) {
                    editingSmartPlaylist = nil
                    showEditor = true
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(filtered) { sp in
                    let matches = library.evaluateSmartPlaylist(sp)
                    NavigationLink(value: LibraryDestination.smartPlaylist(id: sp.id)) {
                        HStack(spacing: AppSpacing.sm) {
                            ZStack {
                                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                    .fill(AppTheme.accent.opacity(0.2))
                                Image(systemName: "wand.and.stars")
                                    .foregroundStyle(AppTheme.textAccent)
                            }
                            .frame(width: 52, height: 52)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(sp.name)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text("\(songCount(matches.count)) • \(sp.rules.count) \(sp.rules.count == 1 ? "rule" : "rules")")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        Button(role: .destructive) {
                            library.deleteSmartPlaylist(sp.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            editingSmartPlaylist = sp
                            showEditor = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .navigationTitle("Smart Playlists")
        .searchable(text: $searchText, prompt: "Search smart playlists")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingSmartPlaylist = nil
                    showEditor = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Smart Playlist")
            }
        }
        .sheet(isPresented: $showEditor) {
            SmartPlaylistEditorSheet(existing: editingSmartPlaylist) { name, rules, matchAll in
                if var existing = editingSmartPlaylist {
                    existing.name = name
                    existing.rules = rules
                    existing.matchAll = matchAll
                    library.updateSmartPlaylist(existing)
                } else {
                    library.createSmartPlaylist(name: name, rules: rules, matchAll: matchAll)
                }
                editingSmartPlaylist = nil
            }
        }
    }
}

/** Imported tracks, reached from the Playlists tab's Browse section. */
struct ImportedListView: View {
    @EnvironmentObject private var library: Library
    @PlayerHandle private var player

    @AppStorage("library.sortField") private var sortFieldRaw = "Title"
    @AppStorage("library.sortAscending") private var sortAscending = true

    @State private var searchText = ""
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []
    @State private var showAudioImporter = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    /** Every sheet this view presents, through one router. */
    private enum Sheet: Identifiable {
        case bulkPicker
        case editingTrack(String)
        var id: String {
            switch self {
            case .bulkPicker: return "bulkPicker"
            case .editingTrack(let id): return "editingTrack-\(id)"
            }
        }
    }
    @State private var activeSheet: Sheet?

    private var sortedSongs: [Song] {
        let filtered = searchText.isEmpty ? library.importedTracks : library.importedTracks.filter {
            FuzzyMatcher.matches(query: searchText, in: [$0.title, $0.artist, $0.albumName ?? ""])
        }
        return filtered.sorted { lhs, rhs in
            let ordered: Bool
            switch sortFieldRaw {
            case "Artist":
                ordered = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist) == .orderedAscending
            case "Album":
                ordered = (lhs.albumName ?? "").localizedCaseInsensitiveCompare(rhs.albumName ?? "") == .orderedAscending
            case "Date Added":
                ordered = (library.dateAdded(for: lhs.videoId) ?? .distantPast) < (library.dateAdded(for: rhs.videoId) ?? .distantPast)
            case "Play Count":
                ordered = library.playCount(for: lhs.videoId) < library.playCount(for: rhs.videoId)
            default:
                ordered = lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return sortAscending ? ordered : !ordered
        }
    }

    private var supportedAudioTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        if let flac = UTType(filenameExtension: "flac") { types.append(flac) }
        if let aac = UTType(filenameExtension: "aac") { types.append(aac) }
        return types
    }

    var body: some View {
        let songs = sortedSongs

        List {
            if songs.isEmpty {
                EmptyState(
                    systemImage: "waveform.badge.plus",
                    title: "No imported music",
                    message: "Import MP3, M4A, WAV, FLAC, or AAC files from the Files app to play them offline.",
                    actionTitle: "Import Audio Files"
                ) {
                    showAudioImporter = true
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                HStack(spacing: AppSpacing.sm) {
                    Button {
                        Haptics.impact(.light)
                        player.play(songs)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .liquidGlassButton(prominent: true)

                    Button {
                        Haptics.impact(.light)
                        player.play(songs.shuffled())
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .liquidGlassButton(prominent: false)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(songs.indexed) { entry in
                    let index = entry.index
                    let song = entry.song
                    SongRow(
                        song: song,
                        isSelected: isSelecting ? selectedIds.contains(song.videoId) : nil
                    ) {
                        if isSelecting {
                            Haptics.selection()
                            if selectedIds.contains(song.videoId) {
                                selectedIds.remove(song.videoId)
                            } else {
                                selectedIds.insert(song.videoId)
                            }
                        } else {
                            player.play(songs, from: index)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        Button(role: .destructive) {
                            library.removeImportedTrack(song.videoId)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            activeSheet = .editingTrack(song.videoId)
                        } label: {
                            Label("Edit Info", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            activeSheet = .editingTrack(song.videoId)
                        } label: {
                            Label("Edit Info", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            library.removeImportedTrack(song.videoId)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .navigationTitle("Imported")
        .searchable(text: $searchText, prompt: "Search imported")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedIds.removeAll() }
                } label: {
                    Text(isSelecting ? "Done" : "Select")
                        .font(.subheadline.weight(.medium))
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    SortBySection(sortFieldRaw: $sortFieldRaw, sortAscending: $sortAscending)
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .accessibilityLabel("Sort")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                BulkActionBar(selectedCount: selectedIds.count) {
                    activeSheet = .bulkPicker
                } onRemove: {
                    for id in selectedIds {
                        library.removeImportedTrack(id)
                    }
                    selectedIds.removeAll()
                    isSelecting = false
                }
            }
        }
        .fileImporter(isPresented: $showAudioImporter, allowedContentTypes: supportedAudioTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task {
                    var importedCount = 0
                    for url in urls {
                        if (try? await library.importLocalAudio(from: url)) != nil {
                            importedCount += 1
                        }
                    }
                    if importedCount > 0 {
                        Haptics.notification(.success)
                        statusMessage = "Imported \(importedCount) audio \(importedCount == 1 ? "file" : "files")."
                    }
                }
            case .failure(let error):
                errorMessage = "Import failed: \(error.localizedDescription)"
            }
        }
        .alert("Import", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .transientToast(message: $statusMessage)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .bulkPicker:
                BulkPlaylistPicker(songs: library.importedTracks.filter { selectedIds.contains($0.videoId) }) {
                    isSelecting = false
                    selectedIds.removeAll()
                }
            case .editingTrack(let videoId):
                TrackMetadataEditor(videoId: videoId)
            }
        }
    }
}

    // MARK: - Bulk Action Bar

    private var bulkActionBar: some View {
        BulkActionBar(
            selectedCount: selectedIds.count,
            showsRemove: currentTab == .favorites || currentTab == .downloads
        ) {
            activeSheet = .bulkPlaylistPicker
        } onRemove: {
            bulkRemoveSelected()
        }
    }

    private func bulkRemoveSelected() {
        let targets = selectedSongsForCurrentTab
        // One library refresh for the whole selection, not one per song.
        switch currentTab {
        case .favorites: library.unlike(targets)
        case .downloads: library.removeDownloads(targets.map(\.videoId))
        default: break
        }
        Haptics.notification(.success)
        selectedIds.removeAll()
        isSelecting = false
    }

    // MARK: - Helpers

    private var filteredPlaylists: [LocalPlaylist] {
        library.playlists.filter {
            searchText.isEmpty || FuzzyMatcher.matches(query: searchText, in: [$0.name])
        }
    }

    private var selectedSongsForCurrentTab: [Song] {
        let pool: [Song]
        switch currentTab {
        case .songs: pool = library.allLibrarySongs
        case .favorites: pool = library.liked
        case .downloads: pool = library.downloads.map(\.song)
        case .recents:
            switch recentsSection {
            case .added: pool = library.allLibrarySongs
            case .played: pool = library.recent
            case .mostPlayed: pool = library.allLibrarySongs
            case .history: pool = library.history.map(\.song)
            }
        case .recentlyPlayed: pool = library.recent
        default: pool = []
        }
        return pool.filter { selectedIds.contains($0.videoId) }
    }

    private func toggleSelection(_ id: String) {
        Haptics.selection()
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    /** An album entry counts as selected when every one of its songs is. */
    private func albumSongsSelected(_ collection: RecentAlbumCollection) -> Bool {
        !collection.songs.isEmpty && collection.songs.allSatisfy { selectedIds.contains($0.videoId) }
    }

    /** Tapping an album entry in select mode toggles all of its songs. */
    private func toggleAlbumSelection(_ collection: RecentAlbumCollection) {
        Haptics.selection()
        let ids = collection.songs.map(\.videoId)
        if albumSongsSelected(collection) {
            selectedIds.subtract(ids)
        } else {
            selectedIds.formUnion(ids)
        }
    }

    private func filteredSongs(_ songs: [Song]) -> [Song] {
        guard !searchText.isEmpty else { return songs }
        // The same typo-tolerant matcher the Search tab's offline path uses,
        // as an order-preserving filter (not a re-rank): a "Recently Added"
        // list stays in date order, a "Most Played" list in play order.
        return songs.filter {
            FuzzyMatcher.matches(query: searchText, in: [$0.title, $0.artist, $0.albumName ?? ""])
        }
    }

    private func filteredAndSorted(_ songs: [Song]) -> [Song] {
        let filtered = filteredSongs(songs)
        return filtered.sorted { lhs, rhs in
            let ordered: Bool
            switch sortField {
            case .title:
                ordered = lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .artist:
                ordered = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist) == .orderedAscending
            case .album:
                ordered = (lhs.albumName ?? "").localizedCaseInsensitiveCompare(rhs.albumName ?? "") == .orderedAscending
            case .dateAdded:
                ordered = (library.dateAdded(for: lhs.videoId) ?? .distantPast) < (library.dateAdded(for: rhs.videoId) ?? .distantPast)
            case .playCount:
                ordered = library.playCount(for: lhs.videoId) < library.playCount(for: rhs.videoId)
            }
            return sortAscending ? ordered : !ordered
        }
    }

    private func playShuffleHeader(_ songs: [Song]) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Button {
                Haptics.impact(.light)
                player.play(songs)
            } label: {
                Label("Play", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .liquidGlassButton(prominent: true)

            Button {
                Haptics.impact(.light)
                player.play(songs.shuffled())
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .liquidGlassButton(prominent: false)
        }
    }

    private func handleAudioImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task {
                var importedCount = 0
                for url in urls {
                    if (try? await library.importLocalAudio(from: url)) != nil {
                        importedCount += 1
                    }
                }
                if importedCount > 0 {
                    Haptics.notification(.success)
                    statusBanner = "Imported \(importedCount) audio \(importedCount == 1 ? "file" : "files")."
                }
            }
        case .failure(let error):
            errorMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                try library.importBackup(data)
                Haptics.notification(.success)
                statusBanner = "Library backup restored."
            } catch {
                errorMessage = "Couldn't restore backup: \(error.localizedDescription)"
            }
        case .failure(let error):
            errorMessage = "Couldn't open backup file: \(error.localizedDescription)"
        }
    }
}

// MARK: - Shared Library Components

/**
 * One bulk-action bar for every multi-select surface: count, Add to
 * Playlist, and a destructive-tinted Remove. LibraryView, ImportedListView
 * and LocalPlaylistView used to carry three near-identical copies whose
 * Remove label ("Remove" vs "Delete") and tint drifted per screen.
 */
struct BulkActionBar: View {
    var selectedCount: Int
    var showsRemove: Bool = true
    var onAddToPlaylist: () -> Void
    var onRemove: (() -> Void)? = nil

    var body: some View {
        LiquidGlassContainer {
            HStack(spacing: AppSpacing.sm) {
                Text("\(selectedCount) selected")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)

                Spacer()

                Button(action: onAddToPlaylist) {
                    Label("Add to Playlist", systemImage: "text.badge.plus")
                }
                .liquidGlassButton(prominent: true)
                .disabled(selectedCount == 0)

                if showsRemove, let onRemove {
                    Button(role: .destructive, action: onRemove) {
                        Label("Remove", systemImage: "trash")
                    }
                    .liquidGlassButton(prominent: false, tint: AppTheme.destructive)
                    .disabled(selectedCount == 0)
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.bottom, AppSpacing.xs)
    }
}

/**
 * One transient toast for confirmation feedback: a capsule over the content
 * that dismisses itself after 3.5s. LibraryView and ImportedListView used
 * to carry verbatim copies of the same ~40 lines.
 */
struct TransientToast: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message {
                    HStack(spacing: AppSpacing.xs) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.textAccent)
                        Text(message)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                        Button {
                            self.message = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.subtle)
                        }
                    }
                    .padding(.horizontal, AppSpacing.md)
                    .padding(.vertical, AppSpacing.xs)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                    .padding(.top, AppSpacing.sm)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: message)
            .task(id: message) {
                guard message != nil else { return }
                try? await Task.sleep(for: .seconds(3.5))
                guard !Task.isCancelled else { return }
                withAnimation { message = nil }
            }
    }
}

extension View {
    /** Confirmation feedback as a transient toast over the content. */
    func transientToast(message: Binding<String?>) -> some View {
        modifier(TransientToast(message: message))
    }
}

/**
 * The shared "Sort By" section: the same five fields and direction toggle
 * LibraryView and ImportedListView used to duplicate. Both write the same
 * AppStorage keys, so the choice carries across the two surfaces.
 */
struct SortBySection: View {
    @Binding var sortFieldRaw: String
    @Binding var sortAscending: Bool

    var body: some View {
        Section("Sort By") {
            ForEach(LibraryView.SortField.allCases) { field in
                Button {
                    Haptics.selection()
                    if sortFieldRaw == field.rawValue {
                        sortAscending.toggle()
                    } else {
                        sortFieldRaw = field.rawValue
                        sortAscending = true
                    }
                } label: {
                    HStack {
                        Text(LocalizedStringKey(field.rawValue))
                        if sortFieldRaw == field.rawValue {
                            Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                .foregroundStyle(AppTheme.textAccent)
                        }
                    }
                }
            }
        }
    }
}

/**
 * The scrimmed selection checkmark on grid cards in select mode: a black
 * 0.45 scrim behind the ring so the state reads on light art. The accent
 * stays vivid here on purpose — the checkmark sits on a dark scrim, where
 * the darkened textAccent would read worse.
 */
private struct SelectionCheckmark: View {
    var isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isSelected ? AppTheme.accent : .white)
            .background(Circle().fill(.black.opacity(0.45)))
            .padding(AppSpacing.xs)
            .accessibilityHidden(true)
    }
}

/** Applies `.searchable` only when [enabled] — Statistics never reads the query, so its field stays off. */
private struct LibrarySearchModifier: ViewModifier {
    @Binding var text: String
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: "Search your library")
        } else {
            content
        }
    }
}

/**
 * Marks a grid card selected for VoiceOver when it is selected, and says so
 * ("Selected, {title}"). When not selected it leaves the view's own
 * accessibility alone — MediaCard already labels itself.
 */
private struct SelectedAccessibility: ViewModifier {
    var selected: Bool
    var title: String

    func body(content: Content) -> some View {
        if selected {
            content
                .accessibilityAddTraits(.isSelected)
                .accessibilityLabel(Text("Selected, \(title)"))
        } else {
            content
        }
    }
}

/**
 * The one detail header for playlists, collections and smart playlists:
 * content-sized artwork, subtitle, count • precise duration, and
 * Play/Shuffle/Download. The name lives in the navigation title only.
 * The artwork is max-width 200 with aspect fit, so it scales down on narrow
 * screens and at large Dynamic Type instead of clipping.
 */
struct DetailHeader<Cover: View>: View {
    @ViewBuilder var cover: () -> Cover
    /** The collection's name, shown under the cover; nil leaves it to the navigation bar. */
    var title: String? = nil
    var subtitle: String?
    var countText: String
    var durationText: String
    var isExplicit: Bool = false
    var showsDownload: Bool = true
    var allDownloaded: Bool = false
    var isEmpty: Bool = false
    /** Artwork-derived tint for the Play button; nil keeps the app accent. */
    var playTint: Color? = nil
    var onPlay: () -> Void
    var onShuffle: () -> Void
    var onDownload: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: AppSpacing.md) {
            cover()
                .frame(maxWidth: 220)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)

            VStack(spacing: AppSpacing.xxs) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                }

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }

                HStack(spacing: 5) {
                    if isExplicit { ExplicitBadge() }
                    Text([countText, durationText].filter { !$0.isEmpty }.joined(separator: " • "))
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            }

            // Symbols only: Shuffle, Play, Download. Play stays centred — when
            // there is no download action an empty slot holds its place.
            HStack(spacing: AppSpacing.lg) {
                IconActionButton(title: "Shuffle", systemImage: "shuffle", action: onShuffle)

                IconActionButton(title: "Play", systemImage: "play.fill", prominent: true, tint: playTint, action: onPlay)

                if showsDownload, let onDownload {
                    IconActionButton(
                        title: allDownloaded ? "Downloaded" : "Download",
                        systemImage: allDownloaded ? "checkmark" : "arrow.down",
                        action: onDownload
                    )
                    .disabled(allDownloaded)
                } else {
                    Color.clear
                        .frame(width: IconActionButton.regularSize, height: IconActionButton.regularSize)
                        .accessibilityHidden(true)
                }
            }
            .disabled(isEmpty)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.sm)
    }
}

/** A round, symbol-only action button on Liquid Glass. The title is the accessibility label — it is never drawn. */
struct IconActionButton: View {
    static let regularSize: CGFloat = 50
    static let prominentSize: CGFloat = 66

    let title: LocalizedStringKey
    let systemImage: String
    var prominent = false
    /** The fill of a prominent button; nil uses the app accent. */
    var tint: Color? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let size = prominent ? Self.prominentSize : Self.regularSize
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Image(systemName: systemImage)
                .font(prominent ? .title2.weight(.bold) : .body.weight(.semibold))
                .foregroundStyle(prominent ? Color.white : AppTheme.primaryText)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: Circle(), tint: prominent ? (tint ?? AppTheme.accent) : nil, interactive: true)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(Text(title))
    }
}

/** A shortcut tile in the Library's Playlists tab: symbol, name, and how many items are behind it. */
struct LibraryShortcutTile: View {
    let title: LocalizedStringKey
    let systemImage: String
    let count: Int

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.textAccent)
                .frame(width: 36, height: 36)
                .background(AppTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.subtle)
            }
            Spacer(minLength: 0)
        }
        .padding(AppSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/** Precise total length ("42:37", "1:05:22") — whole minutes made two different playlists look identical. */
private func totalLengthText(_ songs: [Song]) -> String {
    let totalMs = songs.reduce(Int64(0)) { $0 + $1.durationMs }
    guard totalMs > 0 else { return "" }
    return formatTime(Double(totalMs) / 1000)
}

/** One Edit sheet for a local playlist: name, description, cover, folder. Replaces the split Rename + Description alerts. */
struct PlaylistEditSheet: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let playlist: LocalPlaylist

    @State private var name: String
    @State private var descriptionText: String
    @State private var folderId: String?

    init(playlist: LocalPlaylist) {
        self.playlist = playlist
        _name = State(initialValue: playlist.name)
        _descriptionText = State(initialValue: playlist.description ?? "")
        _folderId = State(initialValue: playlist.folderId)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Name", text: $name)
                    TextField("Description", text: $descriptionText, axis: .vertical)
                        .lineLimit(3...)
                }
                Section("Cover") {
                    PlaylistArtworkMenu(playlist: playlist)
                }
                if !library.folders.isEmpty {
                    Section("Folder") {
                        Picker("Folder", selection: $folderId) {
                            Text("No Folder").tag(nil as String?)
                            ForEach(library.folders) { folder in
                                Text(folder.name).tag(folder.id as String?)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        library.renamePlaylist(playlist.id, to: name.trimmingCharacters(in: .whitespacesAndNewlines))
                        library.setPlaylistDescription(playlist.id, description: descriptionText)
                        library.movePlaylist(playlist.id, toFolder: folderId)
                        Haptics.notification(.success)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/** A local album/artist page for rows with no browse ID: header + songs. */
struct LocalCollectionDetailView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library

    let title: String
    let subtitle: String
    let songs: [Song]

    var body: some View {
        List {
            DetailHeader(
                cover: { Artwork(url: songs.first?.thumbnailUrl, size: Art.card, corner: AppRadius.md) },
                title: title,
                subtitle: subtitle,
                countText: songCount(songs.count),
                durationText: totalLengthText(songs),
                isExplicit: songs.contains { $0.isExplicit == true },
                showsDownload: true,
                allDownloaded: !songs.isEmpty && songs.allSatisfy { library.isDownloaded($0) },
                isEmpty: songs.isEmpty,
                onPlay: { player.play(songs) },
                onShuffle: { player.play(songs.shuffled()) },
                onDownload: { library.downloadAll(songs) }
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(songs.indexed) { entry in
                let index = entry.index
                let song = entry.song
                SongRow(song: song) {
                    player.play(songs, from: index)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .artworkBackdrop(songs.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Local Playlist View

/** A playlist made on the phone: play it, reorder it, rename it, edit description, move to folder, download it. */
struct LocalPlaylistView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let id: String
    @State private var confirmDelete = false
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []

    /** Every sheet this view presents, through one router. */
    private enum Sheet: Identifiable {
        case export
        case edit
        case bulkPicker
        case duplicates
        var id: String {
            switch self {
            case .export: return "export"
            case .edit: return "edit"
            case .bulkPicker: return "bulkPicker"
            case .duplicates: return "duplicates"
            }
        }
    }
    @State private var activeSheet: Sheet?

    var body: some View {
        Group {
            if let p = library.playlist(id) {
                let duplicates = library.duplicateTracks(in: id)
                List {
                    DetailHeader(
                        cover: { PlaylistCover(playlist: p, corner: AppRadius.md) },
                        title: p.name,
                        subtitle: p.description,
                        countText: songCount(p.songs.count),
                        durationText: totalLengthText(p.songs),
                        isExplicit: p.songs.contains { $0.isExplicit == true },
                        showsDownload: true,
                        allDownloaded: !p.songs.isEmpty && p.songs.allSatisfy { library.isDownloaded($0) },
                        isEmpty: p.songs.isEmpty,
                        onPlay: { player.play(p.songs) },
                        onShuffle: { player.play(p.songs.shuffled()) },
                        onDownload: { library.downloadAll(p.songs) }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if !duplicates.isEmpty {
                        Button {
                            activeSheet = .duplicates
                        } label: {
                            HStack(spacing: AppSpacing.xs) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.yellow)
                                Text("Duplicates found")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text("\(duplicates.count)")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.subtle)
                                Spacer()
                                Text("Review")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.textAccent)
                                Image(systemName: "chevron.forward")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    ForEach(p.songs.indexed) { entry in
                        let i = entry.index
                        let song = entry.song
                        SongRow(song: song, inPlaylist: id, isSelected: isSelecting ? selectedIds.contains(song.videoId) : nil) {
                            if isSelecting {
                                Haptics.selection()
                                if selectedIds.contains(song.videoId) {
                                    selectedIds.remove(song.videoId)
                                } else {
                                    selectedIds.insert(song.videoId)
                                }
                            } else {
                                player.play(p.songs, from: i)
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                    .onDelete { offsets in
                        library.remove(offsets.map { p.songs[$0].videoId }, from: id)
                    }
                    .onMove { from, to in
                        var songs = p.songs
                        songs.move(fromOffsets: from, toOffset: to)
                        library.reorder(id, songs)
                    }

                    // Recommendations only make sense once the playlist has
                    // songs; on an empty playlist they rendered above the
                    // "Playlist is empty" state.
                    if !p.songs.isEmpty {
                        PlaylistExpansionSection(playlistId: id)
                    }

                    if p.songs.isEmpty {
                        EmptyState(
                            systemImage: "music.note",
                            title: "Playlist is empty",
                            message: "Add songs from any song's menu: Add to playlist."
                        )
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .bottomScrollClearance()
                // Select mode IS edit mode here: reorder handles and delete
                // controls come from the same toggle, so there is one
                // selection mode instead of Select next to EditButton.
                .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
                // The name is in the header under the cover; the bar stays clear
                // so the artwork colour runs to the top of the screen.
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {
                            isSelecting.toggle()
                            if !isSelecting { selectedIds.removeAll() }
                        } label: {
                            Image(systemName: isSelecting ? "checkmark" : "checkmark.circle")
                        }
                        .accessibilityLabel(isSelecting ? "Done selecting" : "Select songs")
                        Menu {
                            Button {
                                activeSheet = .edit
                            } label: {
                                Label("Edit Playlist", systemImage: "pencil")
                            }
                            Button {
                                library.duplicatePlaylist(id)
                                Haptics.notification(.success)
                            } label: {
                                Label("Duplicate Playlist", systemImage: "doc.on.doc")
                            }
                            Button {
                                activeSheet = .export
                            } label: {
                                Label("Export…", systemImage: "square.and.arrow.up")
                            }
                            if !library.folders.isEmpty {
                                Menu("Move to Folder") {
                                    if p.folderId != nil {
                                        Button("Remove from Folder") {
                                            library.movePlaylist(id, toFolder: nil)
                                        }
                                    }
                                    ForEach(library.folders) { folder in
                                        Button(folder.name) {
                                            library.movePlaylist(id, toFolder: folder.id)
                                        }
                                    }
                                }
                            }
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Delete Playlist", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("Playlist options")
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if isSelecting {
                        BulkActionBar(selectedCount: selectedIds.count) {
                            activeSheet = .bulkPicker
                        } onRemove: {
                            library.remove(selectedIds, from: id)
                            selectedIds.removeAll()
                            isSelecting = false
                        }
                    }
                }
            } else {
                EmptyState(
                    systemImage: "music.note.list",
                    title: "Playlist deleted",
                    message: "This playlist is no longer in your library."
                )
            }
        }
        // The whole page takes its colour from the playlist's cover.
        .artworkBackdrop(library.playlist(id).flatMap(Self.backdropArtwork))
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .export:
                NavigationStack {
                    TransferExportView(preselected: [id], showsDoneButton: true)
                }
            case .edit:
                if let p = library.playlist(id) {
                    PlaylistEditSheet(playlist: p)
                }
            case .bulkPicker:
                if let p = library.playlist(id) {
                    BulkPlaylistPicker(songs: p.songs.filter { selectedIds.contains($0.videoId) }) {
                        isSelecting = false
                        selectedIds.removeAll()
                    }
                }
            case .duplicates:
                LibraryDuplicatesSheet()
            }
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                library.deletePlaylist(id)
                dismiss()
            }
        }
    }

    /** The artwork the page's backdrop colour comes from: the custom cover when there is one, else the first song's. */
    private static func backdropArtwork(_ playlist: LocalPlaylist) -> String? {
        Library.customArtworkURL(for: playlist)?.absoluteString ?? playlist.covers.first
    }

}

// MARK: - Smart Playlist Editor & Detail

struct SmartPlaylistEditorSheet: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let existing: SmartPlaylist?
    let onSave: (String, [SmartPlaylistRule], Bool) -> Void

    @State private var name: String
    @State private var matchAll: Bool
    @State private var rules: [SmartPlaylistRule]

    init(existing: SmartPlaylist?, onSave: @escaping (String, [SmartPlaylistRule], Bool) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _matchAll = State(initialValue: existing?.matchAll ?? true)
        _rules = State(initialValue: existing?.rules ?? [
            SmartPlaylistRule(field: .isLiked, comparison: .isTrue)
        ])
    }

    private var previewCount: Int {
        let preview = SmartPlaylist(id: "preview", name: name, rules: rules, matchAll: matchAll)
        return library.evaluateSmartPlaylist(preview).count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Smart Playlist Name", text: $name)
                    Picker("Match", selection: $matchAll) {
                        Text("All rules (AND)").tag(true)
                        Text("Any rule (OR)").tag(false)
                    }
                    .pickerStyle(.segmented)
                }

                Section("Rules (\(previewCount) matching tracks)") {
                    ForEach(rules.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: AppSpacing.xs) {
                            Picker("Field", selection: Binding(
                                get: { rules[index].field },
                                set: { newField in
                                    rules[index].field = newField
                                    let valid = validComparisons(for: newField)
                                    if !valid.contains(rules[index].comparison), let first = valid.first {
                                        rules[index].comparison = first
                                    }
                                }
                            )) {
                                ForEach(SmartPlaylistRule.Field.allCases, id: \.self) { field in
                                    Text(fieldLabel(field)).tag(field)
                                }
                            }

                            Picker("Comparison", selection: $rules[index].comparison) {
                                ForEach(validComparisons(for: rules[index].field), id: \.self) { comp in
                                    Text(comparisonLabel(comp)).tag(comp)
                                }
                            }

                            if needsValue(rules[index].comparison) {
                                TextField("Value", text: $rules[index].value)
                                    .textInputAutocapitalization(.never)
                                    .keyboardType(isNumeric(rules[index].field) ? .decimalPad : .default)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        rules.remove(atOffsets: offsets)
                    }

                    Button {
                        rules.append(SmartPlaylistRule(field: .artist, comparison: .contains, value: ""))
                    } label: {
                        Label("Add Rule", systemImage: "plus.circle")
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Smart Playlist" : "Edit Smart Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let resolved = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(resolved.isEmpty ? "Smart Playlist" : resolved, rules, matchAll)
                        dismiss()
                    }
                }
            }
        }
    }

    private func validComparisons(for field: SmartPlaylistRule.Field) -> [SmartPlaylistRule.Comparison] {
        switch field {
        case .artist, .album, .genre, .title:
            return [.contains, .notContains, .equals, .notEquals]
        case .duration, .playCount, .skipCount, .releaseYear, .listeningFrequency:
            return [.equals, .notEquals, .greaterThan, .lessThan, .atLeast, .atMost]
        case .isLiked, .isDownloaded:
            return [.isTrue, .isFalse]
        case .dateAdded, .lastPlayed, .recentlyDiscovered:
            return [.withinDays, .olderThanDays]
        }
    }

    private func isNumeric(_ field: SmartPlaylistRule.Field) -> Bool {
        switch field {
        case .artist, .album, .genre, .title, .isLiked, .isDownloaded: return false
        default: return true
        }
    }

    private func needsValue(_ comp: SmartPlaylistRule.Comparison) -> Bool {
        comp != .isTrue && comp != .isFalse
    }

    private func fieldLabel(_ field: SmartPlaylistRule.Field) -> LocalizedStringKey {
        switch field {
        case .artist: return "Artist"
        case .album: return "Album"
        case .genre: return "Genre"
        case .title: return "Title"
        case .duration: return "Duration (sec)"
        case .playCount: return "Play Count"
        case .skipCount: return "Skip Count"
        case .isLiked: return "Favorite"
        case .isDownloaded: return "Downloaded"
        case .dateAdded: return "Date Added"
        case .lastPlayed: return "Last Played"
        case .releaseYear: return "Release Year"
        case .listeningFrequency: return "Plays per Week (last 4 weeks)"
        case .recentlyDiscovered: return "First Played (Discovered)"
        }
    }

    private func comparisonLabel(_ comp: SmartPlaylistRule.Comparison) -> LocalizedStringKey {
        switch comp {
        case .equals: return "is"
        case .notEquals: return "is not"
        case .contains: return "contains"
        case .notContains: return "does not contain"
        case .greaterThan: return "greater than"
        case .lessThan: return "less than"
        case .atLeast: return "at least"
        case .atMost: return "at most"
        case .isTrue: return "is true"
        case .isFalse: return "is false"
        case .withinDays: return "within last (days)"
        case .olderThanDays: return "older than (days)"
        }
    }
}

struct SmartPlaylistDetailView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    /** The smart playlist's id: the page reads the live playlist, so an edit shows without re-pushing. */
    let id: String

    @State private var showEditor = false

    var body: some View {
        if let smartPlaylist = library.smartPlaylists.first(where: { $0.id == id }) {
            content(smartPlaylist)
        } else {
            EmptyState(
                systemImage: "wand.and.stars",
                title: "Smart playlist deleted",
                message: "This smart playlist is no longer in your library."
            )
        }
    }

    private func content(_ smartPlaylist: SmartPlaylist) -> some View {
        let songs = library.evaluateSmartPlaylist(smartPlaylist)
        return List {
            DetailHeader(
                cover: {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                            .fill(AppTheme.accent.opacity(0.2))
                        Image(systemName: "wand.and.stars")
                            .font(.largeTitle)
                            .foregroundStyle(AppTheme.accent)
                    }
                },
                title: smartPlaylist.name,
                subtitle: "\(smartPlaylist.rules.count) \(smartPlaylist.rules.count == 1 ? "rule" : "rules") • \(smartPlaylist.matchAll ? "match all" : "match any")",
                countText: songCount(songs.count),
                durationText: totalLengthText(songs),
                isExplicit: songs.contains { $0.isExplicit == true },
                showsDownload: true,
                allDownloaded: !songs.isEmpty && songs.allSatisfy { library.isDownloaded($0) },
                isEmpty: songs.isEmpty,
                onPlay: { player.play(songs) },
                onShuffle: { player.play(songs.shuffled()) },
                onDownload: { library.downloadAll(songs) }
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if songs.isEmpty {
                EmptyState(
                    systemImage: "wand.and.stars",
                    title: "No matching songs",
                    message: "Adjust the smart playlist rules or add more tracks to your library.",
                    actionTitle: "Edit Rules",
                    action: { showEditor = true }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(songs.indexed) { entry in
                    let index = entry.index
                    let song = entry.song
                    SongRow(song: song) { player.play(songs, from: index) }
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .artworkBackdrop(songs.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showEditor = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Edit rules")
            }
        }
        .sheet(isPresented: $showEditor) {
            SmartPlaylistEditorSheet(existing: smartPlaylist) { name, rules, matchAll in
                var updated = smartPlaylist
                updated.name = name
                updated.rules = rules
                updated.matchAll = matchAll
                library.updateSmartPlaylist(updated)
            }
        }
    }
}

struct AutomaticCollectionDetailView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    let collection: AutomaticCollection

    var body: some View {
        List {
            DetailHeader(
                cover: { Artwork(url: collection.songs.first?.thumbnailUrl, size: Art.card, corner: AppRadius.md) },
                title: collection.title,
                subtitle: collection.subtitle,
                countText: songCount(collection.songs.count),
                durationText: totalLengthText(collection.songs),
                isExplicit: collection.songs.contains { $0.isExplicit == true },
                showsDownload: true,
                allDownloaded: !collection.songs.isEmpty && collection.songs.allSatisfy { library.isDownloaded($0) },
                isEmpty: collection.songs.isEmpty,
                onPlay: { player.play(collection.songs) },
                onShuffle: { player.play(collection.songs.shuffled()) },
                onDownload: { library.downloadAll(collection.songs) }
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(collection.songs.indexed) { entry in
                let index = entry.index
                let song = entry.song
                SongRow(song: song) { player.play(collection.songs, from: index) }
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .artworkBackdrop(collection.songs.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Bulk Playlist Picker & Backup Document

struct BulkPlaylistPicker: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let songs: [Song]
    let onComplete: () -> Void
    @State private var showNew = false

    var body: some View {
        NavigationStack {
            List {
                Button {
                    showNew = true
                } label: {
                    Label("New Playlist", systemImage: "plus")
                }

                ForEach(library.playlists) { playlist in
                    Button {
                        for song in songs {
                            library.add(song, to: playlist.id)
                        }
                        Haptics.notification(.success)
                        onComplete()
                        dismiss()
                    } label: {
                        HStack(spacing: AppSpacing.sm) {
                            PlaylistCover(playlist: playlist).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name).foregroundStyle(AppTheme.primaryText)
                                Text(songCount(playlist.songs.count)).font(.caption).foregroundStyle(AppTheme.subtle)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add \(songCount(songs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(isPresented: $showNew) {
                CreatePlaylistView(initialSongs: songs) { _ in
                    Haptics.notification(.success)
                    onComplete()
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct LibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Imported Track Metadata Editor

/** Edits the title, artist, album, genre, year and cover of a user-imported audio file. */
struct TrackMetadataEditor: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let videoId: String

    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var genre = ""
    @State private var year = ""
    @State private var newArtwork: Data?
    @State private var removeArtwork = false
    @State private var photoItem: PhotosPickerItem?
    @State private var importingImage = false
    @State private var errorMessage: String?
    @State private var loaded = false

    private var track: Song? { library.importedTracks.first { $0.videoId == videoId } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        artworkPreview
                            .frame(width: 140, height: 140)
                            .accessibilityLabel("Cover artwork")
                        Spacer()
                    }
                    .listRowBackground(Color.clear)

                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        importingImage = true
                    } label: {
                        Label("Choose from Files", systemImage: "folder")
                    }
                    if newArtwork != nil || (!removeArtwork && track?.thumbnailUrl != nil) {
                        Button(role: .destructive) {
                            newArtwork = nil
                            removeArtwork = true
                        } label: {
                            Label("Remove Artwork", systemImage: "trash")
                        }
                    }
                } header: {
                    Text("Artwork")
                }

                Section {
                    TextField("Title", text: $title)
                    TextField("Artist", text: $artist)
                    TextField("Album", text: $album)
                    TextField("Genre", text: $genre)
                    TextField("Year", text: $year)
                        .keyboardType(.numberPad)
                } header: {
                    Text("Details")
                } footer: {
                    Text("Changes apply everywhere this track appears in your library. The audio file isn't modified.")
                }
            }
            .navigationTitle("Edit Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || track == nil)
                }
            }
            .onAppear(perform: loadIfNeeded)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    do {
                        if let data = try await item.loadTransferable(type: Data.self) {
                            setArtwork(data)
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
                switch result {
                case let .success(urls):
                    guard let url = urls.first else { return }
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    do { setArtwork(try Data(contentsOf: url)) } catch { errorMessage = error.localizedDescription }
                case let .failure(error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Couldn't Update Track", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    @ViewBuilder
    private var artworkPreview: some View {
        if let newArtwork, let image = UIImage(data: newArtwork) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        } else {
            Artwork(url: removeArtwork ? nil : track?.thumbnailUrl, size: Art.card, corner: AppRadius.md)
        }
    }

    private func loadIfNeeded() {
        guard !loaded, let track else { return }
        loaded = true
        title = track.title
        artist = track.artist
        album = track.albumName ?? ""
        genre = track.genre ?? ""
        year = track.releaseYear.map(String.init) ?? ""
    }

    /** Normalizes any picked image to a bounded JPEG so covers stay small on disk. */
    private func setArtwork(_ data: Data) {
        guard let normalized = normalizedCoverJPEG(data) else {
            errorMessage = String(localized: "The selected file isn't an image.")
            return
        }
        newArtwork = normalized
        removeArtwork = false
    }

    private func save() {
        do {
            try library.updateImportedTrack(
                videoId,
                title: title,
                artist: artist,
                album: album,
                genre: genre,
                releaseYear: Int(year.trimmingCharacters(in: .whitespaces)),
                artworkData: newArtwork,
                removeArtwork: removeArtwork
            )
            Haptics.notification(.success)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Playlist Cover Picker

/** Picks a custom playlist cover from Photos or Files, or restores the automatic mosaic. */
struct PlaylistArtworkMenu: View {
    @EnvironmentObject private var library: Library
    let playlist: LocalPlaylist

    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var importingImage = false
    @State private var errorMessage: String?

    var body: some View {
        Menu {
            Button {
                showPhotos = true
            } label: {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
            }
            Button {
                importingImage = true
            } label: {
                Label("Choose from Files", systemImage: "folder")
            }
            if playlist.customArtworkPath != nil {
                Button(role: .destructive) {
                    try? library.setPlaylistArtwork(playlist.id, imageData: nil)
                } label: {
                    Label("Use Automatic Cover", systemImage: "square.grid.2x2")
                }
            }
        } label: {
            Label("Change Cover", systemImage: "photo")
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    if let data = try await item.loadTransferable(type: Data.self) { apply(data) }
                } catch {
                    errorMessage = error.localizedDescription
                }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do { apply(try Data(contentsOf: url)) } catch { errorMessage = error.localizedDescription }
            case let .failure(error):
                errorMessage = error.localizedDescription
            }
        }
        .alert("Couldn't Change Cover", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func apply(_ data: Data) {
        guard let normalized = normalizedCoverJPEG(data) else {
            errorMessage = String(localized: "The selected file isn't an image.")
            return
        }
        do {
            try library.setPlaylistArtwork(playlist.id, imageData: normalized)
            Haptics.notification(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Library Duplicates

/** Songs that appear in the library more than once under different ids, with ways to clean them up. */
struct LibraryDuplicatesSheet: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let groups = library.duplicateSongGroups
        NavigationStack {
            List {
                if groups.isEmpty {
                    EmptyState(
                        systemImage: "checkmark.seal",
                        title: "No duplicates found",
                        message: "Every song in your library appears only once."
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(groups, id: \.first?.videoId) { group in
                        Section {
                            ForEach(group, id: \.videoId) { song in
                                SongRow(song: song) { player.play(group, from: group.firstIndex(of: song) ?? 0) }
                                    .swipeActions {
                                        removalButtons(for: song)
                                    }
                                    .contextMenu {
                                        removalButtons(for: song)
                                    }
                            }
                        } header: {
                            Text(group.first.map { "\($0.title) — \($0.artist)" } ?? "")
                        } footer: {
                            Text(sourceSummary(group))
                        }
                    }
                }
            }
            .navigationTitle("Duplicates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func removalButtons(for song: Song) -> some View {
        if song.isLocalTrack, library.importedTracks.contains(where: { $0.videoId == song.videoId }) {
            Button(role: .destructive) { library.removeImportedTrack(song.videoId) } label: {
                Label("Delete Imported File", systemImage: "trash")
            }
        }
        if library.isDownloaded(song) {
            Button(role: .destructive) { library.removeDownload(song.videoId) } label: {
                Label("Remove Download", systemImage: "arrow.down.circle.dotted")
            }
        }
        if library.isLiked(song) {
            Button { library.toggleLike(song) } label: {
                Label("Remove from Liked", systemImage: "heart.slash")
            }
        }
        ForEach(library.playlists.filter { $0.songs.contains { $0.videoId == song.videoId } }) { playlist in
            Button { library.remove(song.videoId, from: playlist.id) } label: {
                Label("Remove from \(playlist.name)", systemImage: "minus.circle")
            }
        }
    }

    private func sourceSummary(_ group: [Song]) -> String {
        group.map { song -> String in
            if song.isLocalTrack { return String(localized: "Imported") }
            if library.isDownloaded(song) { return String(localized: "Downloaded") }
            if library.isLiked(song) { return String(localized: "Liked") }
            return String(localized: "Streaming")
        }
        .joined(separator: " • ")
    }
}

// MARK: - Storage Usage

/** What the library keeps on the device, by kind, with clean-up. */
struct LibraryStorageSheet: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var cleaned = false
    @State private var confirmCleanup = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Downloads", bytes: library.downloadedBytes, detail: songCount(library.downloads.count))
                    row("Imported Music", bytes: library.importedBytes, detail: songCount(library.importedTracks.count))
                    row("Playlist Covers", bytes: library.playlistArtworkBytes, detail: nil)
                } header: {
                    Text("On This Device")
                } footer: {
                    Text("Total: \(ByteCountFormatter.string(fromByteCount: library.storageUsageBytes, countStyle: .file))")
                }

                Section {
                    // The menu's "Clean Up Storage" lived here too, as the
                    // only cleanup action — with a sparkles icon that reads
                    // as AI/magic, not cleanup, and no confirmation. The
                    // trash icon says what it does, and the dialog confirms
                    // it before anything is deleted.
                    Button {
                        confirmCleanup = true
                    } label: {
                        Label("Remove Orphaned Files", systemImage: "trash")
                    }
                    if !library.downloads.isEmpty {
                        Button(role: .destructive) {
                            for d in library.downloads { library.removeDownload(d.song.videoId) }
                        } label: {
                            Label("Remove All Downloads", systemImage: "trash")
                        }
                    }
                } footer: {
                    if cleaned {
                        Text("Files no longer referenced by your library were removed.")
                    }
                }
            }
            .navigationTitle("Storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Remove orphaned files?", isPresented: $confirmCleanup, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    library.cleanupStorage()
                    Haptics.notification(.success)
                    cleaned = true
                }
            } message: {
                Text("Files no longer referenced by your library will be removed.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: LocalizedStringKey, bytes: Int64, detail: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(AppTheme.subtle)
                }
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .monospacedDigit()
                .foregroundStyle(AppTheme.subtle)
        }
        .accessibilityElement(children: .combine)
    }
}
