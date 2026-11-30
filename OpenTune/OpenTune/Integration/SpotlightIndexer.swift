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

    func indexLibrary(_ library: Library) {
        var uniqueSongs: [String: Song] = [:]
        for song in library.liked {
            uniqueSongs[song.videoId] = song
        }
        for download in library.downloads {
            uniqueSongs[download.song.videoId] = download.song
        }
        for imported in library.importedTracks {
            uniqueSongs[imported.videoId] = imported
        }

        let songItems: [CSSearchableItem] = uniqueSongs.values.map { song in
            let attributes = CSSearchableItemAttributeSet(contentType: UTType.audio)
            attributes.title = song.title
            attributes.artist = song.artist
            attributes.album = song.albumName
            attributes.contentDescription = song.artist
            attributes.keywords = [song.title, song.artist, song.albumName, song.genre].compactMap { $0 }
            if let urlString = song.thumbnailUrl, let url = URL(string: urlString), url.isFileURL {
                attributes.thumbnailURL = url
            }
            return CSSearchableItem(
                uniqueIdentifier: Self.identifier(forSong: song.videoId),
                domainIdentifier: Self.songDomain,
                attributeSet: attributes
            )
        }

        let playlistItems: [CSSearchableItem] = library.playlists.map { playlist in
            let attributes = CSSearchableItemAttributeSet(contentType: UTType.playlist)
            attributes.title = playlist.name
            let count = playlist.songs.count
            attributes.contentDescription = playlist.description ?? "\(count) \(count == 1 ? "song" : "songs")"
            attributes.keywords = [playlist.name] + playlist.songs.prefix(10).map(\.title)
            return CSSearchableItem(
                uniqueIdentifier: Self.identifier(forPlaylist: playlist.id),
                domainIdentifier: Self.playlistDomain,
                attributeSet: attributes
            )
        }

        let allItems = songItems + playlistItems
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: [Self.songDomain, Self.playlistDomain]) { _ in
            guard !allItems.isEmpty else { return }
            index.indexSearchableItems(allItems) { _ in }
        }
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
