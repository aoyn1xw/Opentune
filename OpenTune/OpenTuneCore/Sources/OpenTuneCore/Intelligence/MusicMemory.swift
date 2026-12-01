import Foundation

public struct TrackMemory: Codable, Hashable, Sendable {
    public var song: Song
    public var plays: Int
    public var completions: Int
    public var skips: Int
    public var listenedMs: Int64
    public var firstPlayedAt: Date
    public var lastPlayedAt: Date
    public var feedback: Int
    public var isLiked: Bool
    public var repeats: Int
    public var lateNightPlays: Int
    public var rediscoveredAt: Date?
    public var lastSkippedAt: Date?

    public init(
        song: Song, plays: Int = 0, completions: Int = 0, skips: Int = 0, listenedMs: Int64 = 0,
        firstPlayedAt: Date, lastPlayedAt: Date, feedback: Int = 0, isLiked: Bool = false, repeats: Int = 0,
        lateNightPlays: Int = 0, rediscoveredAt: Date? = nil, lastSkippedAt: Date? = nil
    ) {
        self.song = song
        self.plays = plays
        self.completions = completions
        self.skips = skips
        self.listenedMs = listenedMs
        self.firstPlayedAt = firstPlayedAt
        self.lastPlayedAt = lastPlayedAt
        self.feedback = max(-1, min(1, feedback))
        self.isLiked = isLiked
        self.repeats = repeats
        self.lateNightPlays = lateNightPlays
        self.rediscoveredAt = rediscoveredAt
        self.lastSkippedAt = lastSkippedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        song = try c.decode(Song.self, forKey: .song)
        plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
        completions = try c.decodeIfPresent(Int.self, forKey: .completions) ?? 0
        skips = try c.decodeIfPresent(Int.self, forKey: .skips) ?? 0
        listenedMs = try c.decodeIfPresent(Int64.self, forKey: .listenedMs) ?? 0
        firstPlayedAt = try c.decodeIfPresent(Date.self, forKey: .firstPlayedAt) ?? .distantPast
        lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt) ?? firstPlayedAt
        feedback = max(-1, min(1, try c.decodeIfPresent(Int.self, forKey: .feedback) ?? 0))
        isLiked = try c.decodeIfPresent(Bool.self, forKey: .isLiked) ?? false
        repeats = try c.decodeIfPresent(Int.self, forKey: .repeats) ?? 0
        lateNightPlays = try c.decodeIfPresent(Int.self, forKey: .lateNightPlays) ?? 0
        rediscoveredAt = try c.decodeIfPresent(Date.self, forKey: .rediscoveredAt)
        lastSkippedAt = try c.decodeIfPresent(Date.self, forKey: .lastSkippedAt)
    }

    public var skipRate: Double {
        let total = plays + skips
        return total == 0 ? 0 : Double(skips) / Double(total)
    }

    public var completionRate: Double {
        plays == 0 ? 0 : Double(completions) / Double(plays)
    }

    public var hasExplicitSignal: Bool { feedback != 0 || isLiked }

    func retentionValue(now: Date) -> Double {
        let age = max(0, now.timeIntervalSince(max(lastPlayedAt, lastSkippedAt ?? .distantPast)))
        let activity = Double(plays) + 2 * Double(completions) + 0.5 * Double(skips) + Double(repeats)
        return (hasExplicitSignal ? 1_000 : 0) + activity * pow(0.5, age / (180 * 86_400))
    }
}

