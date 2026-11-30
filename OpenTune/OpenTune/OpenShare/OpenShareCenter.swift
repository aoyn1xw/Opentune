import Foundation
import OpenShare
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
        // Credential-free providers, registered by default: a pasted URL is read from the
        // provider's own public page — no client id, developer token, entitlement or user
        // sign-in for either provider. The SDK turns the URL into a file; the app searches
        // its catalog for every song in the file and creates the playlist.
        let providers: [any OpenShareProvider] = [SpotifyEmbedProvider(), AppleMusicPageProvider()]
        configuration = OpenShareConfiguration(
            destination: OpenTuneDestinationAdapter(library: library),
            providers: providers,
            // The transfer sheet tints itself with the user's accent preset instead of the
            // SDK's indigo, so it matches the rest of the app. Nil in the SDK would keep
            // indigo for standalone use.
            accent: AppTheme.accent,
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

    /** A playlist file opened from Files or a share sheet: copied into OpenShare's working folder, then presented. */
    func open(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let directory = configuration.storage.temporaryDirectory
        // Keep the file's own extension: format detection is content-driven, but the
        // extension is the tiebreaker, so a .json/.csv/.xml file must stay one.
        let ext = url.pathExtension.isEmpty ? OpenShareDocument.fileExtension : url.pathExtension
        let local = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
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
