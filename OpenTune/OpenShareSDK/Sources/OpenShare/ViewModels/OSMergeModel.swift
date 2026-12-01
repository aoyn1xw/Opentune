#if canImport(SwiftUI)
import Foundation
import OpenShareCore
import SwiftUI

@MainActor
final class OSMergeModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case unavailable(String)
        case selecting
        case preparing
        case preview
        case saving
        case finished(OpenShareMergeResult)
    }

    struct ExternalLink: Identifiable, Equatable {
        let id = UUID()
        var url: String
        var providerName: String
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var playlists: [OpenShareLibraryPlaylist] = []
    private enum Selection: Equatable {
        case local(String)
        case external(ExternalLink)
    }

    @Published private var selection: [Selection] = []
    var links: [ExternalLink] {
        selection.compactMap { if case let .external(link) = $0 { link } else { nil } }
    }
    @Published var linkText = ""
    @Published private(set) var progress: OpenShareMergeProgress?
    @Published private(set) var plan: OpenShareMergePlan?
    @Published var name = ""
    @Published private(set) var artworkData: Data?
    @Published var errorMessage: String?

    let configuration: OpenShareConfiguration
    let client: OpenShareClient
    private var sources: [OpenShareMergeSource] = []
    private var options = OpenShareMergeOptions()
    private var work: Task<Void, Never>?
    @Published private(set) var isReplanning = false
    private var planTask: Task<Void, Never>?

    init(configuration: OpenShareConfiguration) {
        self.configuration = configuration
        client = configuration.client
    }

    var destination: any OpenShareDestination { configuration.destination }
    var destinationName: String { destination.identity.displayName }
    var sourceCount: Int { selection.count }
    var canPreview: Bool { sourceCount >= 2 && sourceCount <= OpenShareLimits.maxMergeSources }
    var supportsArtwork: Bool {
        configuration.capabilities.contains(.customArtwork) && destination.capabilities.contains(.playlistArtwork)
    }

    var ordering: OpenShareMergeOrdering { options.ordering }
    var removesAcross: Bool { options.removesDuplicatesAcrossPlaylists }
    var removesWithin: Bool { options.removesDuplicatesWithinPlaylist }

    func load() async {
        guard phase == .loading else { return }
        do {
            playlists = try await client.libraryPlaylists(in: destination)
            phase = .selecting
        } catch {
            phase = .unavailable(OpenShareError.wrap(error) { .destination($0) }.userMessage)
        }
    }

    func order(of id: String) -> Int? {
        selection.firstIndex(of: .local(id)).map { $0 + 1 }
    }

    func toggle(_ id: String) {
        if let index = selection.firstIndex(of: .local(id)) {
            selection.remove(at: index)
        } else if sourceCount < OpenShareLimits.maxMergeSources {
            selection.append(.local(id))
        }
    }

    var linkProblem: String? {
        switch client.detect(linkText) {
        case .empty, .playlist, .shortLink: return nil
        case let .invalid(error): return error.userMessage
        }
    }

    var canAddLink: Bool {
        guard sourceCount < OpenShareLimits.maxMergeSources else { return false }
        switch client.detect(linkText) {
        case .playlist, .shortLink: return true
        case .empty, .invalid: return false
        }
    }

    func addLink() {
        let text = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAddLink, !links.contains(where: { $0.url == text }) else { return }
        let provider = client.detectProvider(text)
        selection.append(.external(ExternalLink(url: text, providerName: provider.map { client.provider(for: $0)?.displayName ?? $0.displayName } ?? "Link")))
        linkText = ""
    }

    func removeLinks(at offsets: IndexSet) {
        let removed = offsets.map { links[$0].id }
        for id in removed { removeLink(id) }
    }

    func removeLink(_ id: UUID) {
        selection.removeAll { item in
            if case let .external(link) = item { return link.id == id }
            return false
        }
    }

    func preparePreview() {
        guard canPreview, work == nil else { return }
        phase = .preparing
        progress = OpenShareMergeProgress(stage: .readingPlaylists)
        let selected = selection
        work = Task {
            defer { work = nil }
            do {
                var loaded: [OpenShareMergeSource] = []
                for item in selected {
                    try Task.checkCancellation()
                    switch item {
                    case let .local(id):
                        loaded.append(try await client.mergeSource(libraryPlaylistID: id, in: destination))
                    case let .external(link):
                        loaded.append(try await client.mergeSource(
                            from: link.url, matchingIn: destination, options: configuration.options, progress: progressHandler()
                        ))
                    }
                }
                sources = loaded
                options = OpenShareMergeOptions()
                let computed = await compute()
                try Task.checkCancellation()
                plan = computed
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    name = loaded.prefix(2).map(\.title).joined(separator: " + ") + (loaded.count > 2 ? " + \(loaded.count - 2) More" : "")
                }
                progress = nil
                phase = .preview
            } catch {
                progress = nil
                phase = .selecting
                let mapped = OpenShareError.wrap(error) { .network($0) }
                if mapped != .cancelled, !Task.isCancelled { errorMessage = mapped.userMessage }
            }
        }
    }

    private func progressHandler() -> @Sendable (OpenShareMergeProgress) -> Void {
        { [weak self] update in
            Task { @MainActor in self?.note(update) }
        }
    }

    private func note(_ update: OpenShareMergeProgress) {
        guard phase == .preparing || phase == .saving else { return }
        progress = update
    }

    private func compute() async -> OpenShareMergePlan {
        let sources = sources
        let options = options
        let policy = configuration.options.matchingPolicy
        return await Task.detached(priority: .userInitiated) {
            PlaylistMergeEngine.plan(sources: sources, options: options, policy: policy)
        }.value
    }

    private func replan() {
        planTask?.cancel()
        isReplanning = true
        planTask = Task {
            let computed = await compute()
            guard !Task.isCancelled else { return }
            plan = computed
            isReplanning = false
        }
    }

    func setOrdering(_ ordering: OpenShareMergeOrdering) {
        options.ordering = ordering
        objectWillChange.send()
        replan()
    }

    func setRemovesAcross(_ value: Bool) {
        options.removesDuplicatesAcrossPlaylists = value
        objectWillChange.send()
        replan()
    }

    func setRemovesWithin(_ value: Bool) {
        options.removesDuplicatesWithinPlaylist = value
        objectWillChange.send()
        replan()
    }

    func setCollapsed(_ collapsed: Bool, group: OpenShareMergeDuplicateGroup) {
        if group.kind == .sameRecording {
            if collapsed { options.expandedGroupIDs.remove(group.id) } else { options.expandedGroupIDs.insert(group.id) }
        } else {
            if collapsed { options.collapsedGroupIDs.insert(group.id) } else { options.collapsedGroupIDs.remove(group.id) }
        }
        replan()
    }

    func setArtwork(_ data: Data?) {
        artworkData = data
    }

    func backToSelection() {
        work?.cancel()
        planTask?.cancel()
        isReplanning = false
        plan = nil
        sources = []
        progress = nil
        phase = .selecting
    }

    func cancelWork() {
        work?.cancel()
    }

    func save() {
        guard !isReplanning, let plan, work == nil, !plan.entries.isEmpty else { return }
        phase = .saving
        progress = OpenShareMergeProgress(stage: .creatingPlaylist)
        let artwork = supportsArtwork ? artworkData : nil
        let playlistName = name
        work = Task {
            defer { work = nil }
            do {
                let result = try await client.saveMerge(
                    plan, name: playlistName, artworkData: artwork, to: destination, progress: progressHandler()
                )
                progress = nil
                phase = .finished(result)
            } catch {
                progress = nil
                phase = .preview
                let mapped = OpenShareError.wrap(error) { .destination($0) }
                if mapped != .cancelled { errorMessage = mapped.userMessage }
            }
        }
    }

    func startOver() {
        selection = []
        name = ""
        artworkData = nil
        isReplanning = false
        plan = nil
        sources = []
        phase = .loading
        Task { await load() }
    }
}
#endif
