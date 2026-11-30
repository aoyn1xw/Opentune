import Foundation

/** What happens at the end of the queue, or of the song. */
public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off, all, one

    /** The mode the repeat button cycles to: off → all → one → off. */
    public var next: RepeatMode { self == .off ? .all : self == .all ? .one : .off }
}

/**
 * The play queue as a plain value: the songs in play order, which one is
 * playing, whether the order is shuffled (and the order to go back to), and
 * which songs the listener queued by hand rather than autoplay/radio adding
 * them.
 *
 * Every song in the queue is an `Entry` with its own id, so the same song can
 * appear twice and each occurrence keeps its own place in the unshuffled
 * order and its own manual flag.
 *
 * All operations keep `index` valid: it is 0 when the queue is empty and
 * always inside `entries.indices` otherwise.
 */
public struct QueueState: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public let id: Int
        public var song: Song
        /** Added by the listener (play next / add to queue), not by autoplay or radio. */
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
    /** While shuffled: entry ids in the order to restore. Empty when not shuffled. */
    public private(set) var originalOrder: [Int]
    private var nextId: Int

    public init() {
        entries = []
        index = 0
        isShuffled = false
        originalOrder = []
        nextId = 0
    }

    /** A queue of [songs] playing [start], nothing hand-queued, not shuffled. */
    public init(songs: [Song], start: Int = 0) {
        self.init()
        replace(songs, start: start)
    }

    /**
     * Rebuilds a queue from its saved parts. `manualIds` marks songs by video id;
     * `originalOrder`, when given with `shuffled`, is the unshuffled song order
     * (matched to entries by video id, occurrence by occurrence).
     */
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
        // Anything the saved original order didn't know about keeps its play position at the end.
        order.append(contentsOf: pool.map(\.id))
        self.originalOrder = order
    }

    // MARK: Reading

    public var songs: [Song] { entries.map(\.song) }
    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var current: Song? { entries.indices.contains(index) ? entries[index].song : nil }
    public var currentEntry: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    public var upNext: ArraySlice<Song> {
        entries.indices.contains(index + 1) ? ArraySlice(entries[(index + 1)...].map(\.song)) : []
    }
    /** Video ids of every hand-queued song. */
    public var manualIds: Set<String> { Set(entries.filter(\.isManual).map(\.song.videoId)) }
    /** The unshuffled order as songs, while shuffled; nil otherwise. */
    public var originalSongs: [Song]? {
        guard isShuffled else { return nil }
        let byId = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.song) })
        return originalOrder.compactMap { byId[$0] }
    }

    public func isManual(_ song: Song) -> Bool {
        entries.contains { $0.isManual && $0.song.videoId == song.videoId }
    }

    /** Where playback goes after the current song, honouring repeat-all wrap-around; nil at the end. */
    public func nextIndex(repeatMode: RepeatMode) -> Int? {
        guard !entries.isEmpty else { return nil }
        if index + 1 < entries.count { return index + 1 }
        return repeatMode == .all ? 0 : nil
    }

    // MARK: Changing

    /** A fresh queue: [songs] from [start]; out-of-range starts clamp to the first song. */
    public mutating func replace(_ songs: [Song], start: Int = 0) {
        entries = songs.map { makeEntry($0, manual: false) }
        index = songs.indices.contains(start) ? start : 0
        isShuffled = false
        originalOrder = []
    }

    /**
     * Swaps in fresh metadata (e.g. an edited imported track) for every queued
     * copy of a song with the same video id. Order, flags and the playing
     * position are untouched. Returns true when anything changed.
     */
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

    /**
     * [song] plays right after the current one. Any other copy of it in the
     * queue is removed (never the one playing), and `index` keeps pointing at
     * the playing song even when the removed copy came before it.
     */
    public mutating func playNext(_ song: Song) {
        guard let playing = currentEntry else {
            replace([song])
            return
        }
        removeEntries { $0.id != playing.id && $0.song.videoId == song.videoId }
        let entry = makeEntry(song, manual: true)
        entries.insert(entry, at: index + 1)
        if isShuffled {
            // Un-shuffling keeps it next: right after the playing song in the original order too.
            let at = originalOrder.firstIndex(of: playing.id).map { $0 + 1 } ?? originalOrder.count
            originalOrder.insert(entry.id, at: at)
        }
    }

    /** [song] goes to the end of the queue as hand-queued. */
    public mutating func append(_ song: Song) {
        guard !entries.isEmpty else {
            replace([song])
            return
        }
        let entry = makeEntry(song, manual: true)
        entries.append(entry)
        if isShuffled { originalOrder.append(entry.id) }
    }

    /**
     * Autoplay/radio songs go to the end, not marked manual; songs already in
     * the queue are skipped. Returns how many were added.
     */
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

    /** Makes the song at [i] the playing one. */
    @discardableResult
    public mutating func jump(to i: Int) -> Bool {
        guard entries.indices.contains(i) else { return false }
        index = i
        return true
    }

    /** Removes songs from up next; [offsets] count from the song after the current one. */
    public mutating func removeUpcoming(at offsets: IndexSet) {
        let base = index + 1
        let ids = Set(offsets.compactMap { offset -> Int? in
            let absolute = base + offset
            return offset >= 0 && entries.indices.contains(absolute) ? entries[absolute].id : nil
        })
        guard !ids.isEmpty else { return }
        removeEntries { ids.contains($0.id) }
    }

    /**
     * Reorders up next, with SwiftUI's `onMove` semantics: [source] and
     * [destination] count from the song after the current one, and
     * [destination] is the gap the moved songs land in before removal.
     */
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

    /** Removes everything after the current song. */
    public mutating func clearUpcoming() {
        guard index + 1 < entries.count else { return }
        let ids = Set(entries[(index + 1)...].map(\.id))
        removeEntries { ids.contains($0.id) }
    }

    /**
     * Moves to the next song; with `.all` the end wraps to the first song.
     * Returns false (and leaves the queue alone) at the end otherwise.
     */
    @discardableResult
    public mutating func advance(repeatMode: RepeatMode) -> Bool {
        guard let next = nextIndex(repeatMode: repeatMode) else { return false }
        index = next
        return true
    }

    /** Moves to the previous song; false at the start. */
    @discardableResult
    public mutating func retreat() -> Bool {
        guard index > 0, !entries.isEmpty else { return false }
        index -= 1
        return true
    }

    /** Shuffles or un-shuffles with the system random generator. */
    public mutating func toggleShuffle() {
        var rng = SystemRandomNumberGenerator()
        toggleShuffle(using: &rng)
    }

    /**
     * Shuffle on: the playing song comes first, then the hand-queued upcoming
     * songs in their order, then everything else shuffled. Shuffle off: the
     * original order comes back with the playing song still playing, songs
     * added while shuffled kept (play-next ones right after the song they were
     * queued behind, others at the end) and removed ones gone.
     */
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

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case entries, index, isShuffled, originalOrder, nextId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try c.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        // Entry ids must be unique for the bookkeeping to work; renumber if a file says otherwise.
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

    // MARK: Private

    private mutating func makeEntry(_ song: Song, manual: Bool) -> Entry {
        defer { nextId += 1 }
        return Entry(id: nextId, song: song, isManual: manual)
    }

    /**
     * Removes matching entries and keeps `index` on the playing song. If the
     * playing song itself is removed, the song that took its place plays
     * (clamped to the last one).
     */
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
