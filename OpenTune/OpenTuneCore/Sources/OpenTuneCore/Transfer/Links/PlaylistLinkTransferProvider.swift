import Foundation

// OpenTune Transfer · links: the source provider behind "Paste a playlist link".
// It turns one `ResolvedPlaylistLink` into one `SourcePlaylist`, delegating to
// the provider that owns the link. Spotify and Apple Music loaders live in the
// app (they need OAuth / MusicKit) and are injected through these protocols.

/** Loads a public Spotify playlist or album by id (the app's Spotify Web API client). */
public protocol SpotifyPlaylistLoading: Sendable {
    func playlist(id: String) async throws -> SourcePlaylist
}

/** Loads a public Apple Music catalog playlist, album or song (the app's MusicKit loader). */
public protocol AppleMusicCatalogLinkLoading: Sendable {
    func playlist(for link: ResolvedPlaylistLink) async throws -> SourcePlaylist
}

/** Fetches a YouTube Music browse page; production uses `MusicRepository.collection`. */
public protocol YouTubeMusicCollectionLoading: Sendable {
    func collection(_ browseId: String) async throws -> CollectionPage
}

/** `MusicRepository.collection`, i.e. OpenTune's own YouTube Music client. */
public struct MusicRepositoryCollectionLoader: YouTubeMusicCollectionLoading {
    public init() {}
    public func collection(_ browseId: String) async throws -> CollectionPage {
        // Every page, repeats kept: a transfer must not silently drop the end of a long playlist.
        let full = try await MusicRepository.playlistAllTracks(browseId, limit: TransferLimits.maxTracksPerPlaylist)
        var page = full.page
        page.songs = full.songs
        return page
    }
}

public struct PlaylistLinkTransferProvider: TransferSourceProvider {
    public let link: ResolvedPlaylistLink
    private let spotify: (any SpotifyPlaylistLoading)?
    private let appleMusic: (any AppleMusicCatalogLinkLoading)?
    private let youtubeMusic: any YouTubeMusicCollectionLoading

    public var id: TransferProviderID { .playlistLink }

    public init(
        link: ResolvedPlaylistLink, spotify: (any SpotifyPlaylistLoading)?, appleMusic: (any AppleMusicCatalogLinkLoading)?,
        youtubeMusic: any YouTubeMusicCollectionLoading = MusicRepositoryCollectionLoader()
    ) {
        self.link = link
        self.spotify = spotify
        self.appleMusic = appleMusic
        self.youtubeMusic = youtubeMusic
    }

    /** Resolves [string] first; fails with the resolver's message if it isn't a supported link. */
    public init(
        string: String, spotify: (any SpotifyPlaylistLoading)?, appleMusic: (any AppleMusicCatalogLinkLoading)?,
        youtubeMusic: any YouTubeMusicCollectionLoading = MusicRepositoryCollectionLoader()
    ) throws {
        let link = try PlaylistURLResolver.resolve(string).get()
        self.init(link: link, spotify: spotify, appleMusic: appleMusic, youtubeMusic: youtubeMusic)
    }

    public func descriptor() async -> TransferProviderDescriptor {
        let availability: TransferAvailability
        switch link.provider {
        case .spotify where spotify == nil:
            availability = .unavailable(reason: Self.spotifyUnavailableReason)
        case .appleMusic where appleMusic == nil:
            availability = .unavailable(reason: Self.appleMusicUnavailableReason)
        default:
            availability = .available
        }
        return TransferProviderDescriptor(
            id: .playlistLink, displayName: TransferProviderID.playlistLink.displayName, systemImage: "link",
            summary: "Import a public \(link.provider.displayName) \(link.kind.rawValue) from its link.",
            availability: availability,
            capabilities: link.provider == .youtubeMusic
                ? [.playlistLinks, .trackOrder, .descriptions, .artwork]
                : [.playlistLinks, .trackOrder, .descriptions, .artwork, .isrc],
            alternative: link.provider == .spotify ? .spotifyExport : (link.provider == .appleMusic ? .file : nil)
        )
    }

    public func playlists() async throws -> [SourcePlaylist] {
        [try await load()]
    }

    public func tracks(for playlist: SourcePlaylist) async throws -> [SourceTrack] {
        if let tracks = playlist.tracks { return tracks }
        return try await load().tracks ?? []
    }

