import Foundation

public extension OpenShareProviderID {
    static let merge = OpenShareProviderID("openshare.merge")
    static let library = OpenShareProviderID("openshare.library")
}

public enum OpenShareMergeOrdering: String, Codable, Hashable, Sendable, CaseIterable {
    case selection
    case title
    case artist

    public var title: String {
        switch self {
        case .selection: return "Original Order"
        case .title: return "Title"
        case .artist: return "Artist"
        }
    }
}

public struct OpenShareMergeSource: Hashable, Sendable, Identifiable {
    public enum Origin: Hashable, Sendable {
        case library(playlistID: String)
        case external(OpenSharePlaylistReference)
    }

    public var id: String
    public var title: String
    public var origin: Origin
    public var artwork: OpenShareArtwork?
    public var tracks: [OpenShareTrack]
    public var catalogTracks: [OpenShareCatalogTrack?]
    public var failures: [Int: OpenShareTrackFailure]
    public var note: String?

    public init(
        id: String, title: String, origin: Origin, artwork: OpenShareArtwork? = nil, tracks: [OpenShareTrack],
        catalogTracks: [OpenShareCatalogTrack?], failures: [Int: OpenShareTrackFailure] = [:], note: String? = nil
    ) {
        self.id = id
        self.title = title
        self.origin = origin
        self.artwork = artwork
        self.tracks = tracks
        self.catalogTracks = catalogTracks
        self.failures = failures
        self.note = note
    }

    public var isExternal: Bool {
        if case .external = origin { return true }
        return false
    }
}

public struct OpenShareMergeEntry: Hashable, Sendable, Identifiable {
    public var id: String
    public var sourceID: String
    public var sourceTitle: String
    public var sourceIndex: Int
    public var trackIndex: Int
    public var track: OpenShareTrack
    public var catalogTrack: OpenShareCatalogTrack?
    public var failure: OpenShareTrackFailure?
}

public struct OpenShareMergeDuplicateGroup: Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: OpenShareTrackComparison.Relation
    public var clusters: [[String]]
    public var reasons: [String]
    public var spansPlaylists: Bool
    public var isCollapsed: Bool
    public var removedEntryIDs: [String]

    public var entryIDs: [String] { clusters.flatMap { $0 } }
}

public struct OpenShareMergeOptions: Hashable, Sendable {
    public var ordering: OpenShareMergeOrdering
    public var removesDuplicatesAcrossPlaylists: Bool
    public var removesDuplicatesWithinPlaylist: Bool
    public var collapsedGroupIDs: Set<String>
    public var expandedGroupIDs: Set<String>

    public init(
        ordering: OpenShareMergeOrdering = .selection, removesDuplicatesAcrossPlaylists: Bool = true,
        removesDuplicatesWithinPlaylist: Bool = false, collapsedGroupIDs: Set<String> = [], expandedGroupIDs: Set<String> = []
    ) {
        self.ordering = ordering
        self.removesDuplicatesAcrossPlaylists = removesDuplicatesAcrossPlaylists
        self.removesDuplicatesWithinPlaylist = removesDuplicatesWithinPlaylist
        self.collapsedGroupIDs = collapsedGroupIDs
        self.expandedGroupIDs = expandedGroupIDs
    }
}

public struct OpenShareMergePlan: Hashable, Sendable {
    public var sources: [OpenShareMergeSource]
    public var options: OpenShareMergeOptions
    public var entries: [OpenShareMergeEntry]
    public var removed: [OpenShareMergeEntry]
    public var unmatched: [OpenShareMergeEntry]
    public var duplicateGroups: [OpenShareMergeDuplicateGroup]
    public var totalTrackCount: Int

    public var notes: [String] { sources.compactMap { source in source.note.map { "\(source.title): \($0)" } } }

    public func entry(_ id: String) -> OpenShareMergeEntry? {
        entries.first { $0.id == id } ?? removed.first { $0.id == id }
    }
}

public struct OpenShareMergeResult: Hashable, Sendable {
    public var playlistID: String
    public var playlistName: String
    public var addedTrackCount: Int
    public var unmatchedTrackCount: Int
    public var removedDuplicateCount: Int
}

public struct OpenShareMergeProgress: Hashable, Sendable {
    public enum Stage: String, Hashable, Sendable {
        case readingPlaylists
        case matching
        case creatingPlaylist
        case addingTracks
        case verifying

        public var label: String {
            switch self {
            case .readingPlaylists: return "Reading playlists"
            case .matching: return "Matching songs"
            case .creatingPlaylist: return "Creating playlist"
            case .addingTracks: return "Adding songs"
            case .verifying: return "Verifying playlist"
            }
        }
    }

