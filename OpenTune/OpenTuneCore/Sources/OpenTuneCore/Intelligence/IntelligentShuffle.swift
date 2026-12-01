import Foundation

public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public enum IntelligentShuffle {
    public static let maxConsecutiveByArtist = 2
    static let lookahead = 4

    public static func order(_ songs: [Song], after current: Song?, memory: MusicMemorySnapshot, now: Date = Date()) -> [Song] {
        var generator = SystemRandomNumberGenerator()
        return order(songs, after: current, memory: memory, now: now, using: &generator)
    }

    public static func order(_ songs: [Song], after current: Song?, memory: MusicMemorySnapshot, now: Date = Date(), seed: UInt64) -> [Song] {
        var generator = SeededGenerator(seed: seed)
        return order(songs, after: current, memory: memory, now: now, using: &generator)
    }

    public static func order<G: RandomNumberGenerator>(
        _ songs: [Song], after current: Song?, memory: MusicMemorySnapshot, now: Date = Date(), using generator: inout G
    ) -> [Song] {
        guard songs.count > 1 else { return songs }
        var keyed: [(index: Int, key: Double)] = []
        keyed.reserveCapacity(songs.count)
        for (index, song) in songs.enumerated() {
            let weight = max(0.02, weight(for: song, memory: memory, now: now))
            let unit = Double.random(in: Double.leastNonzeroMagnitude..<1, using: &generator)
            keyed.append((index, log(unit) / weight))
        }
        keyed.sort { $0.key == $1.key ? $0.index < $1.index : $0.key > $1.key }
        return spread(keyed.map { songs[$0.index] }, after: current)
    }

    public static func weight(for song: Song, memory: MusicMemorySnapshot, now: Date) -> Double {
        guard memory.isEnabled else { return 1 }
        var weight = 0.35 + memory.preference(for: song, now: now)
        guard let track = memory.tracks[song.videoId] else { return weight }
        if track.plays > 0 {
            let sincePlayed = now.timeIntervalSince(track.lastPlayedAt)
            if sincePlayed < 6 * 3_600 {
                weight *= 0.25
            } else if sincePlayed < 86_400 {
                weight *= 0.5
            } else if sincePlayed < 3 * 86_400 {
                weight *= 0.8
            }
            if now.timeIntervalSince(track.firstPlayedAt) < 30 * 86_400, track.skips == 0 { weight *= 1.15 }
        }
        if track.skips >= 2 { weight *= 1 - 0.6 * track.skipRate }
        if track.feedback < 0 { weight *= 0.3 }
        return weight
    }

    public static func spread(_ ranked: [Song], after current: Song? = nil) -> [Song] {
        guard ranked.count > 2 else { return ranked }
        var buckets: [[Int]] = []
        var bucketOfArtist: [String: Int] = [:]
        var artistKeys: [String] = []
        artistKeys.reserveCapacity(ranked.count)
        for (rank, song) in ranked.enumerated() {
            let key = MusicMemorySnapshot.artistKey(for: song)
            artistKeys.append(key)
            if let bucket = bucketOfArtist[key] {
                buckets[bucket].append(rank)
            } else {
                bucketOfArtist[key] = buckets.count
                buckets.append([rank])
            }
        }
        guard buckets.count > 1 else { return ranked }

        var cursors = Array(repeating: 0, count: buckets.count)
        var heap = RankHeap()
        for (bucket, ranks) in buckets.enumerated() { heap.push(rank: ranks[0], bucket: bucket) }

        var result: [Song] = []
        result.reserveCapacity(ranked.count)
        var lastArtist = current.map { MusicMemorySnapshot.artistKey(for: $0) }
        var run = current == nil ? 0 : 1
        var lastAlbum = current.flatMap(albumKey)
        var lastGenre = current.flatMap(genreKey)
        var genreRun = lastGenre == nil ? 0 : 1

        while !heap.isEmpty {
            var popped: [(rank: Int, bucket: Int)] = []
            while popped.count < lookahead, let top = heap.pop() { popped.append(top) }
            var choice = 0
            var bestPenalty = Int.max
            for (offset, candidate) in popped.enumerated() {
                let song = ranked[candidate.rank]
                var penalty = offset
                if artistKeys[candidate.rank] == lastArtist {
                    penalty += run >= maxConsecutiveByArtist ? 1_000 : 6
                }
                if let album = albumKey(song), album == lastAlbum { penalty += 3 }
                if let genre = genreKey(song), genre == lastGenre, genreRun >= 2 { penalty += 2 }
                if penalty < bestPenalty {
                    bestPenalty = penalty
                    choice = offset
                }
            }
            let picked = popped[choice]
            for (offset, candidate) in popped.enumerated() where offset != choice {
                heap.push(rank: candidate.rank, bucket: candidate.bucket)
            }
            let song = ranked[picked.rank]
            result.append(song)
            let artist = artistKeys[picked.rank]
            run = artist == lastArtist ? run + 1 : 1
            lastArtist = artist
            lastAlbum = albumKey(song)
            let genre = genreKey(song)
            genreRun = genre != nil && genre == lastGenre ? genreRun + 1 : (genre == nil ? 0 : 1)
            lastGenre = genre
            cursors[picked.bucket] += 1
            if cursors[picked.bucket] < buckets[picked.bucket].count {
                heap.push(rank: buckets[picked.bucket][cursors[picked.bucket]], bucket: picked.bucket)
            }
        }
        return result
    }

    private static func albumKey(_ song: Song) -> String? {
        if let id = song.albumId, !id.isEmpty { return id }
        guard let name = song.albumName, !name.isEmpty else { return nil }
        return MusicMemorySnapshot.key(name)
    }

    private static func genreKey(_ song: Song) -> String? {
        guard let genre = song.genre, !genre.isEmpty else { return nil }
        return MusicMemorySnapshot.key(genre)
    }

    private struct RankHeap {
        private var items: [(rank: Int, bucket: Int)] = []

        var isEmpty: Bool { items.isEmpty }

        mutating func push(rank: Int, bucket: Int) {
            items.append((rank, bucket))
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard items[child].rank < items[parent].rank else { break }
                items.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() -> (rank: Int, bucket: Int)? {
            guard let first = items.first else { return nil }
            let last = items.removeLast()
            guard !items.isEmpty else { return first }
            items[0] = last
            var parent = 0
            while true {
                let left = parent * 2 + 1
                let right = left + 1
                var smallest = parent
                if left < items.count, items[left].rank < items[smallest].rank { smallest = left }
                if right < items.count, items[right].rank < items[smallest].rank { smallest = right }
                guard smallest != parent else { break }
                items.swapAt(parent, smallest)
                parent = smallest
            }
            return first
        }
    }
}
