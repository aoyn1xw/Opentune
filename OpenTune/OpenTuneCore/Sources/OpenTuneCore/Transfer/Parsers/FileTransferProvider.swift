import Foundation

/** A transfer source backed by an already-parsed file, archive or pasted text. */
public struct FileTransferProvider: TransferSourceProvider {
    public let id: TransferProviderID
    public let parsed: ParsedImport
    /** Shown as the account line, e.g. the file name. */
    public let sourceName: String?

    /** [id] is normally `.file`, `.spotifyExport` or `.text`; playlists are re-tagged with it. */
    public init(parsed: ParsedImport, providerID: TransferProviderID, sourceName: String? = nil) {
        self.id = providerID
        self.sourceName = sourceName
        var parsed = parsed
        parsed.playlists = parsed.playlists.map { p in
            var p = p
            p.providerID = providerID
            return p
        }
        self.parsed = parsed
    }

    public func descriptor() async -> TransferProviderDescriptor {
        var capabilities: TransferProviderCapabilities = [.playlists, .trackOrder]
        let tracks = parsed.playlists.lazy.flatMap { $0.tracks ?? [] }
        if tracks.contains(where: { $0.identifiers.isrc != nil }) { capabilities.insert(.isrc) }
        if parsed.playlists.contains(where: { $0.description != nil }) { capabilities.insert(.descriptions) }
        if parsed.playlists.contains(where: { $0.kind == .likedSongs }) { capabilities.insert(.favorites) }
        if parsed.playlists.contains(where: { $0.kind == .album }) { capabilities.insert(.savedAlbums) }
        if parsed.playlists.contains(where: { $0.kind == .librarySongs }) { capabilities.insert(.librarySongs) }
        let (image, summary): (String, String) = switch id {
        case .spotifyExport: ("archivebox", "Playlists and liked songs from the data export Spotify sent you.")
        case .text: ("text.alignleft", "Tracks pasted as text, one per line.")
        default: ("doc.text", "Playlists from a CSV, JSON, TXT, M3U, PLS, XSPF or Apple Music library file.")
        }
        return TransferProviderDescriptor(
            id: id, displayName: id.displayName, systemImage: image, summary: summary, availability: .available,
            capabilities: capabilities, accountName: sourceName
        )
    }

    public func playlists() async throws -> [SourcePlaylist] { parsed.playlists }

    public func tracks(for playlist: SourcePlaylist) async throws -> [SourceTrack] {
        guard let match = parsed.playlists.first(where: { $0.id == playlist.id }) else {
            throw TransferError.notFound("“\(playlist.name)”")
        }
        return match.tracks ?? []
    }
}
