#if canImport(SwiftUI)
import Foundation
import OpenShareCore
import SwiftUI

@MainActor
final class OSSyncModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case unavailable(String)
        case ready
    }

    enum Sheet: Identifiable {
        case preview(OpenShareSyncPreview)
        case detail(String)
        case history(String?)
        case addLink

        var id: String {
            switch self {
            case let .preview(preview): return "preview-\(preview.id)"
            case let .detail(id): return "detail-\(id)"
            case let .history(id): return "history-\(id ?? "all")"
            case .addLink: return "add"
            }
        }
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var links: [OpenShareSyncLink] = []
    @Published private(set) var backgroundSyncEnabled = false
    @Published private(set) var activity: [String: OpenShareSyncProgress] = [:]
    @Published private(set) var pendingPreviews: [String: OpenShareSyncPreview] = [:]
    @Published private(set) var isSyncingAll = false
    @Published private(set) var isApplying = false
    @Published var sheet: Sheet?
    @Published var errorMessage: String?
    @Published var notice: String?

    let configuration: OpenShareConfiguration
    let client: OpenShareClient
    private var tasks: [String: Task<Void, Never>] = [:]
    private var syncAllTask: Task<Void, Never>?

    init(configuration: OpenShareConfiguration) {
        self.configuration = configuration
        client = configuration.client
    }

    var destination: any OpenShareDestination { configuration.destination }
    var destinationName: String { destination.identity.displayName }
    var isBusy: Bool { !activity.isEmpty || isSyncingAll || isApplying }

    func providerName(_ id: OpenShareProviderID) -> String {
        client.provider(for: id)?.displayName ?? id.displayName
    }

    func link(_ id: String) -> OpenShareSyncLink? { links.first { $0.id == id } }

    func load() async {
        guard destination.playlistLibrary != nil else {
            phase = .unavailable("\(destinationName) doesn't share its playlists with Open Share, so they can't be synced.")
            return
        }
        await reload()
        phase = .ready
    }

    func reload() async {
        let identity = destination.identity
        links = await client.syncLinks().filter { $0.destination == identity }
        backgroundSyncEnabled = await client.syncSettings().backgroundSyncEnabled
        let ids = Set(links.map(\.id))
        pendingPreviews = pendingPreviews.filter { ids.contains($0.key) }
    }

    func setBackgroundSync(_ enabled: Bool) {
        backgroundSyncEnabled = enabled
        Task {
            do {
                try await client.setSyncSettings(OpenShareSyncSettings(backgroundSyncEnabled: enabled))
            } catch {
                errorMessage = OpenShareError.wrap(error) { .storage($0) }.userMessage
            }
            await reload()
        }
    }

    func setPolicy(_ policy: OpenShareSyncPolicy, for id: String) {
        Task {
            try? await client.setSyncPolicy(policy, forLink: id)
            pendingPreviews[id] = nil
            await reload()
        }
    }

    func setIncludedInBackground(_ included: Bool, for id: String) {
        Task {
            try? await client.setIncludedInBackgroundSync(included, forLink: id)
            await reload()
        }
    }

    func unlink(_ id: String) {
        tasks[id]?.cancel()
        Task {
            do {
                try await client.removeSyncLink(id: id)
            } catch {
                errorMessage = OpenShareError.wrap(error) { .storage($0) }.userMessage
            }
            pendingPreviews[id] = nil
            await reload()
        }
    }

    func sync(_ id: String, presentsPreview: Bool = true) {
        guard tasks[id] == nil else { return }
        tasks[id] = Task {
            await runSync(id, presentsPreview: presentsPreview, reportsErrors: true)
            tasks[id] = nil
        }
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
    }

    func syncAll() {
        guard syncAllTask == nil else { return }
        isSyncingAll = true
        syncAllTask = Task {
            for link in links {
                if Task.isCancelled { break }
                guard tasks[link.id] == nil else { continue }
                await runSync(link.id, presentsPreview: false, reportsErrors: false)
            }
            let waiting = pendingPreviews.count
            let failed = links.filter { $0.lastOutcome?.isFailure == true }.count
            var parts: [String] = []
            if waiting > 0 { parts.append(waiting == 1 ? "1 playlist has changes to review." : "\(waiting) playlists have changes to review.") }
            if failed > 0 { parts.append(failed == 1 ? "1 playlist couldn't be checked." : "\(failed) playlists couldn't be checked.") }
            notice = parts.isEmpty ? nil : parts.joined(separator: " ")
            isSyncingAll = false
            syncAllTask = nil
        }
    }

    func cancelAll() {
        syncAllTask?.cancel()
        for task in tasks.values { task.cancel() }
    }

    private func runSync(_ id: String, presentsPreview: Bool, reportsErrors: Bool) async {
        activity[id] = OpenShareSyncProgress(stage: .readingSource)
        defer { activity[id] = nil }
        do {
            let preview = try await client.previewSync(linkID: id, in: destination, progress: progressHandler(id))
            if preview.plan.isEmpty {
                pendingPreviews[id] = nil
            } else if !preview.plan.hasDestructiveChanges {
                _ = try await client.applySync(preview, in: destination, options: configuration.options, progress: progressHandler(id))
                pendingPreviews[id] = nil
            } else {
                pendingPreviews[id] = preview
                if presentsPreview { sheet = .preview(preview) }
            }
        } catch {
            let mapped = OpenShareError.wrap(error) { .network($0) }
            if reportsErrors, mapped != .cancelled { errorMessage = mapped.userMessage }
        }
        await reload()
    }

    private func progressHandler(_ id: String) -> @Sendable (OpenShareSyncProgress) -> Void {
        { [weak self] progress in
            Task { @MainActor in self?.note(progress, for: id) }
        }
    }

    private func note(_ progress: OpenShareSyncProgress, for id: String) {
        guard activity[id] != nil else { return }
        activity[id] = progress
    }

    func review(_ id: String) {
        if let preview = pendingPreviews[id] {
            sheet = .preview(preview)
        } else {
            sync(id)
        }
    }

    func apply(_ preview: OpenShareSyncPreview, decisions: OpenShareSyncDecisions) async -> Bool {
        let id = preview.link.id
        isApplying = true
        activity[id] = OpenShareSyncProgress(stage: .readingPlaylist)
        defer {
            isApplying = false
            activity[id] = nil
        }
        do {
            let result = try await client.applySync(
                preview, decisions: decisions, in: destination, options: configuration.options, progress: progressHandler(id)
            )
            pendingPreviews[id] = nil
            if let message = result.message { notice = message }
            await reload()
            return true
        } catch {
            let mapped = OpenShareError.wrap(error) { .destination($0) }
            if case .invalidState = mapped { pendingPreviews[id] = nil }
            if mapped != .cancelled { errorMessage = mapped.userMessage }
            await reload()
            return false
        }
    }

    func retryFailed(_ id: String) {
        guard tasks[id] == nil else { return }
        tasks[id] = Task {
            activity[id] = OpenShareSyncProgress(stage: .readingSource)
            do {
                let result = try await client.retryFailedSyncTracks(
                    linkID: id, in: destination, options: configuration.options, progress: progressHandler(id)
                )
                let remaining = result.failedTracks.count
                notice = remaining == 0
                    ? "Every song is now in the playlist."
                    : (remaining == 1 ? "1 song still couldn't be matched." : "\(remaining) songs still couldn't be matched.")
            } catch {
                let mapped = OpenShareError.wrap(error) { .network($0) }
                if mapped != .cancelled { errorMessage = mapped.userMessage }
            }
            activity[id] = nil
            tasks[id] = nil
            await reload()
        }
    }

    func history(linkID: String?) async -> [OpenShareSyncHistoryEntry] {
        let ids = Set(links.map(\.id))
        return await client.syncHistory(linkID: linkID).filter { ids.contains($0.linkID) }
    }

    func clearHistory() async {
        await client.clearSyncHistory()
    }

    func linkablePlaylists() async -> [OpenShareLibraryPlaylist] {
        let linked = Set(links.map(\.destinationPlaylistID))
        return ((try? await client.libraryPlaylists(in: destination)) ?? []).filter { !linked.contains($0.id) }
    }

    func createLink(url: String, playlistID: String, policy: OpenShareSyncPolicy) async -> Bool {
        do {
            _ = try await client.createSyncLink(
                from: url, toPlaylist: playlistID, in: destination, policy: policy, matchingPolicy: configuration.options.matchingPolicy
            )
            await reload()
            return true
        } catch {
            errorMessage = OpenShareError.wrap(error) { .network($0) }.userMessage
            return false
        }
    }
}
#endif