    public var stage: Stage
    public var completed: Int
    public var total: Int?
    public var detail: String?

    public init(stage: Stage, completed: Int = 0, total: Int? = nil, detail: String? = nil) {
        self.stage = stage
        self.completed = completed
        self.total = total
        self.detail = detail
    }
}

public enum PlaylistMergeEngine {
    private static let insertBatch = 100

    public static func plan(
        sources: [OpenShareMergeSource], options: OpenShareMergeOptions = OpenShareMergeOptions(),
        policy: OpenShareMatchingPolicy = .default
    ) -> OpenShareMergePlan {
        var all: [OpenShareMergeEntry] = []
        for (sourceIndex, source) in sources.enumerated() {
            for (trackIndex, track) in source.tracks.enumerated() {
                all.append(OpenShareMergeEntry(
                    id: "\(sourceIndex)-\(trackIndex)", sourceID: source.id, sourceTitle: source.title, sourceIndex: sourceIndex,
                    trackIndex: trackIndex, track: track,
                    catalogTrack: trackIndex < source.catalogTracks.count ? source.catalogTracks[trackIndex] : nil,
                    failure: source.failures[trackIndex]
                ))
            }
        }
        let matched = all.filter { $0.catalogTrack != nil }
        let unmatched = all.filter { $0.catalogTrack == nil }

        struct Cluster {
            var members: [Int]
            var reasons: [String]
        }
        var clusters: [Cluster] = []
        var clusterOfCatalogID: [String: Int] = [:]
        var bucketClusters: [String: [Int]] = [:]
        for (position, entry) in matched.enumerated() {
            let catalogID = entry.catalogTrack?.id ?? ""
            let bucket = OpenShareTrackIdentity.titleKey(for: entry.track)
            if let index = clusterOfCatalogID[catalogID] {
                clusters[index].members.append(position)
                if !clusters[index].reasons.contains("Same catalog song") { clusters[index].reasons.insert("Same catalog song", at: 0) }
                continue
            }
            var joined: Int?
            for index in bucketClusters[bucket] ?? [] {
                var reasons: [String] = []
                let agrees = clusters[index].members.allSatisfy { member in
                    let comparison = OpenShareTrackIdentity.compare(matched[member].track, entry.track, policy: policy)
                    if reasons.isEmpty { reasons = comparison.reasons }
                    return comparison.relation == .sameRecording
                }
                if agrees {
                    joined = index
                    for reason in reasons where !clusters[index].reasons.contains(reason) { clusters[index].reasons.append(reason) }
                    break
                }
            }
            if let joined {
                clusters[joined].members.append(position)
                clusterOfCatalogID[catalogID] = joined
            } else {
                clusters.append(Cluster(members: [position], reasons: []))
                clusterOfCatalogID[catalogID] = clusters.count - 1
                bucketClusters[bucket, default: []].append(clusters.count - 1)
            }
        }

        var removedPositions = Set<Int>()
        var groups: [OpenShareMergeDuplicateGroup] = []
        for cluster in clusters where cluster.members.count > 1 {
            let first = matched[cluster.members[0]]
            let id = "\(OpenShareTrackComparison.Relation.sameRecording.rawValue):\(first.id)"
            let spans = Set(cluster.members.map { matched[$0].sourceIndex }).count > 1
            var dropped: [Int] = []
            if !options.expandedGroupIDs.contains(id) {
                for (offset, position) in cluster.members.enumerated() where offset > 0 {
                    let entry = matched[position]
                    let earlier = cluster.members[..<offset].map { matched[$0] }
                    let acrossHit = options.removesDuplicatesAcrossPlaylists && earlier.contains { $0.sourceIndex != entry.sourceIndex }
                    let withinHit = options.removesDuplicatesWithinPlaylist && earlier.contains { $0.sourceIndex == entry.sourceIndex }
                    if acrossHit || withinHit { dropped.append(position) }
                }
            }
            removedPositions.formUnion(dropped)
            groups.append(OpenShareMergeDuplicateGroup(
                id: id, kind: .sameRecording, clusters: [cluster.members.map { matched[$0].id }],
                reasons: cluster.reasons.isEmpty ? ["Title, artist and duration match"] : cluster.reasons, spansPlaylists: spans,
                isCollapsed: !dropped.isEmpty, removedEntryIDs: dropped.map { matched[$0].id }
            ))
        }

        for indices in bucketClusters.values.sorted(by: { ($0.first ?? 0) < ($1.first ?? 0) }) where indices.count > 1 {
            var parent = Array(indices.indices)
            func find(_ value: Int) -> Int {
                var value = value
                while parent[value] != value { value = parent[value] }
                return value
            }
            var kinds: [Int: OpenShareTrackComparison.Relation] = [:]
            var reasons: [Int: [String]] = [:]
            var edges: [(Int, Int, OpenShareTrackComparison)] = []
            for left in indices.indices {
                for right in indices.indices where right > left {
                    var comparison = OpenShareTrackComparison(relation: .different)
                    for first in clusters[indices[left]].members where comparison.relation != .versionVariant {
                        for second in clusters[indices[right]].members {
                            let pair = OpenShareTrackIdentity.compare(matched[first].track, matched[second].track, policy: policy)
                            if pair.relation == .versionVariant {
                                comparison = pair
                                break
                            }
                            if pair.relation != .different, comparison.relation == .different {
                                comparison = OpenShareTrackComparison(relation: .unverified, evidence: pair.evidence, reasons: pair.reasons)
                            }
                        }
                    }
                    guard comparison.relation == .versionVariant || comparison.relation == .unverified else { continue }
                    edges.append((left, right, comparison))
                    let a = find(left), b = find(right)
                    if a != b { parent[max(a, b)] = min(a, b) }
                }
            }
            for (left, _, comparison) in edges {
                let root = find(left)
                if comparison.relation == .versionVariant || kinds[root] == nil { kinds[root] = comparison.relation }
                let relevant = comparison.reasons.filter { $0.localizedCaseInsensitiveContains("differ") || $0.contains("could not be verified") }
                for reason in relevant where !(reasons[root] ?? []).contains(reason) { reasons[root, default: []].append(reason) }
            }
            for (root, kind) in kinds.sorted(by: { $0.key < $1.key }) {
                let members = indices.indices.filter { find($0) == root }.map { clusters[indices[$0]].members }
                guard members.count > 1, let firstPosition = members.first?.first else { continue }
                let id = "\(kind.rawValue):\(matched[firstPosition].id)"
                let collapsed = options.collapsedGroupIDs.contains(id)
                let dropped = collapsed ? members.dropFirst().flatMap { $0 } : []
                removedPositions.formUnion(dropped)
                groups.append(OpenShareMergeDuplicateGroup(
                    id: id, kind: kind, clusters: members.map { $0.map { matched[$0].id } },
                    reasons: reasons[root] ?? [], spansPlaylists: Set(members.flatMap { $0 }.map { matched[$0].sourceIndex }).count > 1,
                    isCollapsed: collapsed, removedEntryIDs: dropped.map { matched[$0].id }
                ))
            }
        }

        var kept = matched.enumerated().filter { !removedPositions.contains($0.offset) }.map(\.element)
        switch options.ordering {
        case .selection:
            break
        case .title:
            kept = kept.enumerated().sorted { lhs, rhs in
                let order = lhs.element.track.title.localizedStandardCompare(rhs.element.track.title)
                return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
            }.map(\.element)
        case .artist:
            kept = kept.enumerated().sorted { lhs, rhs in
                var order = lhs.element.track.artistText.localizedStandardCompare(rhs.element.track.artistText)
                if order == .orderedSame { order = lhs.element.track.title.localizedStandardCompare(rhs.element.track.title) }
                return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
            }.map(\.element)
        }
        return OpenShareMergePlan(
            sources: sources, options: options, entries: kept,
            removed: matched.enumerated().filter { removedPositions.contains($0.offset) }.map(\.element), unmatched: unmatched,
            duplicateGroups: groups.sorted { ($0.kind == .sameRecording ? 0 : 1, $0.id) < ($1.kind == .sameRecording ? 0 : 1, $1.id) },
            totalTrackCount: all.count
        )
    }

