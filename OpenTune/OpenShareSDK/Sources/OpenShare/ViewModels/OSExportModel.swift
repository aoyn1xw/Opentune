#if canImport(SwiftUI)
import Foundation
import OpenShareCore
import SwiftUI

@MainActor
final class OSExportModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case unavailable(String)
        case ready
    }

    struct Prepared: Equatable {
        var documents: [OSExportDocument] = []
        var shareURLs: [URL] = []
        var report: OpenShareMetadataLossReport?
        var failures: [OpenShareExportBundle.Failure] = []
        var trackCount = 0

        static func == (lhs: Prepared, rhs: Prepared) -> Bool {
            lhs.shareURLs == rhs.shareURLs && lhs.report == rhs.report && lhs.failures == rhs.failures && lhs.trackCount == rhs.trackCount
        }
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var playlists: [OpenShareLibraryPlaylist] = []
    @Published var selection: Set<String>
    @Published var format: OpenShareExportFormat = .openShare
    @Published private(set) var prepared = Prepared()
    @Published private(set) var isPreparing = false
    @Published var message: String?
    @Published var errorMessage: String?

    let configuration: OpenShareConfiguration
    private let client: OpenShareClient
    private var didLoad = false
    private var contents: [String: OpenSharePlaylist] = [:]

    init(configuration: OpenShareConfiguration, preselected: Set<String>) {
        self.configuration = configuration
        client = configuration.client
        selection = preselected
    }

    var destinationName: String { configuration.destination.identity.displayName }

    var selectedPlaylists: [OpenShareLibraryPlaylist] { playlists.filter { selection.contains($0.id) } }

    struct PreparationKey: Equatable {
        var ready: Bool
        var format: OpenShareExportFormat
        var selection: Set<String>
    }

    var prepareKey: PreparationKey { PreparationKey(ready: phase == .ready, format: format, selection: selection) }
    private var preparedKey: PreparationKey?
    var canExport: Bool { preparedKey == prepareKey && !prepared.documents.isEmpty && !isPreparing }

    func load() async {
        guard !didLoad else { return }
        didLoad = true
        do {
            playlists = try await client.libraryPlaylists(in: configuration.destination)
            selection.formIntersection(Set(playlists.map(\.id)))
            if playlists.isEmpty {
                phase = .unavailable("There are no playlists in \(destinationName) to export yet.")
            } else {
                phase = .ready
            }
        } catch {
            phase = .unavailable(OpenShareError.wrap(error) { .destination($0) }.userMessage)
        }
    }

    func toggle(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    func prepare() async {
        let key = prepareKey
        let ids = playlists.map(\.id).filter { selection.contains($0) }
        let format = format.format
        guard !ids.isEmpty else {
            cleanUp()
            return
        }
        isPreparing = true
        defer { if !Task.isCancelled { isPreparing = false } }
        var loaded: [OpenSharePlaylist] = []
        var failures: [OpenShareExportBundle.Failure] = []
        for id in ids {
            if Task.isCancelled { return }
            if let cached = contents[id] {
                loaded.append(cached)
                continue
            }
            do {
                let playlist = try await client.libraryPlaylist(id: id, in: configuration.destination)
                contents[id] = playlist
                loaded.append(playlist)
            } catch {
                let name = playlists.first { $0.id == id }?.name ?? "Playlist"
                failures.append(.init(playlistID: id, playlistName: name, message: OpenShareError.wrap(error) { .exportFailed($0) }.userMessage))
            }
        }
        let storage = configuration.storage
        let playlistsToEncode = loaded
        let outcome = await Task.detached(priority: .userInitiated) { () -> (OpenShareExportBundle, OpenShareMetadataLossReport, [URL]) in
            let bundle = OpenShareExporter.export(playlistsToEncode, format: format)
            let report = OpenShareExporter.lossReport(for: playlistsToEncode, format: format)
            let urls = (try? OpenShareExporter.writeTemporaryFiles(bundle.files, storage: storage)) ?? []
            return (bundle, report, urls)
        }.value
        guard !Task.isCancelled, key == prepareKey else {
            removeShareFiles(outcome.2)
            return
        }
        removeShareFiles(prepared.shareURLs)
        preparedKey = key
        prepared = Prepared(
            documents: outcome.0.files.map(OSExportDocument.init(file:)), shareURLs: outcome.2, report: outcome.1,
            failures: failures + outcome.0.failures, trackCount: loaded.reduce(0) { $0 + $1.tracks.count }
        )
    }

    func exportFinished(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            message = urls.count == 1 ? "Saved 1 file." : "Saved \(urls.count) files."
        case let .failure(error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            errorMessage = OpenShareError.exportFailed(error.localizedDescription).userMessage
        }
    }

    func cleanUp() {
        removeShareFiles(prepared.shareURLs)
        prepared = Prepared()
        preparedKey = nil
        isPreparing = false
    }

    private func removeShareFiles(_ urls: [URL]) {
        if let folder = urls.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
#endif
