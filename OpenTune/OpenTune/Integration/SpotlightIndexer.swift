@preconcurrency import CoreSpotlight
import Foundation
import OpenTuneCore
import UniformTypeIdentifiers

/// Indexes liked songs, local playlists, and downloaded/imported tracks into CoreSpotlight,
/// and resolves Spotlight search selections back into playback or navigation.
@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()

    enum ItemTarget: Equatable {
        case song(videoId: String)
        case playlist(id: String)
    }

    private static let songDomain = "com.opentune.ios.spotlight.song"
    private static let playlistDomain = "com.opentune.ios.spotlight.playlist"
    private static let songPrefix = "song:"
    private static let playlistPrefix = "playlist:"

    /// Fingerprint of each item indexed during this launch, keyed by unique identifier.
    private var indexed: [String: Int] = [:]
    private var didFullReindex = false
    private var pendingTask: Task<Void, Never>?
    private static let debounceNanoseconds: UInt64 = 2_000_000_000

    private init() {}

    static func identifier(forSong videoId: String) -> String {
        "\(songPrefix)\(videoId)"
    }

    static func identifier(forPlaylist id: String) -> String {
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

    /// Schedules a (debounced) re-index. `Library` calls this after every change, including
    /// play-history writes, so the work is coalesced and only changed items are sent to Spotlight.
    func indexLibrary(_ library: Library) {
        pendingTask?.cancel()
        pendingTask = Task { [weak self, weak library] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled, let self, let library else { return }
            self.reindexNow(library)
        }
    }

    /// The songs that belong in the index: liked, downloaded, imported and songs in local playlists.
    static func indexableSongs(in library: Library) -> [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        let sources: [[Song]] = [library.liked, library.downloads.map(\.song), library.importedTracks]
            + library.playlists.map(\.songs)
        for songs in sources {
            for song in songs where seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        return result
    }

    private func reindexNow(_ library: Library) {
        var items: [String: (fingerprint: Int, item: () -> CSSearchableItem)] = [:]
        for song in Self.indexableSongs(in: library) {
            let id = Self.identifier(forSong: song.videoId)
            var hasher = Hasher()
            hasher.combine(song.title)
            hasher.combine(song.artist)
            hasher.combine(song.albumName)
            hasher.combine(song.genre)
            hasher.combine(song.thumbnailUrl)
            items[id] = (hasher.finalize(), { Self.makeItem(for: song) })
        }
        for playlist in library.playlists {
            let id = Self.identifier(forPlaylist: playlist.id)
            var hasher = Hasher()
            hasher.combine(playlist.name)
            hasher.combine(playlist.description)
            hasher.combine(playlist.songs.count)
            for song in playlist.songs.prefix(10) { hasher.combine(song.title) }
            items[id] = (hasher.finalize(), { Self.makeItem(for: playlist) })
        }

        let index = CSSearchableIndex.default()
        if !didFullReindex {
            // First pass of this launch: drop whatever a previous launch indexed and start clean.
            didFullReindex = true
            indexed = items.mapValues(\.fingerprint)
            let all = items.values.map { $0.item() }
            index.deleteSearchableItems(withDomainIdentifiers: [Self.songDomain, Self.playlistDomain]) { _ in
                guard !all.isEmpty else { return }
                index.indexSearchableItems(all) { _ in }
            }
            return
        }

        let removed = indexed.keys.filter { items[$0] == nil }
        let changed = items.filter { indexed[$0.key] != $0.value.fingerprint }
        indexed = items.mapValues(\.fingerprint)
        if !removed.isEmpty {
            index.deleteSearchableItems(withIdentifiers: Array(removed)) { _ in }
        }
        if !changed.isEmpty {
            index.indexSearchableItems(changed.values.map { $0.item() }) { _ in }
        }
    }

    private static func makeItem(for song: Song) -> CSSearchableItem {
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

    private static func makeItem(for playlist: LocalPlaylist) -> CSSearchableItem {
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
