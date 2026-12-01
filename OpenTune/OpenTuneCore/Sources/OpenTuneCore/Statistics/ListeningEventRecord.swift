import Foundation

public enum StatisticsKeys {
    public static func artist(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func album(id: String?, name: String?, artist: String) -> String? {
        if let id, !id.isEmpty { return id }
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return "name:\(self.artist(artist))|\(name.lowercased())"
    }

    public static func genre(_ name: String?) -> String? {
        guard let key = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty else { return nil }
        return key
    }

    public static func importedID(videoId: String, playedAt: Date) -> UUID {
        let text = "\(videoId)|\(Int64((playedAt.timeIntervalSince1970 * 1_000).rounded()))"
        let high = fnv(text, seed: 0xcbf2_9ce4_8422_2325)
        let low = fnv(text, seed: 0x8422_2325_cbf2_9ce4)
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<8 {
            bytes[index] = UInt8(truncatingIfNeeded: high >> UInt64(8 * (7 - index)))
            bytes[index + 8] = UInt8(truncatingIfNeeded: low >> UInt64(8 * (7 - index)))
        }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    public static func fnv(_ text: String, seed: UInt64 = 0xcbf2_9ce4_8422_2325) -> UInt64 {
        var hash = seed
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

public struct StatisticsSongInfo: Codable, Hashable, Sendable {
    public var videoId: String
    public var title: String
    public var artist: String
    public var album: String?
    public var artistId: String?
    public var albumId: String?
    public var genre: String?
    public var year: Int?
    public var thumbnail: String?
    public var durationText: String?
    public var localFileName: String?
    public var isVideo: Bool
    public var isExplicit: Bool?

    enum CodingKeys: String, CodingKey {
        case videoId = "v", title = "t", artist = "a", album = "al", artistId = "ai", albumId = "ali"
        case genre = "g", year = "y", thumbnail = "th", durationText = "d", localFileName = "lf"
        case isVideo = "iv", isExplicit = "ie"
    }

    public init(_ song: Song) {
        videoId = song.videoId
        title = song.title
        artist = song.artist
        album = song.albumName
        artistId = song.artistId
        albumId = song.albumId
        genre = song.genre
        year = song.releaseYear
        thumbnail = song.thumbnailUrl
        durationText = song.durationText
        localFileName = song.localFileName
        isVideo = song.isVideo
        isExplicit = song.isExplicit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try c.decode(String.self, forKey: .videoId)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album)
        artistId = try c.decodeIfPresent(String.self, forKey: .artistId)
        albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        thumbnail = try c.decodeIfPresent(String.self, forKey: .thumbnail)
        durationText = try c.decodeIfPresent(String.self, forKey: .durationText)
        localFileName = try c.decodeIfPresent(String.self, forKey: .localFileName)
        isVideo = try c.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        isExplicit = try c.decodeIfPresent(Bool.self, forKey: .isExplicit)
    }

    public static func unknown(_ videoId: String) -> StatisticsSongInfo {
        StatisticsSongInfo(Song(videoId: videoId, title: "Unknown song", artist: ""))
    }

    public var song: Song {
        Song(
            videoId: videoId, title: title, artist: artist, thumbnailUrl: thumbnail, durationText: durationText,
            artistId: artistId, albumId: albumId, albumName: album, isVideo: isVideo, isExplicit: isExplicit,
            localFileName: localFileName, genre: genre, releaseYear: year
        )
    }

    public var artistKey: String { StatisticsKeys.artist(artist) }
    public var albumKey: String? { StatisticsKeys.album(id: albumId, name: album, artist: artist) }
    public var genreKey: String? { StatisticsKeys.genre(genre) }
}

public struct ListeningEventRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var videoId: String
    public var startedAt: Date
    public var endedAt: Date
    public var listenedMs: Int64?
    public var trackDurationMs: Int64
    public var completed: Bool?
    public var skipped: Bool
    public var countsAsPlay: Bool
    public var endReason: String?
    public var wasShuffled: Bool
    public var isOffline: Bool
    public var tzOffset: Int
    public var imported: Bool
    public var newSession: Bool
    public var continues: UUID?
    public var skipDelta: Int?

    enum CodingKeys: String, CodingKey {
        case id = "i", videoId = "v", startedAt = "s", endedAt = "e", listenedMs = "l", trackDurationMs = "d"
        case completed = "c", skipped = "k", countsAsPlay = "p", endReason = "r", wasShuffled = "sh"
        case isOffline = "o", tzOffset = "z", imported = "im", newSession = "n", continues = "co", skipDelta = "sd"
    }

    public init(
        id: UUID, videoId: String, startedAt: Date, endedAt: Date, listenedMs: Int64?, trackDurationMs: Int64,
        completed: Bool?, skipped: Bool, countsAsPlay: Bool, endReason: String?, wasShuffled: Bool, isOffline: Bool,
        tzOffset: Int, imported: Bool = false, newSession: Bool = false, continues: UUID? = nil, skipDelta: Int? = nil
    ) {
        self.id = id
        self.videoId = videoId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.listenedMs = listenedMs
        self.trackDurationMs = trackDurationMs
        self.completed = completed
        self.skipped = skipped
        self.countsAsPlay = countsAsPlay
        self.endReason = endReason
        self.wasShuffled = wasShuffled
        self.isOffline = isOffline
        self.tzOffset = tzOffset
        self.imported = imported
        self.newSession = newSession
        self.continues = continues
        self.skipDelta = skipDelta
    }

    public init(session: ListeningSession, tzOffset: Int, newSession: Bool) {
        self.init(
            id: session.id, videoId: session.song.videoId, startedAt: session.startedAt, endedAt: session.endedAt,
            listenedMs: session.listenedMs, trackDurationMs: session.trackDurationMs, completed: session.isCompleted,
            skipped: session.isSkip, countsAsPlay: session.countsAsPlay, endReason: session.endReason.rawValue,
            wasShuffled: session.wasShuffled, isOffline: session.isOffline, tzOffset: tzOffset, newSession: newSession
        )
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        videoId = try c.decode(String.self, forKey: .videoId)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt) ?? startedAt
        listenedMs = try c.decodeIfPresent(Int64.self, forKey: .listenedMs)
        trackDurationMs = try c.decodeIfPresent(Int64.self, forKey: .trackDurationMs) ?? 0
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed)
        skipped = try c.decodeIfPresent(Bool.self, forKey: .skipped) ?? false
        countsAsPlay = try c.decodeIfPresent(Bool.self, forKey: .countsAsPlay) ?? false
        endReason = try c.decodeIfPresent(String.self, forKey: .endReason)
        wasShuffled = try c.decodeIfPresent(Bool.self, forKey: .wasShuffled) ?? false
        isOffline = try c.decodeIfPresent(Bool.self, forKey: .isOffline) ?? false
        tzOffset = try c.decodeIfPresent(Int.self, forKey: .tzOffset) ?? 0
        imported = try c.decodeIfPresent(Bool.self, forKey: .imported) ?? false
        newSession = try c.decodeIfPresent(Bool.self, forKey: .newSession) ?? false
        continues = try c.decodeIfPresent(UUID.self, forKey: .continues)
        skipDelta = try c.decodeIfPresent(Int.self, forKey: .skipDelta)
    }

