import Foundation
import OpenShare
import OpenTuneCore
import SwiftUI

enum OpenShareEntry {
    static let title = "Transfer Playlists with Open Share"
    static let symbol = "arrow.left.arrow.right"
}

@MainActor
final class OpenShareCenter: ObservableObject {
    struct Presentation: Identifiable {
        let id = UUID()
        let source: OpenShareTransferSource
    }

    @Published var presentation: Presentation?
    @Published private(set) var interruptedCount = 0

    let configuration: OpenShareConfiguration
    private let library: Library

    init(library: Library) {
        self.library = library
        let providers: [any OpenShareProvider] = [SpotifyEmbedProvider(), AppleMusicPageProvider()]
        configuration = OpenShareConfiguration(
            destination: OpenTuneDestinationAdapter(library: library),
            providers: providers,
            accent: AppTheme.accent,
            onCompletion: { [weak library] result in
                guard result.destinationPlaylistID != nil, let library else { return }
                SpotlightIndexer.shared.indexLibrary(library)
            },
            onOpenPlaylist: { playlistID in
                NotificationCenter.default.post(name: .openTuneOpenPlaylist, object: nil, userInfo: ["playlistId": playlistID])
            }
        )
    }

    func present(_ source: OpenShareTransferSource = .none) {
        presentation = Presentation(source: source)
    }

    @discardableResult
    func open(file url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let directory = configuration.storage.temporaryDirectory
        let ext = url.pathExtension.isEmpty ? OpenShareDocument.fileExtension : url.pathExtension
        let local = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: local)
            present(.file(local))
            return true
        } catch {
            present(.file(url))
            return false
        }
    }

    nonisolated static func handles(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == OpenShareDocument.fileExtension
    }

    func launch() async {
        let identity = configuration.destination.identity
        interruptedCount = await configuration.client.resumableTransfers().filter { $0.destination == identity }.count
    }
}
