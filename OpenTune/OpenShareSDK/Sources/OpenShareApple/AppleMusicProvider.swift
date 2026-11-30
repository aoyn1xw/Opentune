#if canImport(MusicKit)
import Foundation
import MusicKit
import OpenShareCore

/**
 * Apple Music access through MusicKit's permission prompt. There are no tokens to keep:
 * the system holds the permission, and the user changes it in Settings.
 */
@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, visionOS 1.0, *)
public struct MusicKitAuthenticator: OpenShareAuthenticationProvider {
    public let provider: OpenShareProviderID = .appleMusic

    static let turnedOff = "Apple Music access is turned off for this app. Turn it on in Settings."
    static let restricted = "Apple Music access is restricted on this device, for example by Screen Time or a device management profile."
    static let missingUsageDescription = "This app hasn't declared why it needs Apple Music access (NSAppleMusicUsageDescription), so it can't ask for it."

    public init() {}

    public func status() async -> OpenShareAuthorizationStatus {
        Self.status(for: MusicAuthorization.currentStatus)
    }

    static func status(for status: MusicAuthorization.Status) -> OpenShareAuthorizationStatus {
        switch status {
        case .authorized: return .authorized(account: nil)
        case .notDetermined: return .notAuthorized
        case .denied: return .unavailable(reason: turnedOff)
        case .restricted: return .unavailable(reason: restricted)
        @unknown default: return .unavailable(reason: turnedOff)
        }
    }

    /** Shows the system's Apple Music permission prompt; [context] isn't used. */
    public func authorize(using context: any OpenShareAuthorizationContext) async throws {
        if MusicAuthorization.currentStatus == .authorized { return }
        // The system terminates an app that asks without a usage description.
        guard Bundle.main.object(forInfoDictionaryKey: "NSAppleMusicUsageDescription") != nil else {
            throw OpenShareError.providerUnavailable(provider: .appleMusic, reason: Self.missingUsageDescription)
        }
        let status = await MusicAuthorization.request()
        guard status == .authorized else { throw OpenShareError.authorizationDenied(provider: .appleMusic) }
    }

    /** Does nothing: MusicKit permission is managed by the user in Settings, not by the app. */
    public func signOut() async {}
}

/**
 * Apple Music playlists and albums through MusicKit: catalog playlists (`pl.…`), catalog albums,
 * and playlists in the signed-in user's own library (`p.…`, iOS 16 / macOS 14 and later).
 * Read-only. Needs the user's Apple Music permission and the MusicKit App Service enabled for
 * the app's bundle identifier.
 */
@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, visionOS 1.0, *)
public struct AppleMusicProvider: OpenShareProvider {
    public var id: OpenShareProviderID { .appleMusic }
    public var capabilities: OpenShareProviderCapabilities {
        [.publicPlaylists, .privatePlaylists, .albums, .isrc, .artwork, .descriptions, .explicitFlags, .releaseDates, .summaries]
    }
    public var urlPatterns: [OpenShareURLPattern] { AppleMusicLinkParser.urlPatterns }
    public var authorizationRequirement: OpenShareAuthorizationRequirement { .required }
    public var authenticator: (any OpenShareAuthenticationProvider)? { MusicKitAuthenticator() }

    /** Shown when MusicKit can't get a developer token for this app. */
    public static let musicKitServiceReason = "Apple Music lookups need the MusicKit App Service enabled for this app's bundle identifier."
    static let libraryNeedsNewerSystem = "Reading playlists from your Apple Music library needs macOS 14 or later."
    /** Longest artwork edge requested, in pixels. */
    static let artworkSize = min(1_024, OpenShareLimits.maxArtworkDimension)

    public init() {}

    public func recognize(_ input: String) -> OpenShareLinkRecognition {
        AppleMusicLinkParser.recognize(input)
    }

