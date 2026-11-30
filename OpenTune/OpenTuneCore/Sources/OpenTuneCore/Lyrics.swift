import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LyricWord: Codable, Hashable, Sendable {
    public var startMs: Int64
    public var endMs: Int64
    public var text: String

    public init(startMs: Int64, endMs: Int64, text: String) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

public struct LyricLine: Codable, Hashable, Sendable {
    public var startMs: Int64
    public var endMs: Int64
    public var text: String
    /** Word-level timings, populated ONLY when genuine enhanced LRC `<mm:ss.xx>` word tags exist. */
    public var words: [LyricWord]?

    public init(startMs: Int64, endMs: Int64, text: String, words: [LyricWord]? = nil) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.words = words
    }
}

public enum Lyrics: Codable, Hashable, Sendable {
    case synced([LyricLine], source: String)
    case plain(String, source: String)

    public var source: String {
        switch self {
        case let .synced(_, s), let .plain(_, s): return s
        }
    }

    /** Returns a copy of the lyrics with [offsetMs] applied to all synced timestamps. */
    public func applyingOffset(_ offsetMs: Int64) -> Lyrics {
        guard offsetMs != 0 else { return self }
        switch self {
        case let .plain(text, source):
            return .plain(text, source: source)
        case let .synced(lines, source):
            let shifted = lines.map { line in
                let newStart = max(0, line.startMs + offsetMs)
                let newEnd = max(newStart, line.endMs + offsetMs)
                let newWords = line.words?.map { word in
                    let wStart = max(0, word.startMs + offsetMs)
                    let wEnd = max(wStart, word.endMs + offsetMs)
                    return LyricWord(startMs: wStart, endMs: wEnd, text: word.text)
                }
                return LyricLine(startMs: newStart, endMs: newEnd, text: line.text, words: newWords)
            }
            return .synced(shifted, source: source)
        }
    }

    /** Each displayed line's text, in order: synced lines, or the plain text split at newlines. */
    public var lineTexts: [String] {
        switch self {
        case let .synced(lines, _): return lines.map(\.text)
        case let .plain(text, _): return text.components(separatedBy: .newlines)
        }
    }

    /** All the words as one block of text, one lyric per line. */
    public var fullText: String { lineTexts.joined(separator: "\n") }

    /** Indices of lines matching [query] (case-insensitive). */
    public func search(_ query: String) -> [Int] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        switch self {
        case let .synced(lines, _):
            return lines.enumerated().compactMap { idx, line in
                line.text.localizedCaseInsensitiveContains(q) ? idx : nil
            }
        case let .plain(text, _):
            return text.components(separatedBy: .newlines).enumerated().compactMap { idx, line in
                line.localizedCaseInsensitiveContains(q) ? idx : nil
            }
        }
    }
}