    public static func librarySource(playlistID: String, destination: any OpenShareDestination) async throws -> OpenShareMergeSource {
        let library = try destination.requirePlaylistLibrary()
        let contents = try await library.libraryPlaylist(id: playlistID)
        guard contents.catalogTracks.count == contents.playlist.tracks.count else {
            throw OpenShareError.destination("\(library.identity.displayName) returned an inconsistent playlist.")
        }
        return OpenShareMergeSource(
            id: "library:\(playlistID)", title: contents.playlist.title, origin: .library(playlistID: playlistID),
            artwork: contents.playlist.artwork, tracks: contents.playlist.tracks, catalogTracks: contents.catalogTracks
        )
    }

    package static func externalSource(
        reference: OpenSharePlaylistReference, registry: OpenShareProviderRegistry, destination: any OpenShareDestination,
        policy: OpenShareMatchingPolicy, maxConcurrentSearches: Int, limiter: OpenShareSearchLimiter,
        progress: (@Sendable (OpenShareMergeProgress) -> Void)? = nil
    ) async throws -> OpenShareMergeSource {
        progress?(OpenShareMergeProgress(stage: .readingPlaylists))
        let snapshot = try await OpenShareSourceLoader(registry: registry).load(reference) { retrieval in
            progress?(OpenShareMergeProgress(stage: .readingPlaylists, completed: retrieval.loadedTracks, total: retrieval.totalTracks))
        }
        let tracks = snapshot.playlist.tracks
        let title = snapshot.playlist.title
        progress?(OpenShareMergeProgress(stage: .matching, completed: 0, total: tracks.count, detail: title))
        let results = try await OpenShareBulkMatcher.match(
            tracks, in: destination, policy: policy, maxConcurrentSearches: maxConcurrentSearches, limiter: limiter
        ) { completed, total in
            progress?(OpenShareMergeProgress(stage: .matching, completed: completed, total: total, detail: title))
        }
        var catalog: [OpenShareCatalogTrack?] = []
        var failures: [Int: OpenShareTrackFailure] = [:]
        for (index, result) in results.enumerated() {
            if case let .success(match) = result, let accepted = match.accepted {
                catalog.append(accepted.track)
            } else {
                catalog.append(nil)
                failures[index] = OpenShareBulkMatcher.failure(for: result) ?? OpenShareTrackFailure(reason: .notFound)
            }
        }
        return OpenShareMergeSource(
            id: "external:\(reference.provider.rawValue):\(reference.id)", title: title, origin: .external(reference),
            artwork: snapshot.playlist.artwork, tracks: tracks, catalogTracks: catalog, failures: failures,
            note: snapshot.incompleteReason
        )
    }

