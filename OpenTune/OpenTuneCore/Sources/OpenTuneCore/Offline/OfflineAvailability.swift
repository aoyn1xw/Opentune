import Foundation

public struct VerifiedLocalTrack: Codable, Hashable, Sendable, Identifiable {
    public var song: Song
    public var bytes: Int64
    public var isImported: Bool

    public var id: String { song.videoId }

    public init(song: Song, bytes: Int64, isImported: Bool = false) {
        self.song = song
        self.bytes = bytes
        self.isImported = isImported
    }
}

public enum OfflineAvailability {
    public static let minimumBytes: Int64 = DownloadValidator.minimumAudioBytes

    public static func incompleteIds(in jobs: some Sequence<DownloadJob>) -> Set<String> {
        var ids = Set<String>()
        for job in jobs where job.state != .completed && job.state != .cancelled {
            ids.insert(job.videoId)
        }
        return ids
    }

    public static func verify(
        downloads: [DownloadedSong],
        downloadsFolder: URL,
        imported: [Song] = [],
        importedFolder: URL? = nil,
        incompleteIds: Set<String> = [],
        fileManager: FileManager = .default
    ) -> [VerifiedLocalTrack] {
        var seen = Set<String>()
        var verified: [VerifiedLocalTrack] = []
        verified.reserveCapacity(downloads.count + imported.count)

        for item in downloads {
            let id = item.song.videoId
            guard !id.isEmpty, !item.fileName.isEmpty, !incompleteIds.contains(id), !seen.contains(id) else { continue }
            let url = downloadsFolder.appendingPathComponent(item.fileName)
            guard url.pathExtension != "part", let size = fileSize(at: url, fileManager: fileManager), size >= minimumBytes else { continue }
            if item.bytes > 0, size != item.bytes { continue }
            seen.insert(id)
            verified.append(VerifiedLocalTrack(song: item.song, bytes: size))
        }

        if let importedFolder {
            for song in imported {
                guard let fileName = song.localFileName, !fileName.isEmpty, !song.videoId.isEmpty, !seen.contains(song.videoId) else { continue }
                let url = importedFolder.appendingPathComponent(fileName)
                guard let size = fileSize(at: url, fileManager: fileManager), size >= minimumBytes else { continue }
                seen.insert(song.videoId)
                verified.append(VerifiedLocalTrack(song: song, bytes: size, isImported: true))
            }
        }
        return verified
    }

    public static func fingerprint(of tracks: [VerifiedLocalTrack]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ bytes: some Sequence<UInt8>) {
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        for track in tracks.sorted(by: { $0.song.videoId < $1.song.videoId }) {
            mix(track.song.videoId.utf8)
            mix([0])
            withUnsafeBytes(of: track.bytes.littleEndian) { mix($0) }
        }
        return "\(tracks.count)-\(String(hash, radix: 16))"
    }

    private static func fileSize(at url: URL, fileManager: FileManager) -> Int64? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular else { return nil }
        return (attributes[.size] as? NSNumber)?.int64Value
    }
}

public struct SeededRandomNumberGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed &+ 0x9e37_79b9_7f4a_7c15
    }

    public mutating func next() -> UInt64 {
        state = state &+ 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    public static func seed(from text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