public extension Array where Element == LyricLine {
    /** Index of the line playing at [positionMs], or -1 before the first one. */
    func activeIndex(_ positionMs: Int64) -> Int {
        var lo = 0, hi = count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if self[mid].startMs <= positionMs { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }
}

/** LRC, including the enhanced `<mm:ss.xx>` word tags some sources carry. */
public enum LrcParser {
    static let lineTag = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#)
    static let wordTag = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>"#)
    static let offsetTag = try! NSRegularExpression(pattern: #"\[offset:\s*([+-]?\d+)\]"#, options: [.caseInsensitive])
    static let lastLineMs: Int64 = 5_000

    public static func parse(_ lrc: String, durationMs: Int64 = 0) -> [LyricLine] {
        let ns = lrc as NSString
        let offset = offsetTag.firstMatch(in: lrc, range: NSRange(location: 0, length: ns.length))
            .flatMap { Int64(ns.substring(with: $0.range(at: 1))) } ?? 0
        var raw: [(start: Int64, order: Int, body: String)] = []
        for line in lrc.components(separatedBy: .newlines) {
            let l = line.trimmingCharacters(in: .whitespaces) as NSString
            let tags = leadingTags(in: l)
            guard let last = tags.last else { continue }
            let tail = l.substring(from: last.range.location + last.range.length)
            // Stray line tags inside the text carry no meaning for display.
            let text = lineTag.stringByReplacingMatches(in: tail, range: NSRange(location: 0, length: (tail as NSString).length), withTemplate: "")
            // `[00:01.00][00:05.00]text`: one lyric shown at every listed time.
            for t in tags { raw.append((max(0, ms(t, in: l) - offset), raw.count, text)) }
        }
        // Stable: equal timestamps keep their order in the file.
        raw.sort { $0.start != $1.start ? $0.start < $1.start : $0.order < $1.order }

        // Several lines on one timestamp (often an original plus its translation)
        // become one multi-line lyric instead of zero-length lines nobody sees.
        var grouped: [(start: Int64, bodies: [String])] = []
        for entry in raw {
            if let lastIndex = grouped.indices.last, grouped[lastIndex].start == entry.start {
                grouped[lastIndex].bodies.append(entry.body)
            } else {
                grouped.append((entry.start, [entry.body]))
            }
        }

        var out: [LyricLine] = []
        for (i, group) in grouped.enumerated() {
            let start = group.start
            let end = i + 1 < grouped.count ? grouped[i + 1].start : (durationMs > start ? min(durationMs, start + lastLineMs * 2) : start + lastLineMs)
            var texts: [String] = []
            var parsedWords: [LyricWord]?
            for body in group.bodies {
                let bodyNs = body as NSString
                let wordMatches = wordTag.matches(in: body, range: NSRange(location: 0, length: bodyNs.length))
                let stripped = wordTag.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: bodyNs.length), withTemplate: "")
                let text = stripped.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
                guard !text.isEmpty else { continue }
                texts.append(text)
                if texts.count == 1, !wordMatches.isEmpty {
                    parsedWords = parseWords(wordMatches, in: bodyNs, offset: offset, lineEndMs: end)
                }
            }
            if texts.isEmpty { continue } // an instrumental gap
            // Word timings only describe a single line of text; drop them once lines merge.
            out.append(LyricLine(startMs: start, endMs: end, text: texts.joined(separator: "\n"), words: texts.count == 1 ? parsedWords : nil))
        }
        return out
    }

    /** The run of `[mm:ss.xx]` tags at the very start of a line, allowing spaces between them. */
    private static func leadingTags(in line: NSString) -> [NSTextCheckingResult] {
        var tags: [NSTextCheckingResult] = []
        var cursor = 0
        for match in lineTag.matches(in: line as String, range: NSRange(location: 0, length: line.length)) {
            let gap = line.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            guard gap.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            tags.append(match)
            cursor = match.range.location + match.range.length
        }
        return tags
    }

    private static func parseWords(_ matches: [NSTextCheckingResult], in body: NSString, offset: Int64, lineEndMs: Int64) -> [LyricWord]? {
        var segments: [(startMs: Int64, text: String)] = []
        for (idx, match) in matches.enumerated() {
            let wStart = max(0, ms(match, in: body) - offset)
            let contentStart = match.range.location + match.range.length
            let contentEnd = idx + 1 < matches.count ? matches[idx + 1].range.location : body.length
            guard contentEnd >= contentStart else { continue }
            let rawText = body.substring(with: NSRange(location: contentStart, length: contentEnd - contentStart))
            let normalized = rawText.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
            if !normalized.isEmpty {
                segments.append((wStart, normalized))
            }
        }
        guard !segments.isEmpty else { return nil }
        var words: [LyricWord] = []
        words.reserveCapacity(segments.count)
        for (idx, seg) in segments.enumerated() {
            let nextStart = idx + 1 < segments.count ? segments[idx + 1].startMs : lineEndMs
            let wEnd = max(seg.startMs, nextStart)
            words.append(LyricWord(startMs: seg.startMs, endMs: wEnd, text: seg.text))
        }
        return words
    }

