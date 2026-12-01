import Combine
import Foundation
import OpenTuneCore

@MainActor
final class MoodStationManager: ObservableObject {
    static let shared = MoodStationManager()

    @Published private(set) var library = MoodStationLibrary()
    @Published private(set) var previews: [String: [Song]] = [:]
    @Published private(set) var activeStationID: String?
    @Published private(set) var startingStationID: String?
    @Published private(set) var upcoming: [Song] = []
    @Published private(set) var current: Song?
    @Published private(set) var isExtending = false
    @Published var errorMessage: String?

    private weak var player: Player?
    private weak var musicLibrary: Library?
    private var loaded = false
    private var loadTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var fillTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var queueObserver: AnyCancellable?
    private var signals = SessionSignals()
    private var stationQueueIds: Set<String> = []
    private var round = 0
    private var saveTask: Task<Void, Never>?

    private struct Build: Sendable {
        var songs: [Song]
        var pool: [Song]
        var online: Bool
    }

    private init() {}

    private nonisolated static var fileURL: URL {
        IntelligenceDocument.directory("MoodStations").appendingPathComponent("stations.json")
    }

    private nonisolated static func poolKey(_ id: String) -> String { "station-pool-\(id)" }

    func attach(library: Library, player: Player) {
        musicLibrary = library
        self.player = player
    }

    var stations: [MoodStation] {
        let all = library.all
        let suggested = MoodStationKind.suggested(forHour: Calendar.current.component(.hour, from: Date()))
        guard let index = all.firstIndex(where: { $0.kind == suggested }), index > 0 else { return all }
        return [all[index]] + all[..<index] + all[(index + 1)...]
    }

    func station(_ id: String) -> MoodStation? { library.station(id) }

    func activate() {
        guard !loaded, loadTask == nil else { return }
        loadTask = Task { [weak self] in
            let stored = await Self.loadLibrary()
            let ids = stored.all.map(\.id)
            let previews = await Self.loadPreviews(ids)
            guard let self else { return }
            self.library = stored
            self.previews = previews
            self.loaded = true
            self.loadTask = nil
        }
    }

    private func ensureLoaded() async {
        activate()
        await loadTask?.value
    }

    private nonisolated static func loadLibrary() async -> MoodStationLibrary {
        IntelligenceDocument.load(MoodStationLibrary.self, from: fileURL) ?? MoodStationLibrary()
    }

    private nonisolated static func loadPreviews(_ ids: [String]) async -> [String: [Song]] {
        var result: [String: [Song]] = [:]
        for id in ids {
            if let pool = await IntelligenceFeatureCache.shared.load([Song].self, key: poolKey(id))?.value, !pool.isEmpty {
                result[id] = Array(pool.prefix(4))
            }
        }
        return result
    }

    private func persist() {
        let snapshot = library
        let previous = saveTask
        // Chain writes so creating two stations quickly cannot persist an older library last.
        saveTask = Task {
            await previous?.value
            await Task.detached(priority: .utility) {
                _ = IntelligenceDocument.save(snapshot, to: Self.fileURL)
            }.value
        }
    }