public struct MusicMemorySnapshot: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let maxTracks = 1_500
    public static let trackEvictionSlack = 150
    public static let maxArtists = 400
    public static let maxGenres = 120
    public static let affinityHalfLife: TimeInterval = 60 * 86_400
    public static let trackHalfLife: TimeInterval = 120 * 86_400
    public static let repeatWindow: TimeInterval = 36 * 3_600
    public static let rediscoveryGap: TimeInterval = 30 * 86_400

    public var schemaVersion: Int
    public var isEnabled: Bool
    public var updatedAt: Date
    public var tracks: [String: TrackMemory]
    public var artistAffinity: [String: Double]
    public var genreAffinity: [String: Double]
    public var hourlyPlays: [Int]
    public var weekdayPlays: [Int]
    public var discoveryRate: Double
    public var artistNames: [String: String]
    public var genreNames: [String: String]
    public var totalPlays: Int
    public var totalCompletions: Int
    public var totalSkips: Int
    public var livePlays: Int
    public var liveDiscoveries: Int
    public var shuffledPlays: Int
    public var offlinePlays: Int
    public var seededRecords: Int
    public var decayedAt: Date
    public var recordingStartedAt: Date?

    public static let empty = MusicMemorySnapshot()

    public init(isEnabled: Bool = true) {
        schemaVersion = Self.schemaVersion
        self.isEnabled = isEnabled
        updatedAt = .distantPast
        tracks = [:]
        artistAffinity = [:]
        genreAffinity = [:]
        hourlyPlays = Array(repeating: 0, count: 24)
        weekdayPlays = Array(repeating: 0, count: 7)
        discoveryRate = 0
        artistNames = [:]
        genreNames = [:]
        totalPlays = 0
        totalCompletions = 0
        totalSkips = 0
        livePlays = 0
        liveDiscoveries = 0
        shuffledPlays = 0
        offlinePlays = 0
        seededRecords = 0
        decayedAt = .distantPast
        recordingStartedAt = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.schemaVersion
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
        tracks = try c.decodeIfPresent([String: TrackMemory].self, forKey: .tracks) ?? [:]
        artistAffinity = try c.decodeIfPresent([String: Double].self, forKey: .artistAffinity) ?? [:]
        genreAffinity = try c.decodeIfPresent([String: Double].self, forKey: .genreAffinity) ?? [:]
        hourlyPlays = Self.buckets(try c.decodeIfPresent([Int].self, forKey: .hourlyPlays), count: 24)
        weekdayPlays = Self.buckets(try c.decodeIfPresent([Int].self, forKey: .weekdayPlays), count: 7)
        discoveryRate = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .discoveryRate) ?? 0))
        artistNames = try c.decodeIfPresent([String: String].self, forKey: .artistNames) ?? [:]
        genreNames = try c.decodeIfPresent([String: String].self, forKey: .genreNames) ?? [:]
        totalPlays = try c.decodeIfPresent(Int.self, forKey: .totalPlays) ?? 0
        totalCompletions = try c.decodeIfPresent(Int.self, forKey: .totalCompletions) ?? 0
        totalSkips = try c.decodeIfPresent(Int.self, forKey: .totalSkips) ?? 0
        livePlays = try c.decodeIfPresent(Int.self, forKey: .livePlays) ?? 0
        liveDiscoveries = try c.decodeIfPresent(Int.self, forKey: .liveDiscoveries) ?? 0
        shuffledPlays = try c.decodeIfPresent(Int.self, forKey: .shuffledPlays) ?? 0
        offlinePlays = try c.decodeIfPresent(Int.self, forKey: .offlinePlays) ?? 0
        seededRecords = try c.decodeIfPresent(Int.self, forKey: .seededRecords) ?? 0
        decayedAt = try c.decodeIfPresent(Date.self, forKey: .decayedAt) ?? .distantPast
        recordingStartedAt = try c.decodeIfPresent(Date.self, forKey: .recordingStartedAt)
    }

    private static func buckets(_ values: [Int]?, count: Int) -> [Int] {
        guard let values, values.count == count else { return Array(repeating: 0, count: count) }
        return values
    }

    public static func key(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    public static func primaryArtist(_ artist: String) -> String {
        var end = artist.endIndex
        for separator in [",", " feat.", " feat ", " ft.", " ft ", " featuring ", " • ", ";"] {
            if let range = artist.range(of: separator, options: .caseInsensitive), range.lowerBound < end {
                end = range.lowerBound
            }
        }
        return artist[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func artistKey(for song: Song) -> String { key(primaryArtist(song.artist)) }

    public var isEmpty: Bool { tracks.isEmpty && artistAffinity.isEmpty && totalPlays == 0 }

    public func preference(for song: Song, now: Date) -> Double {
        guard isEnabled else { return 0.5 }
        var score = 0.5
        score += 0.22 * (artistAffinity[Self.artistKey(for: song)] ?? 0)
        let track = tracks[song.videoId]
        if let genre = song.genre ?? track?.song.genre {
            score += 0.1 * (genreAffinity[Self.key(genre)] ?? 0)
        }
        if let track {
            let total = Double(track.plays + track.skips)
            if total > 0 {
                let age = max(0, now.timeIntervalSince(max(track.lastPlayedAt, track.lastSkippedAt ?? .distantPast)))
                let weight = 0.4 + 0.6 * pow(0.5, age / Self.trackHalfLife)
                let positive = Double(track.completions) + 0.5 * Double(track.plays - track.completions)
                score += 0.3 * weight * (positive - 1.2 * Double(track.skips)) / (total + 2)
            }
            if track.isLiked { score += 0.12 }
            score += 0.25 * Double(track.feedback)
        }
        return min(1, max(0, score))
    }

    public func topArtists(limit: Int) -> [String] {
        rankedArtists(limit: limit).map(\.name)
    }

    public func topGenres(limit: Int) -> [String] {
        rankedGenres(limit: limit).map(\.name)
    }

    public func rankedArtists(limit: Int) -> [(key: String, name: String, affinity: Double)] {
        Self.ranked(artistAffinity, names: artistNames, limit: limit)
    }

    public func rankedGenres(limit: Int) -> [(key: String, name: String, affinity: Double)] {
        Self.ranked(genreAffinity, names: genreNames, limit: limit)
    }

    private static func ranked(
        _ table: [String: Double], names: [String: String], limit: Int
    ) -> [(key: String, name: String, affinity: Double)] {
        table.filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(max(0, limit))
            .map { ($0.key, names[$0.key] ?? $0.key, $0.value) }
    }

    public func mostCompleted(limit: Int) -> [TrackMemory] {
        tracks.values.filter { $0.completions > 0 }
            .sorted { $0.completions == $1.completions ? $0.song.videoId < $1.song.videoId : $0.completions > $1.completions }
            .prefix(max(0, limit)).map { $0 }
    }

    public func mostSkipped(limit: Int) -> [TrackMemory] {
        tracks.values.filter { $0.skips > 0 }
            .sorted { $0.skips == $1.skips ? $0.song.videoId < $1.song.videoId : $0.skips > $1.skips }
            .prefix(max(0, limit)).map { $0 }
    }

    public var mostRepeated: [TrackMemory] {
        tracks.values.filter { $0.repeats > 0 }
            .sorted { $0.repeats == $1.repeats ? $0.song.videoId < $1.song.videoId : $0.repeats > $1.repeats }
    }

    public var peakHour: Int? {
        guard let peak = hourlyPlays.max(), peak > 0 else { return nil }
        return hourlyPlays.firstIndex(of: peak)
    }

    public mutating func record(_ session: ListeningSession, calendar: Calendar = .current) {
        guard isEnabled, !session.song.videoId.isEmpty else { return }
        let counted = session.countsAsPlay
        let skipped = session.isSkip
        guard counted || skipped else { return }
        decayAffinities(to: session.endedAt)
        if recordingStartedAt == nil { recordingStartedAt = session.startedAt }
        apply(
            song: session.song, at: session.startedAt, counted: counted, completed: counted && session.isCompleted,
            skipped: skipped, listenedMs: session.listenedMs, shuffled: session.wasShuffled, offline: session.isOffline,
            live: true, calendar: calendar
        )
        updatedAt = max(updatedAt, session.endedAt)
        trimIfNeeded(now: session.endedAt)
    }

    public mutating func setLiked(_ liked: Bool, song: Song, at date: Date) {
        guard isEnabled, !song.videoId.isEmpty else { return }
        decayAffinities(to: date)
        var track = tracks[song.videoId] ?? TrackMemory(song: song, firstPlayedAt: date, lastPlayedAt: date)
        guard track.isLiked != liked else { return }
        track.isLiked = liked
        tracks[song.videoId] = track
        nudge(song, by: liked ? 0.2 : -0.1)
        updatedAt = max(updatedAt, date)
        trimIfNeeded(now: date)
    }

    public mutating func setFeedback(_ value: Int, song: Song, at date: Date) {
        guard isEnabled, !song.videoId.isEmpty else { return }
        let clamped = max(-1, min(1, value))
        decayAffinities(to: date)
        var track = tracks[song.videoId] ?? TrackMemory(song: song, firstPlayedAt: date, lastPlayedAt: date)
        let change = clamped - track.feedback
        guard change != 0 else { return }
        track.feedback = clamped
        tracks[song.videoId] = track
        nudge(song, by: 0.3 * Double(change))
        updatedAt = max(updatedAt, date)
        trimIfNeeded(now: date)
    }

    public mutating func forgetTrack(_ videoId: String, at date: Date) {
        guard tracks.removeValue(forKey: videoId) != nil else { return }
        updatedAt = max(updatedAt, date)
    }

    public mutating func forgetArtist(_ key: String, at date: Date) {
        artistAffinity.removeValue(forKey: key)
        artistNames.removeValue(forKey: key)
        tracks = tracks.filter { Self.artistKey(for: $0.value.song) != key }
        updatedAt = max(updatedAt, date)
    }

    public mutating func forgetGenre(_ key: String, at date: Date) {
        genreAffinity.removeValue(forKey: key)
        genreNames.removeValue(forKey: key)
        updatedAt = max(updatedAt, date)
    }

    public mutating func clearListeningHistory(at date: Date) {
        var kept: [String: TrackMemory] = [:]
        for (id, track) in tracks where track.hasExplicitSignal {
            kept[id] = TrackMemory(
                song: track.song, firstPlayedAt: date, lastPlayedAt: date, feedback: track.feedback, isLiked: track.isLiked
            )
        }
        var cleared = MusicMemorySnapshot(isEnabled: isEnabled)
        cleared.tracks = kept
        cleared.updatedAt = date
        cleared.decayedAt = date
        self = cleared
    }

    @discardableResult
    public mutating func seed(
        history: [PlayRecord], skips: [SkipRecord], liked: [Song], librarySongs: [Song], calendar: Calendar = .current
    ) -> Int {
        guard isEnabled else { return 0 }
        let cutoff = recordingStartedAt ?? .distantFuture
        var applied = 0
        var latest = updatedAt
        let plays = history.filter { $0.playedAt < cutoff && !$0.song.videoId.isEmpty }.sorted { $0.playedAt < $1.playedAt }
        for record in plays {
            decayAffinities(to: record.playedAt)
            apply(
                song: record.song, at: record.playedAt, counted: true, completed: record.completed ?? false, skipped: false,
                listenedMs: record.durationListenedMs ?? 0, shuffled: false, offline: false, live: false, calendar: calendar
            )
            latest = max(latest, record.playedAt)
            applied += 1
        }
        var lookup: [String: Song] = [:]
        for song in librarySongs where lookup[song.videoId] == nil { lookup[song.videoId] = song }
        for skip in skips.filter({ $0.skippedAt < cutoff }).sorted(by: { $0.skippedAt < $1.skippedAt }) {
            guard let song = tracks[skip.videoId]?.song ?? lookup[skip.videoId] else { continue }
            decayAffinities(to: max(decayedAt, skip.skippedAt))
            apply(
                song: song, at: skip.skippedAt, counted: false, completed: false, skipped: true, listenedMs: 0,
                shuffled: false, offline: false, live: false, calendar: calendar
            )
            latest = max(latest, skip.skippedAt)
            applied += 1
        }
        for song in liked where !song.videoId.isEmpty {
            let stamp = tracks[song.videoId]?.lastPlayedAt ?? (latest == .distantPast ? Date() : latest)
            var track = tracks[song.videoId] ?? TrackMemory(song: song, firstPlayedAt: stamp, lastPlayedAt: stamp)
            guard !track.isLiked else { continue }
            track.isLiked = true
            tracks[song.videoId] = track
            nudge(song, by: 0.2)
        }
        seededRecords += applied
        if latest != .distantPast { updatedAt = max(updatedAt, latest) }
        trimIfNeeded(now: updatedAt)
        return applied
    }

    private mutating func apply(
        song: Song, at date: Date, counted: Bool, completed: Bool, skipped: Bool, listenedMs: Int64,
        shuffled: Bool, offline: Bool, live: Bool, calendar: Calendar
    ) {
        let existing = tracks[song.videoId]
        var track = existing ?? TrackMemory(song: song, firstPlayedAt: date, lastPlayedAt: date)
        var merged = song
        if merged.genre == nil { merged.genre = track.song.genre }
        if merged.thumbnailUrl == nil { merged.thumbnailUrl = track.song.thumbnailUrl }
        if merged.albumName == nil { merged.albumName = track.song.albumName }
        track.song = merged
        if counted {
            let firstPlay = track.plays == 0
            if firstPlay {
                track.firstPlayedAt = date
            } else {
                let gap = date.timeIntervalSince(track.lastPlayedAt)
                if gap >= 0, gap <= Self.repeatWindow { track.repeats += 1 }
                if gap >= Self.rediscoveryGap { track.rediscoveredAt = date }
                track.firstPlayedAt = min(track.firstPlayedAt, date)
            }
            track.plays += 1
            if completed { track.completions += 1 }
            track.listenedMs += max(0, listenedMs)
            track.lastPlayedAt = firstPlay ? date : max(track.lastPlayedAt, date)
            let parts = calendar.dateComponents([.hour, .weekday], from: date)
            let hour = min(23, max(0, parts.hour ?? 0))
            hourlyPlays[hour] += 1
            weekdayPlays[min(6, max(0, (parts.weekday ?? 1) - 1))] += 1
            if hour >= 22 || hour < 5 { track.lateNightPlays += 1 }
            totalPlays += 1
            if completed { totalCompletions += 1 }
            if shuffled { shuffledPlays += 1 }
            if offline { offlinePlays += 1 }
            if live {
                livePlays += 1
                if firstPlay { liveDiscoveries += 1 }
                discoveryRate = livePlays < 30
                    ? Double(liveDiscoveries) / Double(livePlays)
                    : discoveryRate * 0.97 + (firstPlay ? 0.03 : 0)
            }
            nudge(merged, by: completed ? 0.08 : 0.04)
        }
        if skipped {
            track.skips += 1
            track.lastSkippedAt = max(track.lastSkippedAt ?? .distantPast, date)
            totalSkips += 1
            nudge(merged, by: -0.06)
        }
        tracks[song.videoId] = track
    }

    private mutating func nudge(_ song: Song, by delta: Double) {
        let artist = Self.primaryArtist(song.artist)
        let artistKey = Self.key(artist)
        if !artistKey.isEmpty {
            artistAffinity[artistKey] = Self.saturate(artistAffinity[artistKey] ?? 0, delta)
            if artistNames[artistKey] == nil { artistNames[artistKey] = artist }
        }
        if let genre = song.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
            let genreKey = Self.key(genre)
            genreAffinity[genreKey] = Self.saturate(genreAffinity[genreKey] ?? 0, delta)
            if genreNames[genreKey] == nil { genreNames[genreKey] = genre }
        }
        if artistAffinity.count > Self.maxArtists + 40 { Self.trim(&artistAffinity, names: &artistNames, to: Self.maxArtists) }
        if genreAffinity.count > Self.maxGenres + 20 { Self.trim(&genreAffinity, names: &genreNames, to: Self.maxGenres) }
    }

    private static func saturate(_ value: Double, _ delta: Double) -> Double {
        let next = delta >= 0 ? value + delta * (1 - value) : value + delta * (1 + value)
        return min(1, max(-1, next))
    }

    private static func trim(_ table: inout [String: Double], names: inout [String: String], to limit: Int) {
        let dropped = table.sorted { abs($0.value) < abs($1.value) }.prefix(table.count - limit)
        for (key, _) in dropped {
            table.removeValue(forKey: key)
            names.removeValue(forKey: key)
        }
    }

    public mutating func decayAffinities(to date: Date) {
        guard decayedAt != .distantPast, date >= decayedAt else {
            if decayedAt == .distantPast || date < decayedAt.addingTimeInterval(-86_400) { decayedAt = date }
            return
        }
        let elapsed = date.timeIntervalSince(decayedAt)
        guard elapsed >= 86_400 else { return }
        let factor = pow(0.5, elapsed / Self.affinityHalfLife)
        Self.decay(&artistAffinity, names: &artistNames, factor: factor)
        Self.decay(&genreAffinity, names: &genreNames, factor: factor)
        decayedAt = date
    }

    private static func decay(_ table: inout [String: Double], names: inout [String: String], factor: Double) {
        for (key, value) in table {
            let next = value * factor
            if abs(next) < 0.01 {
                table.removeValue(forKey: key)
                names.removeValue(forKey: key)
            } else {
                table[key] = next
            }
        }
    }

    private mutating func trimIfNeeded(now: Date) {
        guard tracks.count > Self.maxTracks + Self.trackEvictionSlack else { return }
        var ranked: [(id: String, value: Double)] = tracks.values.map { ($0.song.videoId, $0.retentionValue(now: now)) }
        ranked.sort { (lhs: (id: String, value: Double), rhs: (id: String, value: Double)) -> Bool in
            lhs.value == rhs.value ? lhs.id < rhs.id : lhs.value < rhs.value
        }
        for entry in ranked.prefix(tracks.count - Self.maxTracks) {
            tracks.removeValue(forKey: entry.id)
        }
    }
}