    /** The linked playlist with its tracks, in source order. */
    public func load() async throws -> SourcePlaylist {
        try Task.checkCancellation()
        var playlist: SourcePlaylist
        switch link.provider {
        case .youtubeMusic:
            playlist = try await loadYouTubeMusic()
        case .spotify:
            guard let spotify else { throw TransferError.providerUnavailable(provider: .spotify, reason: Self.spotifyUnavailableReason) }
            guard link.kind == .playlist else {
                throw TransferError.unsupportedURL("Only Spotify playlist links can be imported here. For albums, add them to a playlist in Spotify first.")
            }
            playlist = try await spotify.playlist(id: link.id)
        case .appleMusic:
            guard let appleMusic else { throw TransferError.providerUnavailable(provider: .appleMusic, reason: Self.appleMusicUnavailableReason) }
            playlist = try await appleMusic.playlist(for: link)
        default:
            throw TransferError.unsupportedURL(PlaylistURLResolver.supportedHint)
        }
        if let tracks = playlist.tracks, tracks.count > TransferLimits.maxTracksPerPlaylist {
            playlist.tracks = Array(tracks.prefix(TransferLimits.maxTracksPerPlaylist))
        }
        return playlist
    }

    static let spotifyUnavailableReason =
        "Spotify links need a connected Spotify account in this build. You can import a Spotify data export instead."
    static let appleMusicUnavailableReason =
        "Apple Music links can't be opened in this build. Export the playlist from the Music app on a Mac and import the file instead."

    private func loadYouTubeMusic() async throws -> SourcePlaylist {
        let browseId: String
        switch link.kind {
        case .playlist: browseId = "VL" + link.id
        case .album: browseId = link.id
        case .track:
            throw TransferError.unsupportedURL("That's a link to a single YouTube video. Paste a playlist or album link instead.")
        }
        let page: CollectionPage
        do {
            page = try await youtubeMusic.collection(browseId)
        } catch let error as Innertube.Failure {
            throw YouTubeMusicLinkMapper.transferError(error)
        } catch let error as TransferError {
            throw error
        } catch is CancellationError {
            throw TransferError.cancelled
        } catch let error as URLError {
            throw error.code == .cancelled ? TransferError.cancelled : TransferError.network("Couldn't reach YouTube Music. Check your connection and try again.")
        }
        return try YouTubeMusicLinkMapper.sourcePlaylist(page, link: link)
    }
}

/** YouTube Music browse pages as transfer sources. */
public enum YouTubeMusicLinkMapper {
    /** `TrackIdentifiers.providerIds` key holding the YouTube video id — an exact OpenTune `Song.videoId`. */
    public static let providerKey = "youtubeMusic"

    /** [page] as the linked playlist; a page with no title and no songs means YouTube didn't serve it. */
    public static func sourcePlaylist(_ page: CollectionPage, link: ResolvedPlaylistLink) throws -> SourcePlaylist {
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(title.isEmpty && page.songs.isEmpty) else {
            throw TransferError.privateOrInaccessible("This YouTube Music \(link.kind == .album ? "album" : "playlist")")
        }
        let tracks = page.songs.prefix(TransferLimits.maxTracksPerPlaylist).enumerated().map { sourceTrack($1, position: $0) }
        let subtitle = page.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = page.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SourcePlaylist(
            id: link.id, providerID: .youtubeMusic, kind: link.kind == .album ? .album : .playlist,
            name: title.isEmpty ? "YouTube Music playlist" : title,
            description: (description?.isEmpty ?? true) ? nil : description,
            artworkURL: page.thumbnailUrl,
            ownerName: subtitle.isEmpty ? nil : subtitle,
            reportedTrackCount: nil,
            tracks: Array(tracks)
        )
    }

    public static func sourceTrack(_ song: Song, position: Int) -> SourceTrack {
        let duration = song.durationMs
        return SourceTrack(
            id: "\(position)-\(song.videoId)",
            position: position,
            title: song.title,
            artists: AppleMusicNormalizer.splitArtistName(song.artist),
            album: song.albumName,
            durationMs: duration > 0 ? duration : nil,
            releaseDate: song.releaseYear.map { String($0) },
            isExplicit: song.isExplicit,
            identifiers: TrackIdentifiers(
                providerIds: [providerKey: song.videoId],
                sourceURL: "https://music.youtube.com/watch?v=\(song.videoId)"
            )
        )
    }

    public static func transferError(_ failure: Innertube.Failure) -> TransferError {
        switch failure {
        case let .rateLimited(seconds): return .rateLimited(retryAfterSeconds: seconds)
        case let .badResponse(code) where code == 404: return .notFound("This YouTube Music playlist")
        case let .badResponse(code) where code == 400 || code == 401 || code == 403:
            return .privateOrInaccessible("This YouTube Music playlist")
        case let .badResponse(code): return .network("YouTube Music answered with an error (\(code)). Try again later.")
        case .unplayable, .noStream: return .network("YouTube Music couldn't open this playlist.")
        }
    }
}
