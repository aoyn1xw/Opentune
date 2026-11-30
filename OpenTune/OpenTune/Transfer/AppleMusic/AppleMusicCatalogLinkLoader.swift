import Foundation
import MusicKit
import OpenTuneCore

/**
 * Loads a public Apple Music catalog playlist, album or song from a pasted
 * link with `MusicCatalogResourceRequest`. Needs the user's MusicKit
 * permission and the MusicKit app service on the App ID; without them the
 * user is pointed at the file-export route. Read-only.
 */
struct AppleMusicCatalogLinkLoader: AppleMusicCatalogLinkLoading {
    static let exportAlternative = String(localized: "You can export the playlist from the Music app on a Mac and import the file instead.")

    func playlist(for link: ResolvedPlaylistLink) async throws -> SourcePlaylist {
        guard link.provider == .appleMusic else {
            throw TransferError.unsupportedURL(String(localized: "That isn't an Apple Music link."))
        }
        try await authorize()
        let cap = TransferLimits.maxTracksPerPlaylist
        let what: String
        switch link.kind {
        case .playlist: what = String(localized: "This Apple Music playlist")
        case .album: what = String(localized: "This Apple Music album")
        case .track: what = String(localized: "This Apple Music song")
        }
        do {
            switch link.kind {
            case .playlist:
                let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(link.id))
                guard let playlist = try await request.response().items.first else { throw await notFound(what, link) }
                let records = try await AppleMusicTransferProvider.playlistRecords(playlist, cap: cap)
                var source = AppleMusicTransferProvider.sourcePlaylist(playlist)
                source.tracks = AppleMusicNormalizer.sourceTracks(records)
                source.reportedTrackCount = source.tracks?.count
                return source
            case .album:
                let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(link.id))
                guard let album = try await request.response().items.first else { throw await notFound(what, link) }
                let detailed = try await album.with([.tracks])
                let records = try await AppleMusicKitMapping.collectAll(detailed.tracks, cap: cap).map(AppleMusicKitMapping.record)
                var source = AppleMusicTransferProvider.sourcePlaylist(detailed)
                source.tracks = AppleMusicNormalizer.sourceTracks(records)
                return source
            case .track:
                let request = MusicCatalogResourceRequest<MusicKit.Song>(matching: \.id, equalTo: MusicItemID(link.id))
                guard let song = try await request.response().items.first else { throw await notFound(what, link) }
                return SourcePlaylist(
                    id: song.id.rawValue, providerID: .appleMusic, kind: .playlist,
                    name: "\(song.title) – \(song.artistName)",
                    artworkURL: AppleMusicKitMapping.artworkURL(song.artwork),
                    ownerName: AppleMusicKitMapping.nonEmpty(song.artistName),
                    reportedTrackCount: 1,
                    tracks: [AppleMusicNormalizer.sourceTrack(AppleMusicKitMapping.record(song), position: 0)]
                )
            }
        } catch {
            let mapped = AppleMusicKitMapping.transferError(error, what: what)
            if case let .providerUnavailable(provider, reason) = mapped, reason == AppleMusicKitMapping.catalogServiceReason {
                throw TransferError.providerUnavailable(
                    provider: provider,
                    reason: String(localized: "Apple Music links can't be opened in this build. \(Self.exportAlternative)")
                )
            }
            throw mapped
        }
    }

    private func authorize() async throws {
        var status = MusicAuthorization.currentStatus
        if status == .notDetermined { status = await MusicAuthorization.request() }
        switch status {
        case .authorized: return
        case .notDetermined: throw TransferError.notAuthorized(provider: .appleMusic)
        case .restricted:
            throw TransferError.providerUnavailable(
                provider: .appleMusic,
                reason: String(localized: "Apple Music access is restricted on this device. \(Self.exportAlternative)")
            )
        default:
            throw TransferError.providerUnavailable(
                provider: .appleMusic,
                reason: String(localized: "Apple Music links need Apple Music access, which is off. Turn it on in Settings › OpenTune. \(Self.exportAlternative)")
            )
        }
    }

    /** Not in the user's storefront (or removed); mention the region when the link came from another one. */
    private func notFound(_ what: String, _ link: ResolvedPlaylistLink) async -> TransferError {
        if let storefront = link.storefront, let current = try? await MusicDataRequest.currentCountryCode,
           current.lowercased() != storefront.lowercased() {
            return .notFound(String(localized: "\(what) (shared from the \(storefront.uppercased()) store, which may differ from yours)"))
        }
        return .notFound(what)
    }
}
