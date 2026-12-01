import Foundation

public struct OpenShareSyncSourceEntry: Hashable, Sendable, Identifiable {
    public var id: String
    public var key: String
    public var index: Int
    public var track: OpenShareTrack

    public init(id: String, key: String, index: Int, track: OpenShareTrack) {
        self.id = id
        self.key = key
        self.index = index
        self.track = track
    }

    public var snapshotTrack: OpenShareSyncTrack {
        OpenShareSyncTrack(id: id, key: key, title: track.title, artist: track.artistText, durationMs: track.durationMs)
    }
}

public struct OpenShareSyncLocalTrack: Hashable, Sendable {
    public var id: String
    public var title: String
    public var artist: String

    public init(id: String, title: String = "", artist: String = "") {
        self.id = id
        self.title = title
        self.artist = artist
    }
}

public struct OpenShareSyncLocalState: Hashable, Sendable {
    public var name: String?
    public var description: String?
    public var tracks: [OpenShareSyncLocalTrack]

    public init(name: String? = nil, description: String? = nil, tracks: [OpenShareSyncLocalTrack]) {
        self.name = name
        self.description = description
        self.tracks = tracks
    }
}

public struct OpenShareSyncSourceState: Hashable, Sendable {
    public var name: String?
    public var description: String?
    public var artworkURL: URL?
    public var entries: [OpenShareSyncSourceEntry]
    public var isComplete: Bool
    public var incompleteReason: String?
    public var reportedTotalTracks: Int?

    public init(
        name: String? = nil, description: String? = nil, artworkURL: URL? = nil, entries: [OpenShareSyncSourceEntry],
        isComplete: Bool = true, incompleteReason: String? = nil, reportedTotalTracks: Int? = nil
    ) {
        self.name = name
        self.description = description
        self.artworkURL = artworkURL
        self.entries = entries
        self.isComplete = isComplete
        self.incompleteReason = incompleteReason
        self.reportedTotalTracks = reportedTotalTracks
    }

    public init(snapshot: OpenShareSourceSnapshot, provider: OpenShareProviderID) {
        self.init(
            name: snapshot.playlist.title.isEmpty ? nil : snapshot.playlist.title,
            description: OpenSharePlaylistDiff.clean(snapshot.playlist.description),
            artworkURL: snapshot.playlist.artwork?.url,
            entries: OpenSharePlaylistDiff.entries(for: snapshot.playlist.tracks, provider: provider),
            isComplete: snapshot.isComplete, incompleteReason: snapshot.incompleteReason,
            reportedTotalTracks: snapshot.reportedTotalTracks
        )
    }
}

public struct OpenShareSyncPlan: Hashable, Sendable {
    public enum Resolution: String, Codable, Hashable, Sendable, CaseIterable {
        case keepLocal
        case takeSource
    }

    public enum MetadataField: String, Codable, Hashable, Sendable, CaseIterable {
        case name
        case description
        case artwork

        public var title: String {
            switch self {
            case .name: return "Name"
            case .description: return "Description"
            case .artwork: return "Cover"
            }
        }
    }

    public struct Addition: Hashable, Sendable, Identifiable {
        public var id: String
        public var track: OpenShareTrack
        public var sourceIndex: Int
        public var isRetry: Bool
    }

    public struct Removal: Hashable, Sendable, Identifiable {
        public var id: String
        public var track: OpenShareSyncTrack
        public var localIndex: Int
    }

