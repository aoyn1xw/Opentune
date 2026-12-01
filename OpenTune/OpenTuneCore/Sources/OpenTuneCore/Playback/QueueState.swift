import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off, all, one

    public var next: RepeatMode { self == .off ? .all : self == .all ? .one : .off }
}

public struct QueueState: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public let id: Int
        public var song: Song
        public var isManual: Bool

        public init(id: Int, song: Song, isManual: Bool) {
            self.id = id
            self.song = song
            self.isManual = isManual
        }
    }

    public private(set) var entries: [Entry]
    public private(set) var index: Int
    public private(set) var isShuffled: Bool
    public private(set) var originalOrder: [Int]
    private var nextId: Int

    public init() {
        entries = []
        index = 0
        isShuffled = false
        originalOrder = []
        nextId = 0
    }

    public init(songs: [Song], start: Int = 0) {
        self.init()
        replace(songs, start: start)
    }

    public init(songs: [Song], index: Int, shuffled: Bool, originalOrder: [Song]? = nil, manualIds: Set<String> = []) {
        self.init()
        entries = songs.map { song in
            defer { nextId += 1 }
            return Entry(id: nextId, song: song, isManual: manualIds.contains(song.videoId))
        }
        self.index = songs.indices.contains(index) ? index : 0
        guard shuffled, !entries.isEmpty else { return }
        isShuffled = true
        var pool = entries
        var order: [Int] = []
        for song in originalOrder ?? [] {
            if let at = pool.firstIndex(where: { $0.song.videoId == song.videoId }) {
                order.append(pool.remove(at: at).id)
            }
        }
        order.append(contentsOf: pool.map(\.id))
        self.originalOrder = order
    }

    public var songs: [Song] { entries.map(\.song) }
    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var current: Song? { entries.indices.contains(index) ? entries[index].song : nil }
    public var currentEntry: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    public var upNext: ArraySlice<Song> {
        entries.indices.contains(index + 1) ? ArraySlice(entries[(index + 1)...].map(\.song)) : []
    }
    public var manualIds: Set<String> { Set(entries.filter(\.isManual).map(\.song.videoId)) }
    public var originalSongs: [Song]? {
        guard isShuffled else { return nil }
        let byId = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.song) })
        return originalOrder.compactMap { byId[$0] }
    }

    public func isManual(_ song: Song) -> Bool {
        entries.contains { $0.isManual && $0.song.videoId == song.videoId }
    }

    public func nextIndex(repeatMode: RepeatMode) -> Int? {
        guard !entries.isEmpty else { return nil }
        if index + 1 < entries.count { return index + 1 }
        return repeatMode == .all ? 0 : nil
    }

    public mutating func replace(_ songs: [Song], start: Int = 0) {
        entries = songs.map { makeEntry($0, manual: false) }
        index = songs.indices.contains(start) ? start : 0
        isShuffled = false
        originalOrder = []
    }

    @discardableResult
    public mutating func updateSongs(_ updated: [Song]) -> Bool {
        let byId = Dictionary(updated.map { ($0.videoId, $0) }, uniquingKeysWith: { _, last in last })
        var changed = false
        for i in entries.indices {
            if let fresh = byId[entries[i].song.videoId], fresh != entries[i].song {
                entries[i].song = fresh
                changed = true
            }
        }
        return changed
    }

    public mutating func playNext(_ song: Song) {
        guard let playing = currentEntry else {
            replace([song])
            return
        }
        removeEntries { $0.id != playing.id && $0.song.videoId == song.videoId }
        let entry = makeEntry(song, manual: true)
        entries.insert(entry, at: index + 1)
        if isShuffled {
            let at = originalOrder.firstIndex(of: playing.id).map { $0 + 1 } ?? originalOrder.count
            originalOrder.insert(entry.id, at: at)
        }
    }

    public mutating func append(_ song: Song) {
        guard !entries.isEmpty else {
            replace([song])
            return
        }
        let entry = makeEntry(song, manual: true)
        entries.append(entry)
        if isShuffled { originalOrder.append(entry.id) }
    }

    @discardableResult
    public mutating func appendAutoplay(_ songs: [Song]) -> Int {
        var known = Set(entries.map(\.song.videoId))
        var added = 0
        for song in songs where !known.contains(song.videoId) {
            known.insert(song.videoId)
            let entry = makeEntry(song, manual: false)
            entries.append(entry)
            if isShuffled { originalOrder.append(entry.id) }
            added += 1
        }
        return added
    }

    @discardableResult
    public mutating func jump(to i: Int) -> Bool {
        guard entries.indices.contains(i) else { return false }
        index = i
        return true
    }

    public mutating func removeUpcoming(at offsets: IndexSet) {
        let base = index + 1
        let ids = Set(offsets.compactMap { offset -> Int? in
            let absolute = base + offset
            return offset >= 0 && entries.indices.contains(absolute) ? entries[absolute].id : nil
        })
        guard !ids.isEmpty else { return }
        removeEntries { ids.contains($0.id) }
    }

    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        let base = index + 1
        guard base < entries.count else { return }
        var tail = Array(entries[base...])
        let valid = source.filter { tail.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let dest = min(max(0, destination), tail.count)
        let moving = valid.map { tail[$0] }
        let before = valid.filter { $0 < dest }.count
        for offset in valid.sorted(by: >) { tail.remove(at: offset) }
        tail.insert(contentsOf: moving, at: dest - before)
        entries.replaceSubrange(base..., with: tail)
    }

    public mutating func clearUpcoming() {
        guard index + 1 < entries.count else { return }
        let ids = Set(entries[(index + 1)...].map(\.id))
        removeEntries { ids.contains($0.id) }
    }

    @discardableResult
    public mutating func advance(repeatMode: RepeatMode) -> Bool {
        guard let next = nextIndex(repeatMode: repeatMode) else { return false }
        index = next
        return true
    }

    @discardableResult
    public mutating func retreat() -> Bool {
        guard index > 0, !entries.isEmpty else { return false }
        index -= 1
        return true
    }

    public mutating func toggleShuffle() {
        var rng = SystemRandomNumberGenerator()
        toggleShuffle(using: &rng)
    }

    public mutating func toggleShuffle<G: RandomNumberGenerator>(using rng: inout G) {
        guard let playing = currentEntry else { return }
        if isShuffled {
            let byId = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
            var restored = originalOrder.compactMap { byId[$0] }
            let restoredIds = Set(restored.map(\.id))
            restored.append(contentsOf: entries.filter { !restoredIds.contains($0.id) })
            entries = restored
            index = entries.firstIndex { $0.id == playing.id } ?? 0
            isShuffled = false
            originalOrder = []
        } else {
            originalOrder = entries.map(\.id)
            let upcomingManual = entries.indices
                .filter { $0 > index && entries[$0].isManual }
                .map { entries[$0] }
            let manualIds = Set(upcomingManual.map(\.id))
            var rest = entries.filter { $0.id != playing.id && !manualIds.contains($0.id) }
            rest.shuffle(using: &rng)
            entries = [playing] + upcomingManual + rest
            index = 0
            isShuffled = true
        }
    }

    public mutating func shuffleUpcoming(ordered songs: [Song]) {
        guard let playing = currentEntry else { return }
        if !isShuffled { originalOrder = entries.map(\.id) }
        let upcomingManual = entries.indices
            .filter { $0 > index && entries[$0].isManual }
            .map { entries[$0] }
        let manualIds = Set(upcomingManual.map(\.id))
        var pool = entries.filter { $0.id != playing.id && !manualIds.contains($0.id) }
        var rest: [Entry] = []
        rest.reserveCapacity(pool.count)
        for song in songs {
            guard let at = pool.firstIndex(where: { $0.song.videoId == song.videoId }) else { continue }
            rest.append(pool.remove(at: at))
        }
        rest.append(contentsOf: pool)
        entries = [playing] + upcomingManual + rest
        index = 0
        isShuffled = true
    }

    private enum CodingKeys: String, CodingKey {
        case entries, index, isShuffled, originalOrder, nextId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try c.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        if Set(decoded.map(\.id)).count == decoded.count {
            entries = decoded
        } else {
            entries = decoded.enumerated().map { Entry(id: $0.offset, song: $0.element.song, isManual: $0.element.isManual) }
        }
        let savedIndex = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        index = entries.indices.contains(savedIndex) ? savedIndex : 0
        let shuffled = try c.decodeIfPresent(Bool.self, forKey: .isShuffled) ?? false
        let known = Set(entries.map(\.id))
        if shuffled, !entries.isEmpty {
            var order = (try c.decodeIfPresent([Int].self, forKey: .originalOrder) ?? []).filter { known.contains($0) }
            var seen = Set<Int>()
            order = order.filter { seen.insert($0).inserted }
            order.append(contentsOf: entries.map(\.id).filter { !seen.contains($0) })
            isShuffled = true
            originalOrder = order
        } else {
            isShuffled = false
            originalOrder = []
        }
        let savedNext = try c.decodeIfPresent(Int.self, forKey: .nextId) ?? 0
        nextId = max(savedNext, (entries.map(\.id).max() ?? -1) + 1)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entries, forKey: .entries)
        try c.encode(index, forKey: .index)
        try c.encode(isShuffled, forKey: .isShuffled)
        try c.encode(originalOrder, forKey: .originalOrder)
        try c.encode(nextId, forKey: .nextId)
    }

    private mutating func makeEntry(_ song: Song, manual: Bool) -> Entry {
        defer { nextId += 1 }
        return Entry(id: nextId, song: song, isManual: manual)
    }

    private mutating func removeEntries(where shouldRemove: (Entry) -> Bool) {
        let playingId = currentEntry?.id
        let removedIds = Set(entries.filter(shouldRemove).map(\.id))
        guard !removedIds.isEmpty else { return }
        let removedBefore = entries[..<min(index, entries.count)].filter { removedIds.contains($0.id) }.count
        entries.removeAll { removedIds.contains($0.id) }
        if isShuffled { originalOrder.removeAll { removedIds.contains($0) } }
        if let playingId, let at = entries.firstIndex(where: { $0.id == playingId }) {
            index = at
        } else {
            index = max(0, min(index - removedBefore, entries.count - 1))
        }
        if entries.isEmpty {
            index = 0
            isShuffled = false
            originalOrder = []
        }
    }
}