    static func ms(_ m: NSTextCheckingResult, in s: NSString) -> Int64 {
        let min = Int64(s.substring(with: m.range(at: 1))) ?? 0
        let sec = Int64(s.substring(with: m.range(at: 2))) ?? 0
        var frac: Int64 = 0
        if m.range(at: 3).location != NSNotFound {
            let f = s.substring(with: m.range(at: 3))
            switch f.count {
            case 1: frac = (Int64(f) ?? 0) * 100
            case 2: frac = (Int64(f) ?? 0) * 10
            default: frac = Int64(f.prefix(3)) ?? 0
            }
        }
        return min * 60_000 + sec * 1_000 + frac
    }
}

/**
 * Turns a YouTube upload's title and channel into what a lyrics database
 * matches: "The Weeknd - Blinding Lights (Official Video)" by "TheWeekndVEVO"
 * becomes "Blinding Lights" by "The Weeknd". Same rules as on Android.
 */
public enum TrackNameCleaner {
    static let noise = try! NSRegularExpression(
        pattern: #"\s*[(\[](?:[^)\]]*\b(?:official|lyrics?|lyric video|audio|video|visuali[sz]er|mv|m/v|hd|hq|4k|remaster(?:ed)?|explicit|clean|color coded|deluxe|bonus|mono|stereo|radio edit|(?:single|album) version)\b[^)\]]*)[)\]]"#,
        options: [.caseInsensitive])
    static let releaseSuffix = try! NSRegularExpression(
        pattern: #"\s+[-–—]\s+(?:(?:\d{4}\s+)?remaster(?:ed)?(?:\s+(?:version|\d{4}))?|radio edit|(?:single|album|mono|stereo) version|mono|stereo|bonus track|deluxe(?:\s+edition)?)\s*$"#,
        options: [.caseInsensitive])
    static let feat = try! NSRegularExpression(pattern: #"\s*[(\[]?\s*\b(?:feat\.?|ft\.?|featuring)\s.*$"#, options: [.caseInsensitive])
    static let channelSuffix = try! NSRegularExpression(pattern: #"\s*(?:VEVO|- Topic|Official|Music)$"#, options: [.caseInsensitive])
    static let dash = try! NSRegularExpression(pattern: #"\s+[-–—]\s+"#)

    public static func clean(title: String, artist: String) -> (title: String, artist: String) {
        var t = replace(releaseSuffix, replace(noise, title))
        var a = replace(channelSuffix, artist.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces)
        let tn = t as NSString
        if let d = dash.firstMatch(in: t, range: NSRange(location: 0, length: tn.length)) {
            let left = tn.substring(to: d.range.location).trimmingCharacters(in: .whitespaces)
            let right = tn.substring(from: d.range.location + d.range.length).trimmingCharacters(in: .whitespaces)
            let leftKey = left.lowercased().replacingOccurrences(of: " ", with: "")
            let artistKey = a.lowercased().replacingOccurrences(of: " ", with: "")
            if a.isEmpty || leftKey.contains(artistKey) || artistKey.contains(leftKey) {
                a = left
                t = right
            }
        }
        t = replace(feat, t)
        a = replace(feat, a)
        a = (a.components(separatedBy: ",").first ?? a).components(separatedBy: " & ").first?.trimmingCharacters(in: .whitespaces) ?? a
        t = t.replacingOccurrences(of: #"\s*["“”]\s*"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return (t.isEmpty ? title.trimmingCharacters(in: .whitespaces) : t, a.isEmpty ? artist.trimmingCharacters(in: .whitespaces) : a)
    }

    static func replace(_ re: NSRegularExpression, _ s: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
    }
}

/**
 * Lyrics from LRCLIB (lrclib.net): free, keyless, mostly line-synced. The
 * exact match and the search by fields go out together; then a free-text
 * search; then the title alone, taking only a hit by the same artist.
 */
public enum Lrclib {
    static let base = "https://lrclib.net/api"
    static let userAgent = "OpenTune iOS (https://github.com/justshivv/Opentune)"
    static let toleranceS = 8.0
    static let closeS = 2.0

    public static func lookup(title: String, artist: String, durationMs: Int64, session: URLSession = .shared) async throws -> Lyrics? {
        let cleaned = TrackNameCleaner.clean(title: title, artist: artist)
        let durationS = Double(durationMs) / 1000
        var plain: Lyrics?
        func take(_ found: Lyrics?) -> Lyrics? {
            if case .synced = found { return found }
            if plain == nil { plain = found }
            return nil
        }
        async let exact: JSON? = durationMs > 0
            ? try? request("get", ["track_name": cleaned.title, "artist_name": cleaned.artist, "duration": String(Int(durationS))], session)
            : nil
        async let byFields: JSON? = try? request("search", ["track_name": cleaned.title, "artist_name": cleaned.artist], session)
        if let e = await exact, let hit = take(toLyrics(e, durationMs)) { return hit }
        if let hit = take(pick(await byFields, durationS: durationS).flatMap { toLyrics($0, durationMs) }) { return hit }
        let byQuery = try? await request("search", ["q": "\(cleaned.artist) \(cleaned.title)"], session)
        if let hit = take(pick(byQuery, durationS: durationS).flatMap { toLyrics($0, durationMs) }) { return hit }
        let byTitle = try? await request("search", ["track_name": cleaned.title], session)
        if let hit = take(pick(sameArtist(byTitle, cleaned.artist), durationS: durationS).flatMap { toLyrics($0, durationMs) }) { return hit }
        return plain
    }

    /**
     * Every usable LRCLIB match for a track, best first: synced results closest in
     * length, then plain ones, then instrumental markers. Used to let the listener
     * pick a different version when the automatic match is wrong.
     */
    public static func candidates(title: String, artist: String, durationMs: Int64, session: URLSession = .shared) async throws -> [LyricsCandidate] {
        let cleaned = TrackNameCleaner.clean(title: title, artist: artist)
        async let byFields: JSON? = try? request("search", ["track_name": cleaned.title, "artist_name": cleaned.artist], session)
        async let byQuery: JSON? = try? request("search", ["q": "\(cleaned.artist) \(cleaned.title)"], session)
        let merged = ((await byFields)?.arrayValue ?? []) + ((await byQuery)?.arrayValue ?? [])
        try Task.checkCancellation()
        return rankCandidates(merged.compactMap { candidate(from: $0, durationMs: durationMs) }, durationMs: durationMs)
    }

    /** De-duplicates by LRCLIB id and orders synced → plain → instrumental, each by closeness in length. */
    public static func rankCandidates(_ items: [LyricsCandidate], durationMs: Int64) -> [LyricsCandidate] {
        var seen = Set<Int>()
        let unique = items.filter { seen.insert($0.id).inserted }
        let durationS = Double(durationMs) / 1000
        func rank(_ c: LyricsCandidate) -> Int {
            if c.isInstrumental { return 2 }
            return c.hasSyncedLyrics ? 0 : 1
        }
        func gap(_ c: LyricsCandidate) -> Double {
            guard durationS > 0, let d = c.durationS else { return 0 }
            return abs(d - durationS)
        }
        return unique.sorted { lhs, rhs in
            rank(lhs) != rank(rhs) ? rank(lhs) < rank(rhs) : gap(lhs) < gap(rhs)
        }
    }

    static func candidate(from o: JSON, durationMs: Int64) -> LyricsCandidate? {
        guard let id = o["id"]?.doubleValue.map({ Int($0) }) else { return nil }
        let instrumental = o["instrumental"]?.boolValue ?? false
        let lyrics = toLyrics(o, durationMs)
        guard lyrics != nil || instrumental else { return nil }
        return LyricsCandidate(
            id: id,
            trackName: o.s("trackName") ?? "",
            artistName: o.s("artistName") ?? "",
            albumName: o.s("albumName"),
            durationS: o["duration"]?.doubleValue,
            isInstrumental: instrumental,
            lyrics: lyrics,
            lrcText: o.s("syncedLyrics").flatMap { $0.isEmpty ? nil : $0 } ?? o.s("plainLyrics")
        )
    }

    /** The synced result closest in length (within 2 s, else within 8 s), else the closest plain one. */
    static func pick(_ results: JSON?, durationS: Double) -> JSON? {
        let all = results?.arrayValue ?? []
        func gap(_ o: JSON) -> Double { durationS <= 0 ? 0 : abs((o["duration"]?.doubleValue ?? durationS) - durationS) }
        let near = all.filter { durationS <= 0 || gap($0) <= toleranceS }.sorted { gap($0) < gap($1) }
        let synced = near.filter { !($0.s("syncedLyrics") ?? "").isEmpty }
        return synced.first { gap($0) <= closeS } ?? synced.first ?? near.first { !($0.s("plainLyrics") ?? "").isEmpty }
    }

    /** Results whose artist matches loosely: one name inside the other, ignoring case, accents and punctuation. */
    static func sameArtist(_ results: JSON?, _ artist: String) -> JSON {
        let want = loose(artist)
        guard want.count >= 2 else { return .array([]) }
        return .array((results?.arrayValue ?? []).filter { o in
            let got = loose(o.s("artistName") ?? "")
            return got.count >= 2 && (got.contains(want) || want.contains(got))
        })
    }

    static func loose(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func toLyrics(_ o: JSON, _ durationMs: Int64) -> Lyrics? {
        if let lrc = o.s("syncedLyrics"), !lrc.isEmpty {
            let lines = LrcParser.parse(lrc, durationMs: durationMs)
            if !lines.isEmpty { return .synced(lines, source: "LRCLIB") }
        }
        if let text = o.s("plainLyrics"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .plain(text.trimmingCharacters(in: .whitespacesAndNewlines), source: "LRCLIB")
        }
        return nil
    }

    static func request(_ path: String, _ params: [String: String], _ session: URLSession) async throws -> JSON? {
        var c = URLComponents(string: "\(base)/\(path)")!
        c.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: c.url!, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for attempt in 0...2 {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return nil }
            if code == 429 || code >= 500 {
                if attempt == 2 { throw Innertube.Failure.badResponse(code) }
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 900_000_000)
                continue
            }
            return JSON.parse(data)
        }
        return nil
    }
}

/** One LRCLIB result offered as an alternative version of a track's lyrics. */
public struct LyricsCandidate: Hashable, Identifiable, Sendable {
    public var id: Int
    public var trackName: String
    public var artistName: String
    public var albumName: String?
    public var durationS: Double?
    public var isInstrumental: Bool
    public var lyrics: Lyrics?
    /** The raw LRC (or plain text) as published, to apply through the custom-lyrics path. */
    public var lrcText: String?

    public init(
        id: Int, trackName: String, artistName: String, albumName: String? = nil, durationS: Double? = nil,
        isInstrumental: Bool = false, lyrics: Lyrics? = nil, lrcText: String? = nil
    ) {
        self.id = id
        self.trackName = trackName
        self.artistName = artistName
        self.albumName = albumName
        self.durationS = durationS
        self.isInstrumental = isInstrumental
        self.lyrics = lyrics
        self.lrcText = lrcText
    }

    public var hasSyncedLyrics: Bool {
        if case .synced = lyrics { return true }
        return false
    }
}

/**
 * Bounded memory + disk cache for lyrics, with stale request cancellation
 * when track changes occur rapidly.
 */
public actor LyricsCache {
    private struct CacheEntry: Codable {
        var lyrics: Lyrics
        var cachedAt: Date
    }

    private var memory: [String: CacheEntry] = [:]
    private var accessOrder: [String] = []
    private let maxMemoryEntries: Int
    private let maxDiskEntries: Int
    private let diskDirectory: URL?
    private var activeTask: (videoId: String, task: Task<Lyrics?, Error>)?

    public init(directory: URL? = nil, maxMemoryEntries: Int = 100, maxDiskEntries: Int = 250) {
        self.maxMemoryEntries = max(1, maxMemoryEntries)
        self.maxDiskEntries = max(1, maxDiskEntries)
        if let directory {
            let folder = directory.appendingPathComponent("LyricsCache", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.diskDirectory = folder
        } else {
            self.diskDirectory = nil
        }
    }

    public func get(videoId: String) -> Lyrics? {
        if let entry = memory[videoId] {
            touch(videoId)
            return entry.lyrics
        }
        guard let url = diskURL(for: videoId),
              let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(CacheEntry.self, from: data) else {
            return nil
        }
        insertMemory(entry, for: videoId)
        return entry.lyrics
    }

    public func set(_ lyrics: Lyrics, for videoId: String, at date: Date = Date()) {
        let entry = CacheEntry(lyrics: lyrics, cachedAt: date)
        insertMemory(entry, for: videoId)
        if let url = diskURL(for: videoId), let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: url, options: .atomic)
            pruneDiskIfNeeded()
        }
    }

    public func remove(videoId: String) {
        memory.removeValue(forKey: videoId)
        accessOrder.removeAll { $0 == videoId }
        if let url = diskURL(for: videoId) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func clear() {
        memory.removeAll()
        accessOrder.removeAll()
        cancelActiveFetch()
        if let diskDirectory,
           let files = try? FileManager.default.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    public func cancelActiveFetch() {
        activeTask?.task.cancel()
        activeTask = nil
    }

    /**
     * Fetches lyrics for [videoId], cancelling any previous in-flight request for a
     * different track so stale responses never overwrite or delay the current track.
     */
    public func fetch(
        videoId: String,
        title: String,
        artist: String,
        durationMs: Int64,
        provider: any LyricsProvider = LrclibLyricsProvider()
    ) async throws -> Lyrics? {
        if let cached = get(videoId: videoId) {
            return cached
        }
        if let current = activeTask, current.videoId != videoId {
            current.task.cancel()
            activeTask = nil
        } else if let current = activeTask, current.videoId == videoId {
            return try await current.task.value
        }

        let task = Task<Lyrics?, Error> {
            try Task.checkCancellation()
            let fetched = try await provider.lyrics(title: title, artist: artist, durationMs: durationMs)
            try Task.checkCancellation()
            return fetched
        }
        activeTask = (videoId, task)

        do {
            let result = try await task.value
            if activeTask?.videoId == videoId {
                activeTask = nil
            }
            if let result {
                set(result, for: videoId)
            }
            return result
        } catch {
            if activeTask?.videoId == videoId {
                activeTask = nil
            }
            throw error
        }
    }

    private func insertMemory(_ entry: CacheEntry, for videoId: String) {
        memory[videoId] = entry
        touch(videoId)
        while accessOrder.count > maxMemoryEntries {
            let evicted = accessOrder.removeFirst()
            memory.removeValue(forKey: evicted)
        }
    }

    private func touch(_ videoId: String) {
        accessOrder.removeAll { $0 == videoId }
        accessOrder.append(videoId)
    }

    private func diskURL(for videoId: String) -> URL? {
        guard let diskDirectory else { return nil }
        let safe = videoId.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return diskDirectory.appendingPathComponent("\(safe).json")
    }

    private func pruneDiskIfNeeded() {
        guard let diskDirectory,
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: diskDirectory,
                  includingPropertiesForKeys: [.contentModificationDateKey],
                  options: .skipsHiddenFiles
              ),
              urls.count > maxDiskEntries else { return }

        let sorted = urls.sorted { lhs, rhs in
            let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d1 < d2
        }
        for url in sorted.prefix(urls.count - maxDiskEntries) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