    public struct Move: Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var artist: String
        public var fromIndex: Int
        public var toIndex: Int
    }

    public struct MetadataChange: Hashable, Sendable, Identifiable {
        public var field: MetadataField
        public var oldValue: String?
        public var newValue: String?
        public var id: String { field.rawValue }
    }

    public struct Conflict: Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Hashable, Sendable {
            case removedLocally
            case addedLocally
            case reorderedLocally
            case renamedLocally
            case descriptionEditedLocally
        }

        public var id: String
        public var kind: Kind
        public var title: String
        public var detail: String
        public var keepLocalLabel: String
        public var takeSourceLabel: String
        public var suggested: Resolution?
    }

    public var additions: [Addition]
    public var removals: [Removal]
    public var moves: [Move]
    public var metadata: [MetadataChange]
    public var conflicts: [Conflict]
    public var sourceIsComplete: Bool
    public var incompleteReason: String?
    public var sourceTrackCount: Int
    public var localTrackCount: Int
    public var policy: OpenShareSyncPolicy

    package var base: [OpenShareSyncTrack]
    package var source: OpenShareSyncSourceState
    package var local: OpenShareSyncLocalState
    package var pairedLocalIndex: [String: Int]
    package var localAdditions: [Int]
    package var acknowledgedLocalAdditions: [Int]
    package var localReordered: Bool

    public var isEmpty: Bool {
        additions.isEmpty && removals.isEmpty && effectiveMoves.isEmpty && metadata.isEmpty && conflicts.isEmpty
    }

    public var hasDestructiveChanges: Bool {
        !removals.isEmpty || !effectiveMoves.isEmpty || !metadata.isEmpty || !conflicts.isEmpty
    }

    public var retryCount: Int { additions.filter(\.isRetry).count }

    package var effectiveMoves: [Move] { localReordered ? [] : moves }

    public var summary: OpenShareSyncChangeSummary {
        OpenShareSyncChangeSummary(
            added: additions.count, removed: removals.count, moved: effectiveMoves.count, metadata: metadata.count,
            conflicts: conflicts.count
        )
    }

    public var unresolvedConflicts: [Conflict] { conflicts.filter { $0.suggested == nil } }
}

public struct OpenShareSyncDecisions: Hashable, Sendable {
    public enum Mode: String, Hashable, Sendable {
        case full
        case additionsOnly
        case retryOnly
    }

    public var mode: Mode
    public var resolutions: [String: OpenShareSyncPlan.Resolution]
    public var skippedMetadata: Set<OpenShareSyncPlan.MetadataField>

    public init(
        mode: Mode = .full, resolutions: [String: OpenShareSyncPlan.Resolution] = [:],
        skippedMetadata: Set<OpenShareSyncPlan.MetadataField> = []
    ) {
        self.mode = mode
        self.resolutions = resolutions
        self.skippedMetadata = skippedMetadata
    }

    public static let additionsOnly = OpenShareSyncDecisions(mode: .additionsOnly)
    public static let retryOnly = OpenShareSyncDecisions(mode: .retryOnly)
}

public struct OpenShareSyncComposition: Hashable, Sendable {
    public enum Slot: Hashable, Sendable {
        case existing(localIndex: Int)
        case new(sourceIndex: Int)
    }

    public var slots: [Slot]
    public var removedLocalIndices: [Int]
    public var movedCount: Int
    public var name: String?
    public var description: String?
    public var updatesDescription: Bool
    public var artworkURL: URL?
    public var excludedEntryIDs: Set<String>
    public var keptLocalAdditionIndices: [Int]
    public var usesSourceOrder: Bool

    public var newSourceIndices: [Int] {
        slots.compactMap { if case let .new(index) = $0 { return index } else { return nil } }
    }

    public var changesMetadata: Bool { name != nil || updatesDescription || artworkURL != nil }
}

public enum OpenSharePlaylistDiff {
    public static func entries(for tracks: [OpenShareTrack], provider: OpenShareProviderID) -> [OpenShareSyncSourceEntry] {
        var occurrences: [String: Int] = [:]
        var entries: [OpenShareSyncSourceEntry] = []
        entries.reserveCapacity(tracks.count)
        for (index, track) in tracks.enumerated() {
            let key = OpenShareTrackIdentity.syncKey(for: track, provider: provider)
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            entries.append(OpenShareSyncSourceEntry(id: "\(key)#\(occurrence)", key: key, index: index, track: track))
        }
        return entries
    }

