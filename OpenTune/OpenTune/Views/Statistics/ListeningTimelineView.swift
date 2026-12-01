import OpenTuneCore
import SwiftUI

struct ListeningTimelineView: View {
    private struct SessionGroup: Identifiable {
        let id: UUID
        var entries: [TimelineEntry]
    }

    private struct DayGroup: Identifiable {
        let day: Int
        var sessions: [SessionGroup]

        var id: Int { day }
    }

    private struct Reload: Hashable {
        let filter: TimelineFilter
        let revision: Int
    }

    @EnvironmentObject private var library: Library
    @ObservedObject private var statistics = ListeningStatisticsManager.shared
    @PlayerHandle private var player
    @Environment(\.openRoute) private var openRoute

    @State private var search = ""
    @State private var artistKey: String?
    @State private var artistName: String?
    @State private var likedOnly = false
    @State private var offlineOnly = false
    @State private var outcome: TimelineFilter.Outcome?
    @State private var startDay: Int?
    @State private var endDay: Int?
    @State private var choosingDates = false

    @State private var groups: [DayGroup] = []
    @State private var cursor: TimelineCursor?
    @State private var hasLoaded = false
    @State private var loadedFilter: TimelineFilter?
    @State private var isLoadingMore = false
    @State private var moreTask: Task<Void, Never>?
    @State private var playlistSong: Song?

    private static let pageSize = 60

    init(artistKey: String? = nil, artistName: String? = nil, day: Int? = nil) {
        _artistKey = State(initialValue: artistKey)
        _artistName = State(initialValue: artistName)
        _startDay = State(initialValue: day)
        _endDay = State(initialValue: day)
    }

    private var filter: TimelineFilter {
        var filter = TimelineFilter()
        filter.search = search
        filter.artistKey = artistKey
        filter.likedIDs = likedOnly ? library.likedIds : nil
        filter.offlineOnly = offlineOnly
        filter.outcome = outcome
        filter.startDay = startDay
        filter.endDay = endDay
        return filter
    }

    var body: some View {
        List {
            Section {
                filterBar
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if hasLoaded, groups.isEmpty {
                Section {
                    if filter.isActive {
                        ContentUnavailableView(
                            "No matching listens", systemImage: "line.3.horizontal.decrease.circle",
                            description: Text("Nothing in your recorded history matches these filters.")
                        )
                    } else {
                        StatisticsEmptyState()
                    }
                }
                .listRowBackground(Color.clear)
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.sessions) { session in
                        sessionHeader(session)
                        ForEach(session.entries) { entry in
                            TimelineRow(entry: entry, isLiked: library.likedIds.contains(entry.song.videoId)) {
                                playlistSong = entry.song.song
                            }
                        }
                    }
                } header: {
                    Text(StatFormat.day(group.day, weekday: true))
                }
            }
            if cursor != nil {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowBackground(Color.clear)
                .onAppear(perform: loadMore)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(AppTheme.background)
        .bottomScrollClearance()
        .navigationTitle("Timeline")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search, prompt: "Search songs, artists, albums")
        .task(id: Reload(filter: filter, revision: statistics.revision)) { await reload() }
        .sheet(isPresented: $choosingDates) {
            TimelineDateRangeSheet(startDay: $startDay, endDay: $endDay)
                .presentationDetents([.medium])
        }
        .sheet(item: $playlistSong) { song in
            PlaylistsContainingSheet(song: song) { id in
                playlistSong = nil
                openRoute?(.playlist(id: id))
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.xs) {
                if let artistName {
                    FilterChip(title: "\(artistName) ✕", isSelected: true) {
                        artistKey = nil
                        self.artistName = nil
                    }
                    .accessibilityLabel("Remove artist filter \(artistName)")
                }
                FilterChip(title: dateTitle, isSelected: startDay != nil || endDay != nil) { choosingDates = true }
                FilterChip(title: String(localized: "Liked"), isSelected: likedOnly) { likedOnly.toggle() }
                FilterChip(title: String(localized: "Completed"), isSelected: outcome == .completed) {
                    outcome = outcome == .completed ? nil : .completed
                }
                FilterChip(title: String(localized: "Skipped"), isSelected: outcome == .skipped) {
                    outcome = outcome == .skipped ? nil : .skipped
                }
                FilterChip(title: String(localized: "Offline"), isSelected: offlineOnly) { offlineOnly.toggle() }
            }
            .padding(.vertical, AppSpacing.xxs)
        }
    }

