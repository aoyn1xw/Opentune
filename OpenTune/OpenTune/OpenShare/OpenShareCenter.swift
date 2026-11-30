import Foundation
import OpenShare
import OpenShareApple
import OpenTuneCore
import SwiftUI

/** The playlist-creation entry point's wording, the same everywhere it appears. */
enum OpenShareEntry {
    static let title = "Transfer Playlists with Open Share"
    static let symbol = "arrow.left.arrow.right"
}

/**
 * OpenTune's side of OpenShare: builds the SDK configuration (destination adapter, authorized
 * providers, callbacks) and says when the official interface is presented. Every transfer screen
 * is the SDK's own `OpenShareTransferView`; OpenTune draws none of them.
 */
@MainActor
final class OpenShareCenter: ObservableObject {
    /** What RootView presents: the official transfer interface, opened with this source. */
    struct Presentation: Identifiable {
        let id = UUID()
        let source: OpenShareTransferSource
    }

    @Published var presentation: Presentation?
    /** Interrupted transfers found at launch, offered once so they can be resumed. */
    @Published private(set) var interruptedCount = 0

    let configuration: OpenShareConfiguration
    private let library: Library

    init(library: Library) {
        self.library = library
        var providers: [any OpenShareProvider] = [AppleMusicProvider()]
        // Spotify needs the build's own client id (see AGENTS.md); without one the provider isn't registered,
        // so it is never advertised as supported.
        let spotify = SpotifyConfiguration(infoDictionary: Bundle.main.infoDictionary)
        if spotify.isEnabled, let clientID = spotify.clientID, let redirectURI = spotify.redirectURI {
            let configuration = OpenShareSpotifyConfiguration(clientID: clientID, redirectURI: redirectURI)
            if configuration.isValid { providers.insert(SpotifyProvider(configuration: configuration), at: 0) }
        }
        configuration = OpenShareConfiguration(
            destination: OpenTuneDestinationAdapter(library: library),
            providers: providers,
            onCompletion: { [weak library] result in
                // The library already published each change as the adapter made it; let the system surfaces catch up.
                guard result.destinationPlaylistID != nil, let library else { return }
                SpotlightIndexer.shared.indexLibrary(library)
            },
            onOpenPlaylist: { playlistID in
                NotificationCenter.default.post(name: .openTuneOpenPlaylist, object: nil, userInfo: ["playlistId": playlistID])
            }
        )
    }

    /** Presents the official interface on its first screen. */
    func present(_ source: OpenShareTransferSource = .none) {
        presentation = Presentation(source: source)
    }

    /** An `.openshare` file opened from Files or a share sheet: copied into OpenShare's working folder, then presented. */
    func open(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let directory = configuration.storage.temporaryDirectory
        let local = directory.appendingPathComponent("\(UUID().uuidString).\(OpenShareDocument.fileExtension)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: local)
            present(.file(local))
        } catch {
            present(.file(url))
        }
    }

    /** Whether a file opened in OpenTune is an OpenShare document (anything else goes to OpenTune Transfer's file import). */
    nonisolated static func handles(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == OpenShareDocument.fileExtension
    }

    /** Called once at launch: transfers that were running when OpenTune was last closed are interrupted, not running. */
    func launch() async {
        let identity = configuration.destination.identity
        interruptedCount = await configuration.client.resumableTransfers().filter { $0.destination == identity }.count
    }
}
