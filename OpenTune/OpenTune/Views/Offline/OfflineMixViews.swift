import OpenTuneCore
import SwiftUI

struct OfflineBadge: View {
    var body: some View {
        Label("Available offline", systemImage: "arrow.down.circle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.textAccent)
            .accessibilityLabel("Available offline")
    }
}

struct OfflineMixCard: View {
    let mix: OfflineMix
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                MixCover(songs: mix.songs, corner: AppRadius.md)
                    .frame(width: width, height: width)

                Image(systemName: "arrow.down.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.65), in: Circle())
                    .padding(AppSpacing.xs)
                    .accessibilityHidden(true)
            }

            Text(mix.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)

            Text(songCount(mix.songs.count))
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mix.title), \(songCount(mix.songs.count)), available offline")
    }
}

struct OfflineMixSection: View {
    @ObservedObject private var store = OfflineMixStore.shared

    var body: some View {
        if !store.mixes.isEmpty {
            ShelfSection(title: "Offline Mix", strapline: "Available offline") {
                ForEach(store.mixes) { mix in
                    NavigationLink(value: OfflineDestination.mix(mix.kind)) {
                        OfflineMixCard(mix: mix)
                    }
                    .buttonStyle(.plain)
                }
            }
            .task { store.activate() }
        }
    }
}

struct OfflineMixListView: View {
    @ObservedObject private var store = OfflineMixStore.shared

    var body: some View {
        List {
            if store.mixes.isEmpty {
                EmptyState(
                    systemImage: "arrow.down.circle",
                    title: store.isRefreshing ? "Building your offline mixes" : "No offline mixes yet",
                    message: "Offline mixes appear once at least \(OfflineMixGenerator.minimumSongs) downloaded or imported songs are verified on this device."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(store.mixes) { mix in
                        NavigationLink(value: OfflineDestination.mix(mix.kind)) {
                            HStack(spacing: AppSpacing.sm) {
                                MixCover(songs: mix.songs)
                                    .frame(width: 56, height: 56)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mix.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(1)
                                    Text(mix.subtitle)
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.subtle)
                                        .lineLimit(2)
                                    Text(songCount(mix.songs.count))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                        .listRowBackground(Color.clear)
                    }
                } footer: {
                    Text("Built only from \(songCount(store.verifiedCount)) verified on this device. Nothing here needs a connection.")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .navigationTitle("Offline Mixes")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.refresh(force: true)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(store.isRefreshing)
            }
        }
        .task { store.activate() }
    }
}

struct OfflineMixView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @ObservedObject private var store = OfflineMixStore.shared

    @State private var kind: OfflineMixKind
    @State private var toast: String?
    @State private var isWorking = false

    init(kind: OfflineMixKind) {
        _kind = State(initialValue: kind)
    }

    private var mix: OfflineMix? { store.mix(for: kind) }

    private var supportsMoods: Bool {
        switch kind {
        case .personal, .mood: return true
        case .favorites, .notPlayedLately: return false
        }
    }

    private var moodSelection: Binding<MoodStationKind?> {
        Binding(
            get: { kind.mood },
            set: { select($0.map(OfflineMixKind.mood) ?? .personal) }
        )
    }

    var body: some View {
        List {
            if let mix {
                header(mix)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                ForEach(mix.songs.indexed) { entry in
                    SongRow(song: entry.song) {
                        play(mix.songs, from: entry.index)
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                EmptyState(
                    systemImage: "arrow.down.circle",
                    title: store.isRefreshing ? "Building this mix" : "This mix isn't available",
                    message: "There aren't enough verified downloads for it right now."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .artworkBackdrop(mix?.songs.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if supportsMoods {
                        Picker("Mood", selection: moodSelection) {
                            Label("Personal", systemImage: "person.fill").tag(MoodStationKind?.none)
                            ForEach(MoodStationKind.allCases) { mood in
                                Label(mood.title, systemImage: mood.systemImage).tag(MoodStationKind?.some(mood))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Button {
                        saveAsPlaylist()
                    } label: {
                        Label("Save as Playlist", systemImage: "text.badge.plus")
                    }
                    .disabled(mix == nil)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Mix options")
                .disabled(isWorking)
            }
        }
        .transientToast(message: $toast)
        .task { store.activate() }
    }

    private func header(_ mix: OfflineMix) -> some View {
        VStack(spacing: AppSpacing.md) {
            MixCover(songs: mix.songs, corner: AppRadius.md)
                .frame(maxWidth: 220)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
                .accessibilityHidden(true)

            VStack(spacing: AppSpacing.xxs) {
                Text(mix.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)

                Text(mix.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)

                Text([songCount(mix.songs.count), totalLength(mix.songs)].filter { !$0.isEmpty }.joined(separator: " • "))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)

                OfflineBadge()
                    .padding(.top, AppSpacing.xxs)
            }

            HStack(spacing: AppSpacing.lg) {
                Menu {
                    Button {
                        shuffle(mix.songs, mode: .standard)
                    } label: {
                        Label(ShuffleMode.standard.title, systemImage: "shuffle")
                    }
                    Button {
                        shuffle(mix.songs, mode: .intelligent)
                    } label: {
                        Label(ShuffleMode.intelligent.title, systemImage: "sparkles")
                    }
                } label: {
                    Image(systemName: "shuffle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .frame(width: IconActionButton.regularSize, height: IconActionButton.regularSize)
                        .contentShape(Circle())
                        .liquidGlass(in: Circle(), interactive: true)
                }
                .accessibilityLabel("Shuffle")
                .accessibilityHint("Choose Standard or Intelligent Shuffle")

                IconActionButton(title: "Play", systemImage: "play.fill", prominent: true) {
                    play(mix.songs, from: 0)
                }

                IconActionButton(title: "Refresh Mix", systemImage: "arrow.clockwise") {
                    select(kind)
                }
                .disabled(isWorking)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.sm)
    }

    private func totalLength(_ songs: [Song]) -> String {
        let totalMs = songs.reduce(Int64(0)) { $0 + $1.durationMs }
        return totalMs > 0 ? formatTime(Double(totalMs) / 1000) : ""
    }

    private func play(_ songs: [Song], from index: Int) {
        let available = store.playable(songs)
        guard !available.isEmpty else {
            toast = String(localized: "These downloads are no longer on this device.")
            store.refresh(force: true)
            return
        }
        let target = songs.indices.contains(index) ? songs[index].videoId : nil
        let start = target.flatMap { id in available.firstIndex { $0.videoId == id } } ?? 0
        player.play(available, from: start)
    }

    private func shuffle(_ songs: [Song], mode: ShuffleMode) {
        let available = store.playable(songs)
        guard !available.isEmpty else {
            toast = String(localized: "These downloads are no longer on this device.")
            store.refresh(force: true)
            return
        }
        switch mode {
        case .standard:
            player.play(available.shuffled())
        case .intelligent:
            Task {
                let ordered = await store.intelligentOrder(available)
                player.play(ordered)
            }
        }
    }

    private func select(_ next: OfflineMixKind) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let result = await store.regenerate(next)
            isWorking = false
            switch result {
            case .mix:
                kind = next
            case .notEnoughSongs:
                if let mood = next.mood {
                    toast = String(localized: "Not enough downloaded songs fit \(mood.title) yet.")
                } else {
                    toast = String(localized: "Not enough verified downloads for this mix.")
                }
            case .superseded:
                break
            }
        }
    }

    private func saveAsPlaylist() {
        guard let mix else { return }
        library.createPlaylist(mix.title, description: mix.subtitle, songs: mix.songs)
        toast = String(localized: "Saved “\(mix.title)” to your playlists.")
    }
}