    private var dateTitle: String {
        switch (startDay, endDay) {
        case let (start?, end?) where start == end: return StatFormat.day(start)
        case let (start?, end?): return "\(StatFormat.day(start, year: false)) – \(StatFormat.day(end))"
        case let (start?, nil): return String(localized: "From \(StatFormat.day(start))")
        case let (nil, end?): return String(localized: "Until \(StatFormat.day(end))")
        default: return String(localized: "Dates")
        }
    }

    private func sessionHeader(_ session: SessionGroup) -> some View {
        let first = session.entries.last
        return HStack(spacing: AppSpacing.xs) {
            Image(systemName: "play.circle")
                .accessibilityHidden(true)
            if let first {
                Text("Session from \(StatFormat.time(first.startedAt, offset: first.tzOffset))")
            }
            Spacer(minLength: 0)
            Menu {
                Button {
                    player.play(session.entries.reversed().map(\.song.song))
                } label: {
                    Label("Play Session", systemImage: "play")
                }
                Button {
                    player.addToQueue(session.entries.reversed().map(\.song.song))
                } label: {
                    Label("Add Session to Queue", systemImage: "text.append")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Session options")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(AppTheme.subtle)
        .listRowSeparator(.hidden, edges: .top)
    }

    private func reload() async {
        moreTask?.cancel()
        moreTask = nil
        isLoadingMore = false
        let filter = filter
        let loaded = groups.reduce(0) { $0 + $1.sessions.reduce(0) { $0 + $1.entries.count } }
        let limit = loadedFilter == filter ? max(Self.pageSize, loaded) : Self.pageSize
        await statistics.prepareForDisplay()
        guard let page = try? await statistics.store.timeline(limit: limit, filter: filter), !Task.isCancelled else { return }
        loadedFilter = filter
        var fresh: [DayGroup] = []
        Self.append(page.entries, to: &fresh)
        groups = fresh
        cursor = page.next
        hasLoaded = true
    }

    private func loadMore() {
        guard !isLoadingMore, let cursor else { return }
        isLoadingMore = true
        let filter = filter
        moreTask = Task {
            let page = try? await statistics.store.timeline(after: cursor, limit: Self.pageSize, filter: filter)
            guard !Task.isCancelled else { return }
            if let page {
                Self.append(page.entries, to: &groups)
                self.cursor = page.next
            } else {
                self.cursor = nil
            }
            isLoadingMore = false
        }
    }

    private static func append(_ entries: [TimelineEntry], to groups: inout [DayGroup]) {
        for entry in entries {
            if groups.last?.day != entry.day { groups.append(DayGroup(day: entry.day, sessions: [])) }
            let day = groups.count - 1
            if groups[day].sessions.last?.id != entry.sessionID {
                groups[day].sessions.append(SessionGroup(id: entry.sessionID, entries: []))
            }
            groups[day].sessions[groups[day].sessions.count - 1].entries.append(entry)
        }
    }
}

private struct TimelineRow: View {
    @PlayerHandle private var player
    @EnvironmentObject private var status: NowPlayingStatus
    @Environment(\.openRoute) private var openRoute
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 46

    let entry: TimelineEntry
    let isLiked: Bool
    let showPlaylists: () -> Void

    private var song: Song { entry.song.song }
    private var isCurrent: Bool { status.currentId == entry.song.videoId }

    private var outcome: (text: String, symbol: String)? {
        if entry.skipped { return (String(localized: "Skipped"), "forward.end") }
        if entry.completed == true { return (String(localized: "Completed"), "checkmark") }
        return nil
    }

    private var detail: String {
        var parts = [StatFormat.time(entry.startedAt, offset: entry.tzOffset)]
        if let listened = entry.listenedMs {
            parts.append(String(localized: "\(formatTime(Double(listened) / 1_000)) listened"))
        } else {
            parts.append(String(localized: "Before detailed tracking"))
        }
        if let outcome { parts.append(outcome.text) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Button {
                Haptics.selection()
                player.play([song])
            } label: {
                HStack(spacing: AppSpacing.sm) {
                    Artwork(url: entry.song.thumbnail)
                        .frame(width: artworkSize, height: artworkSize)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.song.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(isCurrent ? AppTheme.textAccent : AppTheme.primaryText)
                            .lineLimit(1)
                        Text(entry.song.artist)
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                            .lineLimit(1)
                        HStack(spacing: AppSpacing.xxs) {
                            if isLiked { Image(systemName: "heart.fill").foregroundStyle(AppTheme.textAccent) }
                            if entry.isOffline { Image(systemName: "arrow.down.circle.fill") }
                            Text(detail).lineLimit(1)
                        }
                        .font(.caption2)
                        .foregroundStyle(AppTheme.tertiaryText)
                        .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(entry.song.title), \(entry.song.artist)")
            .accessibilityValue(accessibilityDetail)
            .accessibilityHint("Double tap to play")

            Menu {
                Section {
                    Button { player.play([song]) } label: { Label("Play", systemImage: "play") }
                    Button { player.playNext(song) } label: { Label("Play next", systemImage: "text.insert") }
                    Button { player.addToQueue(song) } label: { Label("Add to queue", systemImage: "text.append") }
                }
                Section {
                    if let openRoute, let artistId = entry.song.artistId {
                        Button { openRoute(.artist(browseId: artistId)) } label: { Label("Go to artist", systemImage: "person") }
                    }
                    if let openRoute, let albumId = entry.song.albumId {
                        Button { openRoute(.collection(browseId: albumId, title: entry.song.album)) } label: {
                            Label("Go to album", systemImage: "square.stack")
                        }
                    }
                    Button(action: showPlaylists) { Label("Show in Playlists", systemImage: "music.note.list") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .foregroundStyle(AppTheme.subtle)
            }
            .accessibilityLabel("More options for \(entry.song.title)")
        }
    }

    private var accessibilityDetail: String {
        var parts = [detail]
        if isLiked { parts.append(String(localized: "Liked")) }
        if entry.isOffline { parts.append(String(localized: "Played offline")) }
        return parts.joined(separator: ", ")
    }
}

private struct TimelineDateRangeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var startDay: Int?
    @Binding var endDay: Int?
    @State private var from: Date
    @State private var to: Date

    init(startDay: Binding<Int?>, endDay: Binding<Int?>) {
        _startDay = startDay
        _endDay = endDay
        let today = StatisticsDay.today()
        _from = State(initialValue: StatFormat.localDate(startDay.wrappedValue ?? today - 29))
        _to = State(initialValue: StatFormat.localDate(endDay.wrappedValue ?? today))
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $from, in: ...Date(), displayedComponents: .date)
                DatePicker("To", selection: $to, in: ...Date(), displayedComponents: .date)
                Button("Clear Date Range", role: .destructive) {
                    startDay = nil
                    endDay = nil
                    dismiss()
                }
            }
            .navigationTitle("Date Range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        let first = StatFormat.day(for: from)
                        let last = StatFormat.day(for: to)
                        startDay = min(first, last)
                        endDay = max(first, last)
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct PlaylistsContainingSheet: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let song: Song
    let open: (String) -> Void
    @State private var matches: [LocalPlaylist]?

    var body: some View {
        NavigationStack {
            Group {
                if let matches, matches.isEmpty {
                    ContentUnavailableView(
                        "Not in any playlist", systemImage: "music.note.list",
                        description: Text("\(song.title) is not in any of your playlists.")
                    )
                } else {
                    List(matches ?? []) { playlist in
                        Button { open(playlist.id) } label: {
                            HStack(spacing: AppSpacing.sm) {
                                Image(systemName: "music.note.list")
                                    .foregroundStyle(AppTheme.textAccent)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .foregroundStyle(AppTheme.primaryText)
                                    Text("\(playlist.songs.count.formatted()) songs")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Playlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                let playlists = library.playlists
                let videoId = song.videoId
                matches = await Task.detached(priority: .userInitiated) {
                    playlists.filter { $0.songs.contains { $0.videoId == videoId } }
                }.value
            }
        }
    }
}