    package static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    public static func plan(
        base: OpenShareSyncSnapshot, baseLocalName: String?, source: OpenShareSyncSourceState, local: OpenShareSyncLocalState,
        policy: OpenShareSyncPolicy, acknowledgedLocalTrackIDs: [String] = [], supportsArtwork: Bool = true,
        supportsDescriptions: Bool = true
    ) -> OpenShareSyncPlan {
        func suggestion(_ mirror: OpenShareSyncPlan.Resolution) -> OpenShareSyncPlan.Resolution? {
            switch policy {
            case .mirrorSource: return mirror
            case .keepLocalAdditions: return .keepLocal
            case .ask: return nil
            }
        }

        var queues: [String: [Int]] = [:]
        for (index, track) in local.tracks.enumerated() { queues[track.id, default: []].append(index) }
        var cursors: [String: Int] = [:]
        var paired: [String: Int] = [:]
        var pairedSequence: [Int] = []
        for entry in base.tracks {
            guard let destinationID = entry.destinationTrackID, !entry.excludedLocally else { continue }
            let cursor = cursors[destinationID, default: 0]
            if let queue = queues[destinationID], cursor < queue.count {
                paired[entry.id] = queue[cursor]
                pairedSequence.append(queue[cursor])
                cursors[destinationID] = cursor + 1
            }
        }
        let pairedIndices = Set(paired.values)
        var acknowledgedBudget: [String: Int] = [:]
        for id in acknowledgedLocalTrackIDs { acknowledgedBudget[id, default: 0] += 1 }
        var localAdditions: [Int] = []
        var acknowledged: [Int] = []
        for index in local.tracks.indices where !pairedIndices.contains(index) {
            let id = local.tracks[index].id
            if let budget = acknowledgedBudget[id], budget > 0 {
                acknowledgedBudget[id] = budget - 1
                acknowledged.append(index)
            } else {
                localAdditions.append(index)
            }
        }
        let localReordered = source.isComplete && zip(pairedSequence, pairedSequence.dropFirst()).contains { $0 > $1 }

        let baseByID = Dictionary(base.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sourceIDs = Set(source.entries.map(\.id))

        var additions: [OpenShareSyncPlan.Addition] = []
        var conflicts: [OpenShareSyncPlan.Conflict] = []
        for entry in source.entries {
            if let known = baseByID[entry.id] {
                if known.excludedLocally { continue }
                if known.destinationTrackID == nil {
                    additions.append(.init(id: entry.id, track: entry.track, sourceIndex: entry.index, isRetry: true))
                } else if paired[entry.id] == nil {
                    conflicts.append(.init(
                        id: "removed:\(entry.id)", kind: .removedLocally, title: entry.track.title,
                        detail: "\(entry.track.artistText.isEmpty ? "This song" : entry.track.artistText) is still in the source playlist, but you removed it here.",
                        keepLocalLabel: "Keep Removed", takeSourceLabel: "Add Back", suggested: suggestion(.takeSource)
                    ))
                }
            } else {
                additions.append(.init(id: entry.id, track: entry.track, sourceIndex: entry.index, isRetry: false))
            }
        }

        var removals: [OpenShareSyncPlan.Removal] = []
        if source.isComplete {
            for entry in base.tracks where !sourceIDs.contains(entry.id) {
                if let localIndex = paired[entry.id] {
                    removals.append(.init(id: entry.id, track: entry, localIndex: localIndex))
                }
            }
        }

        for index in localAdditions {
            let track = local.tracks[index]
            conflicts.append(.init(
                id: "added:\(index):\(track.id)", kind: .addedLocally, title: track.title.isEmpty ? "Song you added" : track.title,
                detail: "\(track.artist.isEmpty ? "This song" : track.artist) isn't in the source playlist. You added it here.",
                keepLocalLabel: "Keep", takeSourceLabel: "Remove", suggested: suggestion(.takeSource)
            ))
        }

        var moves: [OpenShareSyncPlan.Move] = []
        if source.isComplete {
            let sourceIndexByID = Dictionary(source.entries.map { ($0.id, $0.index) }, uniquingKeysWith: { first, _ in first })
            let common = base.tracks.compactMap { entry -> (entry: OpenShareSyncTrack, local: Int, source: Int)? in
                guard let localIndex = paired[entry.id], let sourceIndex = sourceIndexByID[entry.id] else { return nil }
                return (entry, localIndex, sourceIndex)
            }.sorted { $0.local < $1.local }
            let stable = longestIncreasingSubsequence(common.map(\.source))
            let targetRank = Dictionary(
                common.map(\.source).sorted().enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first }
            )
            for (position, item) in common.enumerated() where !stable.contains(position) {
                moves.append(.init(
                    id: item.entry.id, title: item.entry.title, artist: item.entry.artist, fromIndex: position,
                    toIndex: targetRank[item.source] ?? position
                ))
            }
            if localReordered {
                conflicts.append(.init(
                    id: "order", kind: .reorderedLocally, title: "Song Order",
                    detail: moves.isEmpty
                        ? "You rearranged this playlist. The source order hasn't changed."
                        : "You rearranged this playlist, and its order differs from the source.",
                    keepLocalLabel: "Keep My Order", takeSourceLabel: "Use Source Order", suggested: suggestion(.takeSource)
                ))
            }
        }

        var metadata: [OpenShareSyncPlan.MetadataChange] = []
        if let baseName = clean(base.name), let sourceName = clean(source.name), sourceName != baseName {
            let localName = clean(local.name)
            let anchor = clean(baseLocalName) ?? baseName
            if localName != sourceName, localName != anchor || anchor != baseName {
                conflicts.append(.init(
                    id: "name", kind: .renamedLocally, title: "Playlist Name",
                    detail: "The source is now called “\(sourceName)”. Your playlist is called “\(localName ?? "")”.",
                    keepLocalLabel: "Keep Mine", takeSourceLabel: "Use Source Name", suggested: suggestion(.takeSource)
                ))
            } else if localName != sourceName {
                metadata.append(.init(field: .name, oldValue: localName, newValue: sourceName))
            }
        }
        if supportsDescriptions, base.name != nil, clean(source.description) != clean(base.description) {
            let localDescription = clean(local.description)
            if localDescription != clean(source.description), localDescription != clean(base.description) {
                conflicts.append(.init(
                    id: "description", kind: .descriptionEditedLocally, title: "Playlist Description",
                    detail: "The source description changed, and yours is different from the one that was synced.",
                    keepLocalLabel: "Keep Mine", takeSourceLabel: "Use Source Description", suggested: suggestion(.takeSource)
                ))
            } else if localDescription != clean(source.description) {
                metadata.append(.init(field: .description, oldValue: localDescription, newValue: clean(source.description)))
            }
        }
        if supportsArtwork, let previous = base.artworkURL, let current = source.artworkURL, previous != current {
            metadata.append(.init(field: .artwork, oldValue: previous.absoluteString, newValue: current.absoluteString))
        }

        return OpenShareSyncPlan(
            additions: additions, removals: removals, moves: moves, metadata: metadata, conflicts: conflicts,
            sourceIsComplete: source.isComplete, incompleteReason: source.incompleteReason,
            sourceTrackCount: source.entries.count, localTrackCount: local.tracks.count, policy: policy,
            base: base.tracks, source: source, local: local, pairedLocalIndex: paired, localAdditions: localAdditions,
            acknowledgedLocalAdditions: acknowledged, localReordered: localReordered
        )
    }

