import Foundation

public enum MotionArtworkPreference: String, Codable, CaseIterable, Sendable {
    case off
    case wifiOnly
    case always

    public static let storageKey = "appearance.motionArtwork"
    public static let standard = MotionArtworkPreference.wifiOnly

    public init(stored: String?) {
        self = stored.flatMap(MotionArtworkPreference.init(rawValue:)) ?? .standard
    }

    public var isEnabled: Bool { self != .off }
}

public enum MotionArtworkSource: String, Codable, CaseIterable, Sendable {
    case userSupplied
    case embedded
}

public enum MotionArtworkPauseReason: String, Codable, CaseIterable, Sendable {
    case preferenceOff
    case reduceMotion
    case videoAutoplayOff
    case lowPowerMode
    case thermalPressure
    case memoryPressure
    case notVisible
    case covered
    case sceneInactive
}

public struct MotionArtworkEnvironment: Equatable, Sendable {
    public var preference: MotionArtworkPreference
    public var reduceMotion: Bool
    public var videoAutoplayEnabled: Bool
    public var lowPowerMode: Bool
    public var thermalStateRaw: Int
    public var memoryPressured: Bool
    public var isVisible: Bool
    public var isCovered: Bool
    public var isSceneActive: Bool

    public init(
        preference: MotionArtworkPreference = .standard,
        reduceMotion: Bool = false,
        videoAutoplayEnabled: Bool = true,
        lowPowerMode: Bool = false,
        thermalStateRaw: Int = 0,
        memoryPressured: Bool = false,
        isVisible: Bool = true,
        isCovered: Bool = false,
        isSceneActive: Bool = true
    ) {
        self.preference = preference
        self.reduceMotion = reduceMotion
        self.videoAutoplayEnabled = videoAutoplayEnabled
        self.lowPowerMode = lowPowerMode
        self.thermalStateRaw = thermalStateRaw
        self.memoryPressured = memoryPressured
        self.isVisible = isVisible
        self.isCovered = isCovered
        self.isSceneActive = isSceneActive
    }
}

public struct MotionArtworkRenderSize: Equatable, Sendable {
    public var side: Int
    public var scale: Double
    public var needsTranscode: Bool
}

public enum MotionArtworkPolicy {
    public static let maximumLoopSeconds: Double = 30
    public static let minimumLoopSeconds: Double = 0.5
    public static let maximumRenderSide = 1024
    public static let minimumRenderSide = 96
    public static let maximumFrameRate: Double = 30
    public static let maximumSourceBytes: Int64 = 2_000_000_000
    public static let cacheByteLimit: Int64 = 256 * 1024 * 1024
    public static let negativeTTL: TimeInterval = 7 * 24 * 60 * 60
    public static let maximumNegativeEntries = 2_000
    public static let seriousThermalStateRaw = 2

    public static func pauseReason(_ environment: MotionArtworkEnvironment) -> MotionArtworkPauseReason? {
        if !environment.preference.isEnabled { return .preferenceOff }
        if environment.reduceMotion { return .reduceMotion }
        if !environment.videoAutoplayEnabled { return .videoAutoplayOff }
        if environment.lowPowerMode { return .lowPowerMode }
        if environment.thermalStateRaw >= seriousThermalStateRaw { return .thermalPressure }
        if environment.memoryPressured { return .memoryPressure }
        if !environment.isVisible { return .notVisible }
        if environment.isCovered { return .covered }
        if !environment.isSceneActive { return .sceneInactive }
        return nil
    }

    public static func canPlay(_ environment: MotionArtworkEnvironment) -> Bool {
        pauseReason(environment) == nil
    }

    public static func keepsPlayerWhilePaused(_ reason: MotionArtworkPauseReason?) -> Bool {
        reason == .sceneInactive
    }

