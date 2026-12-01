import Foundation

public struct ListeningEventLog: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func eventsURL(month: String) -> URL {
        directory.appendingPathComponent("events-\(month).jsonl")
    }

    public var songsURL: URL { directory.appendingPathComponent("songs.jsonl") }

    public func months() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> String? in
            guard name.hasPrefix("events-"), name.hasSuffix(".jsonl") else { return nil }
            let key = String(name.dropFirst(7).dropLast(6))
            return StatisticsDay.parseMonthKey(key) == nil ? nil : key
        }.sorted()
    }

    public func size(of url: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    public func size(month: String) -> UInt64 { size(of: eventsURL(month: month)) }

    @discardableResult
    public func append(_ records: [ListeningEventRecord], month: String) throws -> UInt64 {
        try append(try StatisticsJSONLines.encode(records), to: eventsURL(month: month))
    }

    public func appendSongs(_ songs: [StatisticsSongInfo]) throws {
        guard !songs.isEmpty else { return }
        _ = try append(try StatisticsJSONLines.encode(songs), to: songsURL)
    }

    private func append(_ data: Data, to url: URL) throws -> UInt64 {
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var payload = data
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1)?.first != UInt8(ascii: "\n") {
                payload = Data([UInt8(ascii: "\n")]) + data
            }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: payload)
        try handle.synchronize()
        return end + UInt64(payload.count)
    }

    public func read(month: String, from offset: UInt64 = 0) -> [ListeningEventRecord] {
        guard let handle = try? FileHandle(forReadingFrom: eventsURL(month: month)) else { return [] }
        defer { try? handle.close() }
        if offset > 0 { try? handle.seek(toOffset: offset) }
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return [] }
        return StatisticsJSONLines.decode(ListeningEventRecord.self, from: data)
    }

    public func readSongs() -> (songs: [String: StatisticsSongInfo], lines: Int) {
        guard let data = try? Data(contentsOf: songsURL) else { return ([:], 0) }
        let all = StatisticsJSONLines.decode(StatisticsSongInfo.self, from: data)
        var songs: [String: StatisticsSongInfo] = [:]
        songs.reserveCapacity(all.count)
        for info in all { songs[info.videoId] = info }
        return (songs, all.count)
    }

    public func rewriteSongs(_ songs: [String: StatisticsSongInfo]) {
        guard let data = try? StatisticsJSONLines.encode(songs.keys.sorted().compactMap { songs[$0] }) else { return }
        try? data.write(to: songsURL, options: .atomic)
    }

    public func totalBytes() -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.reduce(Int64(0)) { $0 + Int64(size(of: directory.appendingPathComponent($1))) }
    }

    public func removeAll() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }
}