    public var day: Int { StatisticsDay.day(of: startedAt, offset: tzOffset) }
    public var hour: Int { StatisticsDay.hour(of: startedAt, offset: tzOffset) }
    public var monthKey: String { StatisticsDay.monthKey(day) }
}

public enum StatisticsJSONLines {
    private static let newline = UInt8(ascii: "\n")
    private static let open = UInt8(ascii: "{")
    private static let close = UInt8(ascii: "}")

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    public static func encode<T: Encodable>(_ values: [T]) throws -> Data {
        let encoder = encoder()
        var data = Data()
        for value in values {
            data.append(try encoder.encode(value))
            data.append(newline)
        }
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> [T] {
        let lines = data.split(separator: newline, omittingEmptySubsequences: true).filter {
            $0.first == open && $0.last == close
        }
        guard !lines.isEmpty else { return [] }
        let decoder = decoder()
        var joined = Data(capacity: data.count + 2)
        joined.append(UInt8(ascii: "["))
        for (index, line) in lines.enumerated() {
            if index > 0 { joined.append(UInt8(ascii: ",")) }
            joined.append(line)
        }
        joined.append(UInt8(ascii: "]"))
        if let all = try? decoder.decode([T].self, from: joined) { return all }
        return lines.compactMap { try? decoder.decode(T.self, from: Data($0)) }
    }
}
