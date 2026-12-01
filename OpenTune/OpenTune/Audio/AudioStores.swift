import AVFoundation
import Foundation
import OpenTuneCore

enum AudioDocumentFile {
    static func url(folder: String, file: String) -> URL {
        let directory = OpenTuneCacheLocations.authoritativeRoot.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(file)
    }

    static func read<Value: Decodable & Sendable>(_ type: Value.Type, from url: URL) async -> Value? {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Value.self, from: data)
        }.value
    }

    @MainActor private static var writeChain: Task<Void, Never>?

    @MainActor
    static func write<Value: Encodable & Sendable>(_ value: Value, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let previous = writeChain
        // Chain writes so two quick edits can never land on disk out of order.
        writeChain = Task {
            await previous?.value
            await Task.detached(priority: .utility) {
                try? data.write(to: url, options: .atomic)
            }.value
        }
    }
}

struct AudioOutputRoute: Hashable, Sendable {
    var key: String
    var name: String
    var portType: String

    static var current: AudioOutputRoute? {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return nil }
        return AudioOutputRoute(
            key: AudioRouteAssignment.key(uid: output.uid, portType: output.portType.rawValue),
            name: output.portName,
            portType: output.portType.rawValue
        )
    }

    static func symbol(forPortType type: String) -> String {
        switch AVAudioSession.Port(rawValue: type) {
        case .builtInSpeaker, .builtInReceiver: return "iphone"
        case .headphones: return "headphones"
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return "airpods.gen3"
        case .airPlay: return "airplayaudio"
        case .carAudio: return "car"
        case .HDMI: return "tv"
        case .usbAudio, .lineOut: return "cable.connector"
        default: return "hifispeaker"
        }
    }
}

@MainActor
final class AudioProfileStore: ObservableObject {
    static let shared = AudioProfileStore()

    @Published private(set) var library = AudioProfileLibrary()
    @Published private(set) var isLoaded = false
    private var loadTask: Task<Void, Never>?
    private let url = AudioDocumentFile.url(folder: "AudioProfiles", file: "profiles.json")

    func loadIfNeeded() async {
        if isLoaded { return }
        if let loadTask { return await loadTask.value }
        let task = Task { [url] in
            let loaded = await AudioDocumentFile.read(AudioProfileLibrary.self, from: url)
            self.library = loaded ?? AudioProfileLibrary()
            self.isLoaded = true
        }
        loadTask = task
        await task.value
    }

    private func mutate(_ change: (inout AudioProfileLibrary) -> Void) {
        guard isLoaded else { return }
        var copy = library
        change(&copy)
        guard copy != library else { return }
        library = copy
        AudioDocumentFile.write(copy, to: url)
    }

    @discardableResult
    func save(_ profile: AudioEffectsProfile, name: String) -> AudioEffectsProfile? {
        var saved: AudioEffectsProfile?
        mutate { saved = $0.save(profile, name: name, newId: "profile-\(UUID().uuidString.prefix(8).lowercased())") }
        return saved
    }

    func update(_ id: String, with profile: AudioEffectsProfile) { mutate { $0.update(id, with: profile) } }
    func rename(_ id: String, to name: String) { mutate { $0.rename(id, to: name) } }
    func duplicate(_ id: String) { mutate { $0.duplicate(id, newId: "profile-\(UUID().uuidString.prefix(8).lowercased())") } }
    func delete(_ id: String) { mutate { $0.delete(id) } }

    func assign(profileId: String?, to route: AudioOutputRoute) {
        mutate { $0.assign(profileId: profileId, routeKey: route.key, routeName: route.name, portType: route.portType) }
    }

    func removeAssignment(routeKey: String) {
        mutate { $0.assignments.removeAll { $0.routeKey == routeKey } }
    }
}

@MainActor
final class TransitionStore: ObservableObject {
    static let shared = TransitionStore()

    @Published private(set) var library = TransitionLibrary()
    @Published private(set) var isLoaded = false
    private var loadTask: Task<Void, Never>?
    private let url = AudioDocumentFile.url(folder: "Transitions", file: "transitions.json")

    func loadIfNeeded() async {
        if isLoaded { return }
        if let loadTask { return await loadTask.value }
        let task = Task { [url] in
            let loaded = await AudioDocumentFile.read(TransitionLibrary.self, from: url)
            self.library = loaded ?? TransitionLibrary()
            self.isLoaded = true
        }
        loadTask = task
        await task.value
    }

    private func mutate(_ change: (inout TransitionLibrary) -> Void) {
        guard isLoaded else { return }
        var copy = library
        change(&copy)
        guard copy != library else { return }
        library = copy
        AudioDocumentFile.write(copy, to: url)
    }

    func profile(outgoing: String, incoming: String?, default fallback: TransitionProfile) -> TransitionProfile {
        guard let incoming else { return fallback }
        return library.profile(outgoing: outgoing, incoming: incoming, default: fallback)
    }

    func override(outgoing: String, incoming: String) -> TransitionProfile? {
        library.overrides[TransitionProfile.pairKey(outgoing: outgoing, incoming: incoming)]
    }

    func setOverride(_ profile: TransitionProfile?, outgoing: String, incoming: String) {
        mutate { $0.overrides[TransitionProfile.pairKey(outgoing: outgoing, incoming: incoming)] = profile?.clamped() }
    }

    func removeOverride(key: String) { mutate { $0.overrides[key] = nil } }

    func savePreset(name: String, profile: TransitionProfile) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutate {
            $0.presets.append(TransitionPreset(
                id: "transition-custom-\(UUID().uuidString.prefix(8).lowercased())", name: trimmed, profile: profile.clamped()
            ))
        }
    }

    func deletePreset(_ id: String) { mutate { $0.presets.removeAll { $0.id == id } } }
}

@MainActor
final class SectionRepeatStore {
    static let shared = SectionRepeatStore()

    private var sections: [String: SavedRepeatSections]?
    private var loadTask: Task<[String: SavedRepeatSections], Never>?
    private let url = AudioDocumentFile.url(folder: "SectionRepeat", file: "sections.json")

    private func loaded() async -> [String: SavedRepeatSections] {
        if let sections { return sections }
        if let loadTask { return await loadTask.value }
        let task = Task { [url] in await AudioDocumentFile.read([String: SavedRepeatSections].self, from: url) ?? [:] }
        loadTask = task
        let value = await task.value
        if sections == nil { sections = value }
        return sections ?? value
    }

    func sections(for videoId: String) async -> SavedRepeatSections {
        await loaded()[videoId] ?? SavedRepeatSections()
    }

    func set(_ saved: SavedRepeatSections, for videoId: String) async {
        var all = await loaded()
        all[videoId] = saved.sections.isEmpty ? nil : saved
        sections = all
        AudioDocumentFile.write(all, to: url)
    }
}