    public static func save(
        _ plan: OpenShareMergePlan, name: String, description: String? = nil, artwork: OpenSharePlaylistArtwork? = nil,
        to destination: any OpenShareDestination, progress: (@Sendable (OpenShareMergeProgress) -> Void)? = nil
    ) async throws -> OpenShareMergeResult {
        var tracks = plan.entries.compactMap(\.catalogTrack)
        if !destination.capabilities.contains(.duplicateTracks) {
            var seen = Set<String>()
            tracks = tracks.filter { seen.insert($0.id).inserted }
        }
        guard !tracks.isEmpty else { throw OpenShareError.nothingToMerge }
        guard let base = TransferEngine.cleanName(name) else {
            throw OpenShareError.mergeFailed("Give the merged playlist a name.")
        }
        progress?(OpenShareMergeProgress(stage: .creatingPlaylist))
        let created: OpenShareDestinationPlaylist
        do {
            let existing = try await destination.playlists()
            let resolved = try TransferEngine.resolveName(base, existing: existing.map(\.name), policy: .uniqueName)
            try Task.checkCancellation()
            created = try await destination.createPlaylist(OpenSharePlaylistCreationRequest(
                transferID: UUID().uuidString, name: resolved,
                description: destination.capabilities.contains(.playlistDescriptions) ? OpenSharePlaylistDiff.clean(description) : nil,
                artwork: destination.capabilities.contains(.playlistArtwork) ? artwork : nil,
                source: OpenShareSource(provider: .merge)
            ))
        } catch {
            if error is CancellationError { throw OpenShareError.cancelled }
            throw OpenShareError.mergeFailed(OpenShareError.wrap(error) { .destination($0) }.userMessage)
        }
        do {
            var inserted = 0
            while inserted < tracks.count {
                try Task.checkCancellation()
                let batch = Array(tracks[inserted..<min(tracks.count, inserted + insertBatch)])
                try await destination.insert(batch, at: inserted, intoPlaylist: created.id)
                inserted += batch.count
                progress?(OpenShareMergeProgress(stage: .addingTracks, completed: inserted, total: tracks.count))
            }
            progress?(OpenShareMergeProgress(stage: .verifying))
            let actual = try await destination.trackIDs(inPlaylist: created.id)
            guard actual == tracks.map(\.id) else {
                throw OpenShareError.destination("\(destination.identity.displayName) didn't keep every song in the playlist.")
            }
            try await destination.commit(playlistID: created.id)
        } catch {
            if destination.capabilities.contains(.rollback) { try? await destination.deletePlaylist(id: created.id) }
            if error is CancellationError || Task.isCancelled { throw OpenShareError.cancelled }
            throw OpenShareError.mergeFailed(OpenShareError.wrap(error) { .destination($0) }.userMessage)
        }
        return OpenShareMergeResult(
            playlistID: created.id, playlistName: created.name, addedTrackCount: tracks.count,
            unmatchedTrackCount: plan.unmatched.count, removedDuplicateCount: plan.removed.count
        )
    }
}