    public static func canDiscover(preference: MotionArtworkPreference, requiresNetwork: Bool, network: NetworkStatus) -> Bool {
        guard preference.isEnabled else { return false }
        guard requiresNetwork else { return true }
        guard network.isConnected, !network.isConstrained else { return false }
        switch preference {
        case .off: return false
        case .always: return true
        case .wifiOnly: return !network.isExpensive && (network.connectionType == .wifi || network.connectionType == .wired)
        }
    }

    public static func canExtractEmbedded(lowPowerMode: Bool, thermalStateRaw: Int, memoryPressured: Bool) -> Bool {
        !lowPowerMode && !memoryPressured && thermalStateRaw < seriousThermalStateRaw
    }

    public static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if pendingSpace, !scalars.isEmpty { scalars.append(" ") }
                pendingSpace = false
                scalars.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return String(scalars)
    }

    public static func primaryArtist(_ artist: String) -> String {
        var name = artist
        for separator in [",", "&", " feat.", " feat ", " ft.", " ft ", " featuring ", " x ", ";", "•"] {
            if let range = name.range(of: separator, options: .caseInsensitive) {
                let head = String(name[..<range.lowerBound])
                if !normalize(head).isEmpty { name = head }
            }
        }
        return normalize(name)
    }

    public static func songKey(_ videoId: String) -> String? {
        let id = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : "song:\(id)"
    }

    public static func albumKey(albumId: String?) -> String? {
        guard let id = albumId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return "album:\(id)"
    }

    public static func albumNameKey(artist: String, album: String?) -> String? {
        guard let album else { return nil }
        let title = normalize(album)
        let name = primaryArtist(artist)
        guard !title.isEmpty, !name.isEmpty else { return nil }
        return "albumname:\(name)|\(title)"
    }

    public static func lookupKeys(for song: Song) -> [String] {
        unique([songKey(song.videoId), albumKey(albumId: song.albumId), albumNameKey(artist: song.artist, album: song.albumName)])
    }

    public static func albumKeys(browseId: String?, title: String?, songs: [Song]) -> [String] {
        var keys: [String?] = [albumKey(albumId: browseId)]
        for song in songs {
            keys.append(albumKey(albumId: song.albumId))
            keys.append(albumNameKey(artist: song.artist, album: song.albumName))
        }
        if let first = songs.first {
            keys.append(albumNameKey(artist: first.artist, album: title))
        }
        return unique(keys)
    }

    public static func cacheKey(source: MotionArtworkSource, identifier: String, fingerprint: String = "") -> String {
        "\(source.rawValue)-\(stableHash("\(identifier)\u{1F}\(fingerprint)"))"
    }

    public static func fingerprint(byteCount: Int64, modifiedAt: Date?) -> String {
        "\(byteCount)-\(Int64((modifiedAt?.timeIntervalSince1970 ?? 0).rounded()))"
    }

    public static func artworkID(assetID: String) -> String {
        "opentune.motion.\(assetID)"
    }

    public static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    public static func loopDuration(assetSeconds: Double) -> Double? {
        guard assetSeconds.isFinite, assetSeconds >= minimumLoopSeconds else { return nil }
        return min(assetSeconds, maximumLoopSeconds)
    }

    public static func isMoving(frameCount: Int, seconds: Double) -> Bool {
        frameCount > 1 && loopDuration(assetSeconds: seconds) != nil
    }

    public static func frameRate(nominal: Double) -> Double {
        guard nominal.isFinite, nominal > 0 else { return maximumFrameRate }
        return min(nominal, maximumFrameRate)
    }

    public static func renderSize(width: Double, height: Double, maximumSide: Int = maximumRenderSide) -> MotionArtworkRenderSize? {
        guard width.isFinite, height.isFinite else { return nil }
        let shortest = min(width, height)
        guard shortest >= Double(minimumRenderSide) else { return nil }
        var side = Int(min(shortest, Double(maximumSide)).rounded(.down))
        side -= side % 2
        return MotionArtworkRenderSize(
            side: side,
            scale: Double(side) / shortest,
            needsTranscode: abs(width - height) > 1 || Double(side) < shortest
        )
    }

    public static func isNegativeEntryValid(recordedAt: Date, now: Date, ttl: TimeInterval = negativeTTL) -> Bool {
        let age = now.timeIntervalSince(recordedAt)
        return age >= 0 && age < ttl
    }

    private static func unique(_ keys: [String?]) -> [String] {
        var seen = Set<String>()
        return keys.compactMap { $0 }.filter { seen.insert($0).inserted }
    }
}

