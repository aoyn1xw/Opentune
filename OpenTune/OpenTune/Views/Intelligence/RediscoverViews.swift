import OpenTuneCore
import SwiftUI

struct RediscoverSection: View {
    @ObservedObject private var store = RediscoverStore.shared

    var body: some View {
        if !store.collections.isEmpty {
            ShelfSection(title: "Rediscover", strapline: "From your listening history") {
                ForEach(store.collections) { collection in
                    NavigationLink(value: IntelligenceDestination.rediscover(collection.kind)) {
                        MixCard(title: collection.title, subtitle: collection.subtitle, songs: collection.songs)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct RediscoverDetailView: View {
    @ObservedObject private var store = RediscoverStore.shared
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute
    let kind: RediscoverCollectionKind

    var body: some View {
        let collection = store.collection(kind)
        let songs = collection?.songs ?? []
        List {
            if let collection {
                DetailHeader(
                    cover: { MixCover(songs: songs, corner: AppRadius.md) },
                    title: collection.title,
                    subtitle: collection.subtitle,
                    countText: songCount(songs.count),
                    durationText: Self.duration(of: songs),
                    isExplicit: false,
                    showsDownload: true,
                    allDownloaded: songs.allSatisfy { library.isDownloaded($0) },
                    isEmpty: songs.isEmpty,
                    onPlay: { player.play(songs) },
                    onShuffle: { player.play(songs.shuffled()) },
                    onDownload: { library.downloadAll(songs) }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(songs.indexed) { entry in
                    SongRow(song: entry.song) {
                        player.play(songs, from: entry.index)
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                EmptyState(
                    systemImage: kind.systemImage,
                    title: kind.title,
                    message: "Nothing fits this collection right now. It fills in from your own listening history."
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .artworkBackdrop(songs.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !songs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save as Playlist", systemImage: "text.badge.plus") {
                        let id = library.createPlaylist(kind.title, description: collection?.subtitle, songs: songs)
                        Haptics.notification(.success)
                        openRoute?(.playlist(id: id))
                    }
                }
            }
        }
        .task { store.activate() }
    }

    private static func duration(of songs: [Song]) -> String {
        let total = songs.reduce(Int64(0)) { $0 + $1.durationMs }
        return total > 0 ? formatTime(Double(total) / 1_000) : ""
    }
}
