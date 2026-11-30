import Foundation
import OpenTuneCore

/**
 * Builds the source provider for a pasted link. The core
 * `PlaylistLinkTransferProvider` does the work; this wires in the app's
 * MusicKit catalog loader and, when connected, a Spotify loader.
 */
enum PlaylistLinkProviderFactory {
    static func provider(
        for link: ResolvedPlaylistLink, spotify: (any SpotifyPlaylistLoading)?
    ) -> PlaylistLinkTransferProvider {
        PlaylistLinkTransferProvider(link: link, spotify: spotify, appleMusic: AppleMusicCatalogLinkLoader())
    }

    /** Resolves [string] without any network access; the error message is safe to show. */
    static func resolve(_ string: String) -> Result<ResolvedPlaylistLink, TransferError> {
        PlaylistURLResolver.resolve(string)
    }
}