public struct MotionArtworkNegativeCache: Codable, Equatable, Sendable {
    public var entries: [String: Date]

    public init(entries: [String: Date] = [:]) {
        self.entries = entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = try container.decodeIfPresent([String: Date].self, forKey: .entries) ?? [:]
    }

    public func isKnownMissing(_ key: String, now: Date = Date(), ttl: TimeInterval = MotionArtworkPolicy.negativeTTL) -> Bool {
        entries[key].map { MotionArtworkPolicy.isNegativeEntryValid(recordedAt: $0, now: now, ttl: ttl) } ?? false
    }

    public mutating func record(_ key: String, now: Date = Date()) {
        entries[key] = now
        prune(now: now)
    }

    public mutating func forget(_ key: String) {
        entries[key] = nil
    }

    public mutating func prune(
        now: Date = Date(),
        ttl: TimeInterval = MotionArtworkPolicy.negativeTTL,
        limit: Int = MotionArtworkPolicy.maximumNegativeEntries
    ) {
        entries = entries.filter { MotionArtworkPolicy.isNegativeEntryValid(recordedAt: $0.value, now: now, ttl: ttl) }
        guard entries.count > limit else { return }
        let keep = entries.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit)
        entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }
}

public struct MotionArtworkRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var keys: [String]
    public var title: String
    public var videoFileName: String
    public var previewFileName: String?
    public var durationSeconds: Double
    public var pixelSide: Int
    public var byteCount: Int64
    public var addedAt: Date

    public init(
        id: String, keys: [String], title: String, videoFileName: String, previewFileName: String?,
        durationSeconds: Double, pixelSide: Int, byteCount: Int64, addedAt: Date
    ) {
        self.id = id
        self.keys = keys
        self.title = title
        self.videoFileName = videoFileName
        self.previewFileName = previewFileName
        self.durationSeconds = durationSeconds
        self.pixelSide = pixelSide
        self.byteCount = byteCount
        self.addedAt = addedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        keys = try container.decodeIfPresent([String].self, forKey: .keys) ?? []
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        videoFileName = try container.decode(String.self, forKey: .videoFileName)
        previewFileName = try container.decodeIfPresent(String.self, forKey: .previewFileName)
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        pixelSide = try container.decodeIfPresent(Int.self, forKey: .pixelSide) ?? 0
        byteCount = try container.decodeIfPresent(Int64.self, forKey: .byteCount) ?? 0
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? .distantPast
    }
}

public struct MotionArtworkIndex: Codable, Equatable, Sendable {
    public var records: [MotionArtworkRecord]

    public init(records: [MotionArtworkRecord] = []) {
        self.records = records
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        records = try container.decodeIfPresent([MotionArtworkRecord].self, forKey: .records) ?? []
    }

    public func record(matching keys: [String]) -> MotionArtworkRecord? {
        for key in keys {
            if let match = records.first(where: { $0.keys.contains(key) }) { return match }
        }
        return nil
    }

    @discardableResult
    public mutating func insert(_ record: MotionArtworkRecord) -> [MotionArtworkRecord] {
        let replaced = remove(keys: record.keys)
        records.append(record)
        return replaced
    }

    @discardableResult
    public mutating func remove(keys: [String]) -> [MotionArtworkRecord] {
        let target = Set(keys)
        let removed = records.filter { !target.isDisjoint(with: $0.keys) }
        records.removeAll { !target.isDisjoint(with: $0.keys) }
        return removed
    }
}