    func createStation(describing prompt: String) async -> MoodStation? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        await ensureLoaded()
        let station = await Self.planStation(trimmed)
        library.update(station)
        persist()
        return station
    }

    private nonisolated static func planStation(_ prompt: String) async -> MoodStation {
        let intent = DJIntentParser.parse(prompt)
        if !intent.isFullyRecognized, intent.action == .steer {
            let memory = await MusicMemoryStore.shared.snapshot()
            if let plan = await DJModelPlanner.plan(instruction: prompt, current: nil, memory: memory) {
                return MoodStation.custom(prompt: prompt, queries: plan.queries, name: plan.title, usedModel: true)
            }
        }
        return MoodStation.custom(prompt: prompt)
    }

    func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var station = library.station(id), station.isCustom else { return }
        station.name = trimmed
        library.update(station)
        persist()
    }

    func delete(_ id: String) {
        guard library.station(id)?.isCustom == true else { return }
        if activeStationID == id { endStation() }
        library.remove(id)
        previews[id] = nil
        persist()
        Task { await IntelligenceFeatureCache.shared.remove(key: Self.poolKey(id)) }
    }

    func resetFeedback(_ id: String) {
        guard var station = library.station(id) else { return }
        station.boostedArtists = []
        station.blockedArtists = []
        station.blockedIds = []
        library.update(station)
        persist()
    }

    func hasFeedback(_ id: String) -> Bool {
        guard let station = library.station(id) else { return false }
        return !(station.boostedArtists.isEmpty && station.blockedArtists.isEmpty && station.blockedIds.isEmpty)
    }

    func start(_ id: String) {
        guard startingStationID == nil, let player, let musicLibrary else { return }
        isExtending = false
        startingStationID = id
        errorMessage = nil
        fillTask?.cancel()
        fillTask = nil
        startTask = Task { [weak self] in
            await self?.ensureLoaded()
            guard let self, let station = self.library.station(id) else {
                self?.startingStationID = nil
                return
            }
            let build = await Self.build(
                station: station, librarySongs: musicLibrary.allLibrarySongs, store: musicLibrary.intelligenceStore,
                signals: SessionSignals(), exclude: [], after: nil, round: 0
            )
            self.startingStationID = nil
            guard !Task.isCancelled else { return }
            guard !build.songs.isEmpty else {
                self.errorMessage = build.online
                    ? "No playable songs were found for \(station.name). Try again in a moment."
                    : "You're offline and nothing in your library fits \(station.name) yet."
                return
            }
            self.signals = SessionSignals()
            self.round = 1
            self.stationQueueIds = Set(build.songs.map(\.videoId))
            self.activeStationID = id
            if !build.pool.isEmpty { self.previews[id] = Array(build.pool.prefix(4)) }
            player.play(build.songs)
            self.observeSession()
            self.syncQueue()
        }
    }

    func endStation() {
        activeStationID = nil
        startTask?.cancel()
        fillTask?.cancel()
        fillTask = nil
        eventTask?.cancel()
        eventTask = nil
        queueObserver = nil
        upcoming = []
        current = nil
        isExtending = false
        stationQueueIds = []
    }

    func more(like song: Song) {
        signals.more(like: song)
        MusicMemoryManager.shared.setFeedback(1, for: song)
        guard let id = activeStationID, var station = library.station(id) else { return }
        let key = MusicMemorySnapshot.artistKey(for: song)
        station.blockedArtists.removeAll { $0 == key }
        if !key.isEmpty, !station.boostedArtists.contains(key) { station.boostedArtists.append(key) }
        library.update(station)
        persist()
    }

    func less(like song: Song) {
        signals.less(like: song)
        MusicMemoryManager.shared.setFeedback(-1, for: song)
        if let id = activeStationID, var station = library.station(id) {
            let key = MusicMemorySnapshot.artistKey(for: song)
            station.boostedArtists.removeAll { $0 == key }
            if !key.isEmpty, !station.blockedArtists.contains(key) { station.blockedArtists.append(key) }
            if !station.blockedIds.contains(song.videoId) { station.blockedIds.append(song.videoId) }
            library.update(station)
            persist()
        }
        pruneBlocked()
        if player?.current?.videoId == song.videoId { player?.next() }
    }

    func refreshPools(limit: Int = 2) async {
        await ensureLoaded()
        guard await IntelligenceInputs.isOnline(), await BackgroundWorkCoordinator.shared.shouldAllowAutomaticPrefetch() else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let suggested = MoodStationKind.suggested(forHour: hour).rawValue
        var ids = [suggested]
        if let active = activeStationID, active != suggested { ids.append(active) }
        for id in ids.prefix(limit) {
            guard !Task.isCancelled, let station = library.station(id) else { continue }
            let pool = await Self.refreshPool(station)
            if !pool.isEmpty { previews[id] = Array(pool.prefix(4)) }
        }
    }

    private nonisolated static func refreshPool(_ station: MoodStation) async -> [Song] {
        if let cached = await IntelligenceFeatureCache.shared.load([Song].self, key: poolKey(station.id), allowStale: false) {
            return cached.value
        }
        return await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: .backgroundRefresh) {
            let memory = await MusicMemoryStore.shared.snapshot()
            let queries = MoodStationEngine.queries(for: station, memory: memory, round: 0)
            let pool = await IntelligenceCatalog.candidates(queries: queries, radioSeeds: []).map(\.song)
            if !pool.isEmpty { await IntelligenceFeatureCache.shared.store(pool, key: poolKey(station.id)) }
            return pool
        }
    }

    private func observeSession() {
        guard let player else { return }
        queueObserver = Publishers.Merge(player.$queue.map { _ in () }, player.$index.map { _ in () })
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] in
                Task { @MainActor in self?.syncQueue() }
            }
        eventTask?.cancel()
        let events = ListeningEventBus.shared.events()
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self, self.activeStationID != nil else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: ListeningEvent) {
        guard signals.record(event) else { return }
        if case let .session(session) = event, session.isSkip { pruneBlocked() }
    }

    private func pruneBlocked() {
        guard activeStationID != nil, let player else { return }
        let offsets = IndexSet(player.upNext.enumerated().compactMap { offset, song in
            stationQueueIds.contains(song.videoId) && !player.isManuallyQueued(song) && signals.isBlocked(song) ? offset : nil
        })
        if !offsets.isEmpty { player.remove(at: offsets) }
    }

    private func syncQueue() {
        guard let id = activeStationID, let player else { return }
        guard let playing = player.current, stationQueueIds.contains(playing.videoId) else {
            endStation()
            return
        }
        let next = Array(player.upNext)
        if current != playing { current = playing }
        if upcoming != next { upcoming = next }
        guard next.count <= MoodStationEngine.refillThreshold, fillTask == nil, let musicLibrary,
              let station = library.station(id) else { return }
        isExtending = true
        let exclude = Set(player.queue.map(\.videoId)).union(signals.playedIds).union(signals.skippedIds)
        let signals = signals
        let round = round
        let after = next.last ?? playing
        fillTask = Task { [weak self] in
            let build = await Self.build(
                station: station, librarySongs: musicLibrary.allLibrarySongs, store: musicLibrary.intelligenceStore,
                signals: signals, exclude: exclude, after: after, round: round
            )
            guard let self, !Task.isCancelled else { return }
            self.isExtending = false
            defer { self.fillTask = nil }
            guard self.activeStationID == id, !build.songs.isEmpty, let player = self.player,
                  let playing = player.current, self.stationQueueIds.contains(playing.videoId) else { return }
            self.round += 1
            let known = Set(player.queue.map(\.videoId))
            let additions = build.songs.filter { !known.contains($0.videoId) && !self.signals.isBlocked($0) }
            guard !additions.isEmpty else { return }
            self.stationQueueIds.formUnion(additions.map(\.videoId))
            player.appendAutomatic(additions)
        }
    }

    private nonisolated static func build(
        station: MoodStation, librarySongs: [Song], store: LibraryStore, signals: SessionSignals,
        exclude: Set<String>, after: Song?, round: Int
    ) async -> Build {
        let now = Date()
        let memory = await MusicMemoryStore.shared.snapshot()
        let online = await IntelligenceInputs.isOnline()
        let playable = Set(store.downloads.map(\.song.videoId))
        let analyses = await IntelligenceInputs.analyses(for: librarySongs.filter { $0.isLocalTrack || playable.contains($0.videoId) })
        let familiar = MoodStationEngine.familiar(for: station, library: librarySongs, analyses: analyses, memory: memory, signals: signals, now: now)

        var discovered: [CatalogCandidate] = []
        var pool: [Song] = []
        if online {
            let queries = MoodStationEngine.queries(for: station, memory: memory, round: round)
            let seeds = MoodStationEngine.radioSeeds(for: station, familiar: familiar, signals: signals)
            discovered = await IntelligenceCatalog.candidates(queries: queries, radioSeeds: seeds)
            if station.kind == .discovery {
                let allowed = Set(RecommendationEngine.filterNewRecommendations(discovered.map(\.song), excluding: store, now: now).map(\.videoId))
                discovered = discovered.filter { allowed.contains($0.song.videoId) }
            }
            pool = discovered.map(\.song)
            if !pool.isEmpty { await IntelligenceFeatureCache.shared.store(pool, key: poolKey(station.id)) }
        } else if let cached = await IntelligenceFeatureCache.shared.load([Song].self, key: poolKey(station.id))?.value {
            let offlinePool = cached.filter { playable.contains($0.videoId) }
            discovered = offlinePool.enumerated().map {
                CatalogCandidate(song: $1, source: .library, rank: $0, poolSize: offlinePool.count)
            }
        }
        guard !Task.isCancelled else { return Build(songs: [], pool: [], online: online) }
        let reachable = online ? familiar : familiar.filter { $0.isLocalTrack || playable.contains($0.videoId) }
        let recent = IntelligenceInputs.recentlyPlayedIds(in: memory, now: now)
        let songs = MoodStationEngine.batch(
            for: station, familiar: reachable, discovered: discovered, exclude: exclude.union(recent), memory: memory, signals: signals,
            analyses: analyses, after: after, now: now, seed: UInt64.random(in: 0...UInt64.max)
        )
        return Build(songs: songs, pool: pool, online: online)
    }
}