    public static func compose(_ plan: OpenShareSyncPlan, decisions: OpenShareSyncDecisions = OpenShareSyncDecisions()) throws -> OpenShareSyncComposition {
        let full = decisions.mode == .full
        func resolution(_ id: String) -> OpenShareSyncPlan.Resolution? {
            guard full else { return .keepLocal }
            return decisions.resolutions[id] ?? plan.conflicts.first { $0.id == id }?.suggested
        }
        if full {
            let unresolved = plan.conflicts.filter { resolution($0.id) == nil }.count
            if unresolved > 0 { throw OpenShareError.syncConflictsUnresolved(count: unresolved) }
        }

        let baseByID = Dictionary(plan.base.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let conflictIDs = Set(plan.conflicts.map(\.id))
        let usesSourceOrder = full && plan.sourceIsComplete && (!plan.localReordered || resolution("order") == .takeSource)

        var removedLocal = Set<Int>()
        if full {
            for removal in plan.removals { removedLocal.insert(removal.localIndex) }
        }
        var keptAdditions = plan.acknowledgedLocalAdditions
        for index in plan.localAdditions {
            let id = "added:\(index):\(plan.local.tracks[index].id)"
            if resolution(id) == .takeSource { removedLocal.insert(index) } else { keptAdditions.append(index) }
        }
        keptAdditions.sort()

        var excluded = Set<String>()
        func wantsNew(_ entry: OpenShareSyncSourceEntry) -> Bool {
            guard let known = baseByID[entry.id] else { return decisions.mode != .retryOnly }
            if known.excludedLocally { return false }
            if known.destinationTrackID == nil { return true }
            guard plan.pairedLocalIndex[entry.id] == nil else { return false }
            let id = "removed:\(entry.id)"
            guard full, conflictIDs.contains(id) else { return false }
            if resolution(id) == .takeSource { return true }
            excluded.insert(entry.id)
            return false
        }

        var slots: [OpenShareSyncComposition.Slot] = []
        if usesSourceOrder {
            for entry in plan.source.entries {
                if let localIndex = plan.pairedLocalIndex[entry.id] {
                    slots.append(.existing(localIndex: localIndex))
                } else if wantsNew(entry) {
                    slots.append(.new(sourceIndex: entry.index))
                }
            }
            for index in keptAdditions {
                var anchorPosition: Int?
                var anchorLocal = -1
                for (position, slot) in slots.enumerated() {
                    guard let localIndex = existingIndex(slot), localIndex < index, localIndex > anchorLocal else { continue }
                    anchorLocal = localIndex
                    anchorPosition = position
                }
                slots.insert(.existing(localIndex: index), at: anchorPosition.map { $0 + 1 } ?? 0)
            }
        } else {
            for index in plan.local.tracks.indices where !removedLocal.contains(index) {
                slots.append(.existing(localIndex: index))
            }
            var positionOfEntry: [String: OpenShareSyncComposition.Slot] = [:]
            for (id, localIndex) in plan.pairedLocalIndex where !removedLocal.contains(localIndex) {
                positionOfEntry[id] = .existing(localIndex: localIndex)
            }
            for entry in plan.source.entries where plan.pairedLocalIndex[entry.id] == nil && wantsNew(entry) {
                var insertAt = 0
                var cursor = entry.index - 1
                while cursor >= 0 {
                    let previous = plan.source.entries[cursor]
                    if let slot = positionOfEntry[previous.id], let position = slots.firstIndex(of: slot) {
                        insertAt = position + 1
                        break
                    }
                    cursor -= 1
                }
                if cursor < 0, entry.index > 0 { insertAt = slots.count }
                let slot = OpenShareSyncComposition.Slot.new(sourceIndex: entry.index)
                slots.insert(slot, at: insertAt)
                positionOfEntry[entry.id] = slot
            }
        }

        var name: String?
        var description: String?
        var updatesDescription = false
        var artworkURL: URL?
        if full {
            for change in plan.metadata where !decisions.skippedMetadata.contains(change.field) {
                switch change.field {
                case .name: name = change.newValue
                case .description:
                    description = change.newValue
                    updatesDescription = true
                case .artwork: artworkURL = change.newValue.flatMap(URL.init(string:))
                }
            }
            if conflictIDs.contains("name"), resolution("name") == .takeSource { name = clean(plan.source.name) }
            if conflictIDs.contains("description"), resolution("description") == .takeSource {
                description = clean(plan.source.description)
                updatesDescription = true
            }
        }

        return OpenShareSyncComposition(
            slots: slots, removedLocalIndices: removedLocal.sorted(), movedCount: usesSourceOrder ? plan.moves.count : 0,
            name: name, description: description, updatesDescription: updatesDescription, artworkURL: artworkURL,
            excludedEntryIDs: excluded, keptLocalAdditionIndices: keptAdditions, usesSourceOrder: usesSourceOrder
        )
    }

    private static func existingIndex(_ slot: OpenShareSyncComposition.Slot) -> Int? {
        if case let .existing(localIndex) = slot { return localIndex }
        return nil
    }

    package static func longestIncreasingSubsequence(_ values: [Int]) -> Set<Int> {
        guard !values.isEmpty else { return [] }
        var tails: [Int] = []
        var tailPositions: [Int] = []
        var previous = [Int](repeating: -1, count: values.count)
        for (position, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if tails[middle] < value { low = middle + 1 } else { high = middle }
            }
            if low == tails.count {
                tails.append(value)
                tailPositions.append(position)
            } else {
                tails[low] = value
                tailPositions[low] = position
            }
            previous[position] = low > 0 ? tailPositions[low - 1] : -1
        }
        var result = Set<Int>()
        var cursor = tailPositions[tails.count - 1]
        while cursor >= 0 {
            result.insert(cursor)
            cursor = previous[cursor]
        }
        return result
    }
}
