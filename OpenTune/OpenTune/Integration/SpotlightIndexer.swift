@preconcurrency import CoreSpotlight
import Foundation
import OpenTuneCore
import UniformTypeIdentifiers

@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()

    enum ItemTarget: Equatable {
        case song(videoId: String)
        case playlist(id: String)
    }

    nonisolated private static let songDomain = "com.opentune.ios.spotlight.song"
    nonisolated private static let playlistDomain = "com.opentune.ios.spotlight.playlist"
    nonisolated private static let songPrefix = "song:"
    nonisolated private static let playlistPrefix = "playlist:"

    private var indexed: [String: Int] = [:]
    private var didFullReindex = false
    private var pendingTask: Task<Void, Never>?
    private static let debounceNanoseconds: UInt64 = 2_000_000_000

    private init() {}

    nonisolated static func identifier(forSong videoId: String) -> String {
        "\(songPrefix)\(videoId)"
    }

    nonisolated static func identifier(forPlaylist id: String) -> String {
        "\(playlistPrefix)\(id)"
    }

    static func parseIdentifier(_ identifier: String) -> ItemTarget? {
        if identifier.hasPrefix(songPrefix) {
            let id = String(identifier.dropFirst(songPrefix.count))
            return id.isEmpty ? nil : .song(videoId: id)
        }
        if identifier.hasPrefix(playlistPrefix) {
            let id = String(identifier.dropFirst(playlistPrefix.count))
            return id.isEmpty ? nil : .playlist(id: id)
        }
        return nil
    }

    func indexLibrary(_ library: Library) {
        pendingTask?.cancel()
        pendingTask = Task(priority: .background) { [weak self, weak library] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled, let self, let library else { return }
            await self.reindexNow(library)
        }
    }

    static func indexableSongs(in library: Library) -> [Song] {
        indexableSongs(
            liked: library.liked,
            downloads: library.downloads.map(\.song),
            importedTracks: library.importedTracks,
            playlists: library.playlists
        )
    }

    nonisolated private static func indexableSongs(
        liked: [Song],
        downloads: [Song],
        importedTracks: [Song],
        playlists: [LocalPlaylist]
    ) -> [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        let sources: [[Song]] = [liked, downloads, importedTracks] + playlists.map(\.songs)
        for songs in sources {
            for song in songs where seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        return result
    }

    private struct PreparedDiff: Sendable {
        var fingerprints: [String: Int]
        var songsToIndex: [Song]
        var playlistsToIndex: [LocalPlaylist]
        var toDelete: [String]
        var fullReset: Bool
    }

    private func reindexNow(_ library: Library) async {
        let liked = library.liked
        let downloads = library.downloads.map(\.song)
        let imported = library.importedTracks
        let playlists = library.playlists
        let previousIndexed = self.indexed
        let isInitial = !self.didFullReindex

        let prepared = await BackgroundWorkCoordinator.shared.run(lane: .maintenance, priority: .maintenance) {
            await Task.detached(priority: .background) { () -> PreparedDiff in
                var fingerprints: [String: Int] = [:]
                var songById: [String: Song] = [:]
                var playlistById: [String: LocalPlaylist] = [:]
                let allSongs = Self.indexableSongs(liked: liked, downloads: downloads, importedTracks: imported, playlists: playlists)

                for song in allSongs {
                    let id = Self.identifier(forSong: song.videoId)
                    var hasher = Hasher()
                    hasher.combine(song.title)
                    hasher.combine(song.artist)
                    hasher.combine(song.albumName)
                    hasher.combine(song.genre)
                    hasher.combine(song.thumbnailUrl)
                    fingerprints[id] = hasher.finalize()
                    songById[id] = song
                }
                for playlist in playlists {
                    let id = Self.identifier(forPlaylist: playlist.id)
                    var hasher = Hasher()
                    hasher.combine(playlist.name)
                    hasher.combine(playlist.description)
                    hasher.combine(playlist.songs.count)
                    for song in playlist.songs.prefix(10) { hasher.combine(song.title) }
                    fingerprints[id] = hasher.finalize()
                    playlistById[id] = playlist
                }

                if isInitial {
                    return PreparedDiff(
                        fingerprints: fingerprints,
                        songsToIndex: allSongs,
                        playlistsToIndex: playlists,
                        toDelete: [],
                        fullReset: true
                    )
                }
                let removed = previousIndexed.keys.filter { fingerprints[$0] == nil }
                let changedIds = fingerprints.compactMap { previousIndexed[$0.key] != $0.value ? $0.key : nil }
                return PreparedDiff(
                    fingerprints: fingerprints,
                    songsToIndex: changedIds.compactMap { songById[$0] },
                    playlistsToIndex: changedIds.compactMap { playlistById[$0] },
                    toDelete: Array(removed),
                    fullReset: false
                )
            }.value
        }

        guard !Task.isCancelled else { return }
        didFullReindex = true
        indexed = prepared.fingerprints
        let itemsToIndex = prepared.songsToIndex.map(Self.makeItem(for:)) + prepared.playlistsToIndex.map(Self.makeItem(for:))
        let index = CSSearchableIndex.default()
        if prepared.fullReset {
            try? await index.deleteSearchableItems(withDomainIdentifiers: [Self.songDomain, Self.playlistDomain])
            if !itemsToIndex.isEmpty {
                try? await index.indexSearchableItems(itemsToIndex)
            }
        } else {
            if !prepared.toDelete.isEmpty {
                try? await index.deleteSearchableItems(withIdentifiers: prepared.toDelete)
            }
            if !itemsToIndex.isEmpty {
                try? await index.indexSearchableItems(itemsToIndex)
            }
        }
    }

    nonisolated private static func makeItem(for song: Song) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: UTType.audio)
        attributes.title = song.title
        attributes.artist = song.artist
        attributes.album = song.albumName
        attributes.contentDescription = [song.artist, song.albumName].compactMap { $0 }.joined(separator: " — ")
        attributes.keywords = [song.title, song.artist, song.albumName, song.genre].compactMap { $0 }
        if let urlString = song.thumbnailUrl, let url = URL(string: urlString), url.isFileURL {
            attributes.thumbnailURL = url
        }
        return CSSearchableItem(
            uniqueIdentifier: identifier(forSong: song.videoId),
            domainIdentifier: songDomain,
            attributeSet: attributes
        )
    }

    nonisolated private static func makeItem(for playlist: LocalPlaylist) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: UTType.playlist)
        attributes.title = playlist.name
        let count = playlist.songs.count
        attributes.contentDescription = playlist.description ?? "\(count) \(count == 1 ? "song" : "songs")"
        attributes.keywords = [playlist.name] + playlist.songs.prefix(10).map(\.title)
        return CSSearchableItem(
            uniqueIdentifier: identifier(forPlaylist: playlist.id),
            domainIdentifier: playlistDomain,
            attributeSet: attributes
        )
    }

    @discardableResult
    func handleUserActivity(_ userActivity: NSUserActivity, player: Player, library: Library) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let target = Self.parseIdentifier(identifier) else {
            return false
        }

        switch target {
        case .song(let videoId):
            if let song = findSong(videoId: videoId, in: library) {
                player.play([song])
                NotificationCenter.default.post(name: .openTuneShowNowPlaying, object: nil)
                return true
            }
            return false

        case .playlist(let id):
            guard let playlist = library.playlist(id) else { return false }
            if !playlist.songs.isEmpty {
                player.play(playlist.songs)
                NotificationCenter.default.post(name: .openTuneShowNowPlaying, object: nil)
            } else {
                NotificationCenter.default.post(
                    name: .openTuneOpenPlaylist,
                    object: nil,
                    userInfo: ["playlistId": id]
                )
            }
            return true
        }
    }

    private func findSong(videoId: String, in library: Library) -> Song? {
        if let match = library.allLibrarySongs.first(where: { $0.videoId == videoId }) {
            return match
        }
        if let match = library.playlists.lazy.flatMap(\.songs).first(where: { $0.videoId == videoId }) {
            return match
        }
        if let match = library.liked.first(where: { $0.videoId == videoId }) {
            return match
        }
        if let match = library.downloads.first(where: { $0.song.videoId == videoId })?.song {
            return match
        }
        if let match = library.importedTracks.first(where: { $0.videoId == videoId }) {
            return match
        }
        return nil
    }
}