    /**
     * Title, description, artwork and curator without the tracklist. Apple Music reports a track
     * count for albums only, so `trackCount` is nil for playlists.
     */
    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        try Self.check(reference)
        try Self.requireAuthorized()
        do {
            switch reference.kind {
            case .playlist:
                return Self.summary(try await Self.catalogPlaylist(reference), reference: reference)
            case .libraryPlaylist:
                return Self.summary(try await Self.libraryPlaylist(reference), reference: reference)
            case .album:
                return Self.summary(try await Self.catalogAlbum(reference), reference: reference)
            }
        } catch {
            throw Self.map(error, reference: reference)
        }
    }

    /**
     * The playlist or album with every track MusicKit returns, in order, loading batch after batch
     * up to `OpenShareLimits.maxTracksPerPlaylist`. Entries the catalog no longer offers are kept
     * with whatever metadata MusicKit still has for them.
     */
    public func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        try Self.check(reference)
        try Self.requireAuthorized()
        do {
            let summary: OpenSharePlaylistSummary
            let first: MusicItemCollection<Track>?
            var modifiedAt: Date?
            var albumTitle: String?
            switch reference.kind {
            case .playlist, .libraryPlaylist:
                let found = reference.kind == .playlist
                    ? try await Self.catalogPlaylist(reference) : try await Self.libraryPlaylist(reference)
                summary = Self.summary(found, reference: reference)
                modifiedAt = found.lastModifiedDate
                try Task.checkCancellation()
                first = try await found.with([.tracks]).tracks
            case .album:
                let found = try await Self.catalogAlbum(reference)
                summary = Self.summary(found, reference: reference)
                albumTitle = AppleMusicNormalizer.nonEmpty(found.title)
                try Task.checkCancellation()
                first = try await found.with([.tracks]).tracks
            }
            let tracks = try await Self.collect(first, cap: OpenShareLimits.maxTracksPerPlaylist) { loaded in
                progress?(OpenShareRetrievalProgress(loadedTracks: loaded, totalTracks: summary.trackCount))
            }
            let records = tracks.map { track -> AppleMusicTrackRecord in
                var record = Self.record(track)
                // An album's own title is real data for its tracks when MusicKit leaves it out.
                if record.albumTitle == nil { record.albumTitle = albumTitle }
                return record
            }
            return OpenSharePlaylist(
                id: "appleMusic:\(reference.kind.rawValue):\(reference.id)",
                title: summary.title,
                description: summary.description,
                source: summary.source,
                artwork: summary.artwork,
                modifiedAt: modifiedAt,
                tracks: AppleMusicNormalizer.tracks(records)
            )
        } catch {
            throw Self.map(error, reference: reference)
        }
    }

    // MARK: Requests

    private static func check(_ reference: OpenSharePlaylistReference) throws {
        guard reference.provider == .appleMusic else {
            throw OpenShareError.notAPlaylist(reason: "That isn't an Apple Music link.")
        }
        let valid: Bool
        switch reference.kind {
        case .playlist: valid = AppleMusicLinkParser.isCatalogPlaylistID(reference.id)
        case .libraryPlaylist: valid = AppleMusicLinkParser.isLibraryPlaylistID(reference.id)
        case .album: valid = AppleMusicLinkParser.isNumericID(reference.id)
        }
        guard valid else { throw OpenShareError.invalidURL(reason: "That Apple Music link is incomplete.") }
    }

    private static func requireAuthorized() throws {
        switch MusicAuthorization.currentStatus {
        case .authorized: return
        case .notDetermined: throw OpenShareError.authorizationRequired(provider: .appleMusic)
        case .denied: throw OpenShareError.authorizationDenied(provider: .appleMusic)
        case .restricted: throw OpenShareError.providerUnavailable(provider: .appleMusic, reason: MusicKitAuthenticator.restricted)
        @unknown default: throw OpenShareError.authorizationRequired(provider: .appleMusic)
        }
    }

    private static func catalogPlaylist(_ reference: OpenSharePlaylistReference) async throws -> Playlist {
        let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(reference.id))
        guard let playlist = try await request.response().items.first else { throw await notFound(reference) }
        return playlist
    }

    private static func catalogAlbum(_ reference: OpenSharePlaylistReference) async throws -> Album {
        let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(reference.id))
        guard let album = try await request.response().items.first else { throw await notFound(reference) }
        return album
    }

    /** A playlist in the signed-in user's library. Only that user's own library is ever read. */
    private static func libraryPlaylist(_ reference: OpenSharePlaylistReference) async throws -> Playlist {
        guard #available(macOS 14.0, macCatalyst 17.0, *) else {
            throw OpenShareError.providerUnavailable(provider: .appleMusic, reason: libraryNeedsNewerSystem)
        }
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: MusicItemID(reference.id))
        guard let playlist = try await request.response().items.first else {
            // A library link only works for the account whose library it came from.
            throw OpenShareError.privateOrInaccessible("This playlist from a personal Apple Music library")
        }
        return playlist
    }

    /** Every item of [first] and the batches after it, up to [cap], reporting the running count after each batch. */
    private static func collect(_ first: MusicItemCollection<Track>?, cap: Int, onBatch: (Int) -> Void) async throws -> [Track] {
        guard var page = first else {
            onBatch(0)
            return []
        }
        var items = Array(page.prefix(cap))
        onBatch(items.count)
        while items.count < cap, page.hasNextBatch {
            try Task.checkCancellation()
            guard let next = try await page.nextBatch(), !next.isEmpty else { break }
            items.append(contentsOf: next.prefix(cap - items.count))
            onBatch(items.count)
            page = next
        }
        return items
    }

    // MARK: Mapping

    private static func what(_ reference: OpenSharePlaylistReference) -> String {
        switch reference.kind {
        case .playlist: return "This Apple Music playlist"
        case .libraryPlaylist: return "This playlist in your Apple Music library"
        case .album: return "This Apple Music album"
        }
    }

    /**
     * Not in the user's storefront, or removed from the catalog. Catalogs differ by region, so the
     * storefront is named when the link came from a different one.
     */
    private static func notFound(_ reference: OpenSharePlaylistReference) async -> OpenShareError {
        let subject = what(reference)
        if let storefront = reference.storefront, let current = try? await MusicDataRequest.currentCountryCode,
           current.lowercased() != storefront.lowercased() {
            return .notFound("\(subject) (shared from the \(storefront.uppercased()) store, whose catalog may differ from yours)")
        }
        return .notFound(subject)
    }

    private static func source(_ reference: OpenSharePlaylistReference, url: URL?, owner: String?) -> OpenShareSource {
        OpenShareSource(
            provider: .appleMusic, playlistID: reference.id, url: webURL(url) ?? reference.canonicalURL,
            storefront: reference.storefront, ownerName: AppleMusicNormalizer.nonEmpty(owner)
        )
    }

    private static func summary(_ playlist: Playlist, reference: OpenSharePlaylistReference) -> OpenSharePlaylistSummary {
        OpenSharePlaylistSummary(
            title: AppleMusicNormalizer.nonEmpty(playlist.name) ?? "Untitled playlist",
            description: AppleMusicNormalizer.nonEmpty(playlist.standardDescription) ?? AppleMusicNormalizer.nonEmpty(playlist.shortDescription),
            source: source(reference, url: playlist.url, owner: playlist.curatorName),
            artwork: artwork(playlist.artwork),
            trackCount: nil
        )
    }

    private static func summary(_ album: Album, reference: OpenSharePlaylistReference) -> OpenSharePlaylistSummary {
        OpenSharePlaylistSummary(
            title: AppleMusicNormalizer.nonEmpty(album.title) ?? "Untitled album",
            description: AppleMusicNormalizer.nonEmpty(album.editorialNotes?.standard) ?? AppleMusicNormalizer.nonEmpty(album.editorialNotes?.short),
            source: source(reference, url: album.url, owner: album.artistName),
            artwork: artwork(album.artwork),
            trackCount: album.trackCount > 0 ? album.trackCount : nil
        )
    }

    private static func record(_ track: Track) -> AppleMusicTrackRecord {
        AppleMusicTrackRecord(
            id: track.id.rawValue, title: track.title, artistName: track.artistName, albumTitle: track.albumTitle,
            durationSeconds: track.duration, isrc: track.isrc, releaseDate: track.releaseDate,
            contentRating: rating(track.contentRating), url: webURL(track.url),
            discNumber: track.discNumber, trackNumber: track.trackNumber,
            artwork: artwork(track.artwork), catalogID: catalogID(track.playParameters)
        )
    }

    private static func rating(_ rating: ContentRating?) -> AppleMusicContentRating? {
        switch rating {
        case .explicit: return .explicit
        case .clean: return .clean
        default: return nil
        }
    }

    /**
     * The catalog id of a library item, read from its play parameters. MusicKit documents no
     * `catalogID` property; the encoded play parameters of library items carry "catalogId" when
     * the item is also in the catalog. Anything else (absent key, not a number) yields nil.
     */
    private static func catalogID(_ parameters: PlayParameters?) -> String? {
        guard let parameters, let data = try? JSONEncoder().encode(parameters),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let raw = (object["catalogId"] as? String) ?? (object["catalogId"] as? NSNumber)?.stringValue
        guard let raw, AppleMusicNormalizer.isCatalogID(raw) else { return nil }
        return raw
    }

    /** Artwork at up to 1024 px. Library artwork can use a private scheme only MusicKit's views can load; that is left out. */
    private static func artwork(_ artwork: Artwork?) -> OpenShareArtwork? {
        guard let artwork else { return nil }
        let width = artwork.maximumWidth > 0 ? min(artworkSize, artwork.maximumWidth) : artworkSize
        let height = artwork.maximumHeight > 0 ? min(artworkSize, artwork.maximumHeight) : artworkSize
        guard let url = webURL(artwork.url(width: width, height: height)) else { return nil }
        return OpenShareArtwork(url: url, width: width, height: height)
    }

    private static func webURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    /** Phrases in a 403 that mean the app's developer token was refused, rather than the item being private. */
    private static let tokenMarkers = ["token", "authentication", "unauthorized", "developer"]

    /** A readable `OpenShareError` for anything MusicKit threw. Cancellation stays `CancellationError`. */
    private static func map(_ error: any Error, reference: OpenSharePlaylistReference) -> any Error {
        if let error = error as? OpenShareError { return error }
        if error is CancellationError { return error }
        if let url = error as? URLError {
            return url.code == .cancelled ? CancellationError() : OpenShareError.wrap(url)
        }
        switch MusicAuthorization.currentStatus {
        case .denied: return OpenShareError.authorizationDenied(provider: .appleMusic)
        case .restricted: return OpenShareError.providerUnavailable(provider: .appleMusic, reason: MusicKitAuthenticator.restricted)
        case .notDetermined: return OpenShareError.authorizationRequired(provider: .appleMusic)
        default: break
        }
        if let token = error as? MusicTokenRequestError {
            switch token {
            case .permissionDenied, .userTokenRevoked:
                return OpenShareError.authorizationDenied(provider: .appleMusic)
            case .userNotSignedIn:
                return OpenShareError.providerUnavailable(provider: .appleMusic, reason: "Sign in to Apple Music in Settings, then try again.")
            case .privacyAcknowledgementRequired:
                return OpenShareError.providerUnavailable(provider: .appleMusic, reason: "Open the Music app once and accept Apple Music's privacy notice, then try again.")
            case .developerTokenRequestFailed:
                return OpenShareError.providerUnavailable(provider: .appleMusic, reason: musicKitServiceReason)
            default:
                return OpenShareError.network("Apple Music couldn't be reached. Try again shortly.")
            }
        }
        if let request = error as? MusicDataRequest.Error {
            switch request.status {
            case 401:
                return OpenShareError.providerUnavailable(provider: .appleMusic, reason: musicKitServiceReason)
            case 403:
                // Apple answers 403 both for a refused developer token and for content this account may not read.
                let text = (request.title + " " + request.detailText).lowercased()
                if reference.kind != .libraryPlaylist, tokenMarkers.contains(where: { text.contains($0) }) {
                    return OpenShareError.providerUnavailable(provider: .appleMusic, reason: musicKitServiceReason)
                }
                return OpenShareError.privateOrInaccessible(what(reference))
            case 404: return OpenShareError.notFound(what(reference))
            case 429: return OpenShareError.rateLimited(retryAfterSeconds: nil)
            default:
                return OpenShareError.network("Apple Music returned an error (HTTP \(request.status)). Try again shortly.")
            }
        }
        return OpenShareError.network("Apple Music couldn't finish the request. Try again shortly.")
    }
}
#endif
