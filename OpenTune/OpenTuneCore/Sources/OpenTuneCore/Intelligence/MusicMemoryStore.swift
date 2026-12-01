import Foundation

public enum IntelligenceDocument {
    public static func load<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    public static func save<Value: Encodable>(_ value: Value, to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    public static func directory(_ name: String) -> URL {
        OpenTuneCacheLocations.authoritativeRoot.appendingPathComponent(name, isDirectory: true)
    }
}

public actor MusicMemoryStore {
    public static let shared = MusicMemoryStore()

    private struct Settings: Codable {
        var isEnabled = true
        var seededFromLibrary = false

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
            seededFromLibrary = try c.decodeIfPresent(Bool.self, forKey: .seededFromLibrary) ?? false
        }
    }

    private let customDirectory: URL?
    private let bus: ListeningEventBus
    private let debounce: Duration
    private var state = MusicMemorySnapshot.empty
    private var settings = Settings()
    private var loaded = false
    private var dirty = false
    private var attached = false
    private var saveTask: Task<Void, Never>?
    private var listenTask: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<MusicMemorySnapshot>.Continuation] = [:]
    private var recentSessionIds: [UUID] = []
    private var recentSessionIdSet: Set<UUID> = []
    private static let recentSessionLimit = 512
    public private(set) var revision = 0

    public init(directory: URL? = nil, bus: ListeningEventBus = .shared, debounce: Duration = .seconds(4)) {
        customDirectory = directory
        self.bus = bus
        self.debounce = debounce
    }

    private var directory: URL { customDirectory ?? IntelligenceDocument.directory("MusicMemory") }
    public var memoryFileURL: URL { directory.appendingPathComponent("memory.json") }
    private var settingsFileURL: URL { directory.appendingPathComponent("settings.json") }

    public nonisolated func start() {
        let stream = bus.events()
        Task(priority: .utility) { await self.attach(stream) }
    }

    private func attach(_ stream: AsyncStream<ListeningEvent>) {
        guard !attached else { return }
        attached = true
        listenTask = Task(priority: .utility) { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    public func stop() {
        listenTask?.cancel()
        listenTask = nil
        attached = false
    }

    public func snapshot() -> MusicMemorySnapshot {
        ensureLoaded()
        return state
    }

    public var isEnabled: Bool {
        ensureLoaded()
        return state.isEnabled
    }

    public var hasSeededFromLibrary: Bool {
        ensureLoaded()
        return settings.seededFromLibrary
    }

    public func updates() -> AsyncStream<MusicMemorySnapshot> {
        ensureLoaded()
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            observers[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    public func handle(_ event: ListeningEvent) {
        ensureLoaded()
        guard state.isEnabled else { return }
        let before = state.updatedAt
        let count = state.tracks.count
        switch event {
        case let .session(session):
            guard session.countsAsPlay || session.isSkip else { return }
            guard rememberSession(session.id) else { return }
            state.record(session)
        case let .likeChanged(song, liked, at):
            state.setLiked(liked, song: song, at: at)
        case let .historyCleared(at):
            state.clearListeningHistory(at: at)
        }
        guard state.updatedAt != before || state.tracks.count != count else { return }
        changed()
    }

    private func rememberSession(_ id: UUID) -> Bool {
        guard recentSessionIdSet.insert(id).inserted else { return false }
        recentSessionIds.append(id)
        let overflow = recentSessionIds.count - Self.recentSessionLimit
        if overflow > 0 {
            for removed in recentSessionIds.prefix(overflow) { recentSessionIdSet.remove(removed) }
            recentSessionIds.removeFirst(overflow)
        }
        return true
    }

    public func setEnabled(_ enabled: Bool) {
        ensureLoaded()
        guard state.isEnabled != enabled else { return }
        state.isEnabled = enabled
        settings.isEnabled = enabled
        saveSettings()
        changed()
    }

    public func setFeedback(_ value: Int, for song: Song, at date: Date = Date()) {
        ensureLoaded()
        guard state.isEnabled else { return }
        state.setFeedback(value, song: song, at: date)
        changed()
    }

    public func forgetTrack(_ videoId: String) {
        ensureLoaded()
        state.forgetTrack(videoId, at: Date())
        changed()
    }

    public func forgetArtist(_ key: String) {
        ensureLoaded()
        state.forgetArtist(key, at: Date())
        changed()
    }

    public func forgetGenre(_ key: String) {
        ensureLoaded()
        state.forgetGenre(key, at: Date())
        changed()
    }

    public func reset() {
        erase(disable: false)
    }

    public func deleteAll() {
        erase(disable: true)
    }

    private func erase(disable: Bool) {
        ensureLoaded()
        saveTask?.cancel()
        saveTask = nil
        dirty = false
        state = MusicMemorySnapshot(isEnabled: disable ? false : state.isEnabled)
        settings.isEnabled = state.isEnabled
        settings.seededFromLibrary = true
        try? FileManager.default.removeItem(at: memoryFileURL)
        saveSettings()
        revision += 1
        for observer in observers.values { observer.yield(state) }
    }

    @discardableResult
    public func migrateIfNeeded(from store: LibraryStore) -> Int {
        ensureLoaded()
        guard !settings.seededFromLibrary, state.isEnabled else { return 0 }
        let applied = state.seed(
            history: store.history, skips: store.skips, liked: store.liked, librarySongs: store.allLibrarySongs()
        )
        settings.seededFromLibrary = true
        saveSettings()
        changed()
        return applied
    }

    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        persist()
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        settings = IntelligenceDocument.load(Settings.self, from: settingsFileURL) ?? Settings()
        let file = memoryFileURL
        if FileManager.default.fileExists(atPath: file.path) {
            if let stored = IntelligenceDocument.load(MusicMemorySnapshot.self, from: file) {
                state = stored
            } else {
                let aside = directory.appendingPathComponent("memory.unreadable.json")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
        state.isEnabled = settings.isEnabled
        state.schemaVersion = MusicMemorySnapshot.schemaVersion
    }

    private func changed() {
        dirty = true
        revision += 1
        for observer in observers.values { observer.yield(state) }
        guard saveTask == nil else { return }
        let delay = debounce
        saveTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.persistDebounced()
        }
    }

    private func persistDebounced() {
        saveTask = nil
        persist()
    }

    private func persist() {
        guard dirty else { return }
        if IntelligenceDocument.save(state, to: memoryFileURL) { dirty = false }
    }

    private func saveSettings() {
        IntelligenceDocument.save(settings, to: settingsFileURL)
    }
}
