import Foundation

public enum ReverbSpace: String, Codable, CaseIterable, Sendable, Identifiable {
    case smallRoom, mediumRoom, largeRoom, mediumHall, largeHall, plate, cathedral

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smallRoom: return "Small Room"
        case .mediumRoom: return "Medium Room"
        case .largeRoom: return "Large Room"
        case .mediumHall: return "Medium Hall"
        case .largeHall: return "Large Hall"
        case .plate: return "Plate"
        case .cathedral: return "Cathedral"
        }
    }
}

public struct AudioEffectsProfile: Codable, Hashable, Identifiable, Sendable {
    public static let bandCount = 10
    public static let bandFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let bandGainRange: ClosedRange<Float> = -12...12
    public static let shelfRange: ClosedRange<Float> = 0...12
    public static let presenceRange: ClosedRange<Float> = 0...9
    public static let widthRange: ClosedRange<Float> = 0...2
    public static let outputGainRange: ClosedRange<Float> = -12...12
    public static let bassFrequency: Float = 110
    public static let trebleFrequency: Float = 8000
    public static let presenceFrequency: Float = 3000
    public static let workingId = "profile-current"

    public var id: String
    public var name: String
    public var equalizerEnabled: Bool
    public var equalizerPresetId: String
    public var preampDb: Float
    public var bands: [Float]
    public var bassDb: Float
    public var trebleDb: Float
    public var vocalPresenceDb: Float
    public var stereoWidth: Float
    public var balance: Float
    public var monoAudio: Bool
    public var compression: Float
    public var reverbMix: Float
    public var reverbSpace: ReverbSpace
    public var outputGainDb: Float
    public var clippingProtection: Bool

    public init(
        id: String = AudioEffectsProfile.workingId,
        name: String = "Current Settings",
        equalizerEnabled: Bool = false,
        equalizerPresetId: String = "eq-flat",
        preampDb: Float = 0,
        bands: [Float] = Array(repeating: 0, count: AudioEffectsProfile.bandCount),
        bassDb: Float = 0,
        trebleDb: Float = 0,
        vocalPresenceDb: Float = 0,
        stereoWidth: Float = 1,
        balance: Float = 0,
        monoAudio: Bool = false,
        compression: Float = 0,
        reverbMix: Float = 0,
        reverbSpace: ReverbSpace = .mediumRoom,
        outputGainDb: Float = 0,
        clippingProtection: Bool = true
    ) {
        self.id = id
        self.name = name
        self.equalizerEnabled = equalizerEnabled
        self.equalizerPresetId = equalizerPresetId
        self.preampDb = preampDb
        self.bands = bands
        self.bassDb = bassDb
        self.trebleDb = trebleDb
        self.vocalPresenceDb = vocalPresenceDb
        self.stereoWidth = stereoWidth
        self.balance = balance
        self.monoAudio = monoAudio
        self.compression = compression
        self.reverbMix = reverbMix
        self.reverbSpace = reverbSpace
        self.outputGainDb = outputGainDb
        self.clippingProtection = clippingProtection
        self = clamped()
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, equalizerEnabled, equalizerPresetId, preampDb, bands, bassDb, trebleDb, vocalPresenceDb
        case stereoWidth, balance, monoAudio, compression, reverbMix, reverbSpace, outputGainDb, clippingProtection
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.workingId
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Current Settings"
        equalizerEnabled = try c.decodeIfPresent(Bool.self, forKey: .equalizerEnabled) ?? false
        equalizerPresetId = try c.decodeIfPresent(String.self, forKey: .equalizerPresetId) ?? "eq-flat"
        preampDb = try c.decodeIfPresent(Float.self, forKey: .preampDb) ?? 0
        bands = try c.decodeIfPresent([Float].self, forKey: .bands) ?? []
        bassDb = try c.decodeIfPresent(Float.self, forKey: .bassDb) ?? 0
        trebleDb = try c.decodeIfPresent(Float.self, forKey: .trebleDb) ?? 0
        vocalPresenceDb = try c.decodeIfPresent(Float.self, forKey: .vocalPresenceDb) ?? 0
        stereoWidth = try c.decodeIfPresent(Float.self, forKey: .stereoWidth) ?? 1
        balance = try c.decodeIfPresent(Float.self, forKey: .balance) ?? 0
        monoAudio = try c.decodeIfPresent(Bool.self, forKey: .monoAudio) ?? false
        compression = try c.decodeIfPresent(Float.self, forKey: .compression) ?? 0
        reverbMix = try c.decodeIfPresent(Float.self, forKey: .reverbMix) ?? 0
        reverbSpace = (try? c.decodeIfPresent(ReverbSpace.self, forKey: .reverbSpace)) ?? .mediumRoom
        outputGainDb = try c.decodeIfPresent(Float.self, forKey: .outputGainDb) ?? 0
        clippingProtection = try c.decodeIfPresent(Bool.self, forKey: .clippingProtection) ?? true
        self = clamped()
    }

    public static let neutral = AudioEffectsProfile()

    public static func normalizedBands(_ bands: [Float]) -> [Float] {
        var result = Array(repeating: Float(0), count: bandCount)
        for i in 0..<min(bandCount, bands.count) where bands[i].isFinite {
            result[i] = min(max(bands[i], bandGainRange.lowerBound), bandGainRange.upperBound)
        }
        return result
    }

    private static func clamp(_ value: Float, _ range: ClosedRange<Float>, fallback: Float) -> Float {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }

    public func clamped() -> AudioEffectsProfile {
        var p = self
        p.preampDb = Self.clamp(preampDb, Self.bandGainRange, fallback: 0)
        p.bands = Self.normalizedBands(bands)
        p.bassDb = Self.clamp(bassDb, Self.shelfRange, fallback: 0)
        p.trebleDb = Self.clamp(trebleDb, Self.shelfRange, fallback: 0)
        p.vocalPresenceDb = Self.clamp(vocalPresenceDb, Self.presenceRange, fallback: 0)
        p.stereoWidth = Self.clamp(stereoWidth, Self.widthRange, fallback: 1)
        p.balance = Self.clamp(balance, -1...1, fallback: 0)
        p.compression = Self.clamp(compression, 0...1, fallback: 0)
        p.reverbMix = Self.clamp(reverbMix, 0...1, fallback: 0)
        p.outputGainDb = Self.clamp(outputGainDb, Self.outputGainRange, fallback: 0)
        return p
    }

    public var equalizerIsShaping: Bool {
        equalizerEnabled && (preampDb != 0 || bands.contains { $0 != 0 })
    }

    public var isNeutral: Bool {
        !equalizerIsShaping && bassDb == 0 && trebleDb == 0 && vocalPresenceDb == 0 && stereoWidth == 1
            && balance == 0 && !monoAudio && compression == 0 && reverbMix == 0 && outputGainDb == 0
    }

    public func sameSound(as other: AudioEffectsProfile) -> Bool {
        var a = self
        var b = other
        a.id = ""; b.id = ""
        a.name = ""; b.name = ""
        return a == b
    }

    public func applying(_ preset: EqualizerPreset) -> AudioEffectsProfile {
        var p = self
        p.equalizerPresetId = preset.id
        p.preampDb = preset.preampDb
        p.bands = preset.bands
        return p.clamped()
    }

    public func resettingEffects() -> AudioEffectsProfile {
        AudioEffectsProfile(id: id, name: name)
    }

    public static func migrated(
        eqEnabled: Bool?, preampDb: Float?, bands: [Float]?, presetId: String?, balance: Float?, mono: Bool?
    ) -> AudioEffectsProfile {
        AudioEffectsProfile(
            equalizerEnabled: eqEnabled ?? false,
            equalizerPresetId: presetId ?? "eq-flat",
            preampDb: preampDb ?? 0,
            bands: bands ?? [],
            balance: balance ?? 0,
            monoAudio: mono ?? false
        )
    }
}

public struct AudioRouteAssignment: Codable, Hashable, Identifiable, Sendable {
    public var routeKey: String
    public var routeName: String
    public var portType: String
    public var profileId: String

    public var id: String { routeKey }

    public init(routeKey: String, routeName: String, portType: String, profileId: String) {
        self.routeKey = routeKey
        self.routeName = routeName
        self.portType = portType
        self.profileId = profileId
    }

    public static func key(uid: String, portType: String) -> String {
        uid.isEmpty ? portType : "\(portType)|\(uid)"
    }
}

public struct AudioProfileLibrary: Codable, Equatable, Sendable {
    public var profiles: [AudioEffectsProfile]
    public var assignments: [AudioRouteAssignment]

    public init(profiles: [AudioEffectsProfile] = [], assignments: [AudioRouteAssignment] = []) {
        self.profiles = profiles
        self.assignments = assignments
    }

    private enum CodingKeys: String, CodingKey { case profiles, assignments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([AudioEffectsProfile].self, forKey: .profiles) ?? []
        assignments = try c.decodeIfPresent([AudioRouteAssignment].self, forKey: .assignments) ?? []
    }

    public func profile(_ id: String) -> AudioEffectsProfile? { profiles.first { $0.id == id } }

    public func profile(forRoute key: String) -> AudioEffectsProfile? {
        assignments.first { $0.routeKey == key }.flatMap { profile($0.profileId) }
    }

    public func uniqueName(_ proposed: String, excluding id: String? = nil) -> String {
        let base = proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Profile" : proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = Set(profiles.filter { $0.id != id }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    @discardableResult
    public mutating func save(_ profile: AudioEffectsProfile, name: String, newId: String) -> AudioEffectsProfile {
        var saved = profile.clamped()
        saved.id = newId
        saved.name = uniqueName(name)
        profiles.append(saved)
        return saved
    }

    public mutating func update(_ id: String, with profile: AudioEffectsProfile) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        var updated = profile.clamped()
        updated.id = id
        updated.name = profiles[i].name
        profiles[i] = updated
    }

    public mutating func rename(_ id: String, to name: String) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = uniqueName(name, excluding: id)
    }

    @discardableResult
    public mutating func duplicate(_ id: String, newId: String) -> AudioEffectsProfile? {
        guard let source = profile(id) else { return nil }
        return save(source, name: "\(source.name) Copy", newId: newId)
    }

    public mutating func delete(_ id: String) {
        profiles.removeAll { $0.id == id }
        assignments.removeAll { $0.profileId == id }
    }

    public mutating func assign(profileId: String?, routeKey: String, routeName: String, portType: String) {
        assignments.removeAll { $0.routeKey == routeKey }
        guard let profileId, profile(profileId) != nil else { return }
        assignments.append(AudioRouteAssignment(routeKey: routeKey, routeName: routeName, portType: portType, profileId: profileId))
    }
}
