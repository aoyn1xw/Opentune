import Combine
import Foundation
import OpenTuneCore

@MainActor
final class DJSession: ObservableObject {
    static let shared = DJSession()
    static let explanationsKey = "dj.showExplanations"
    nonisolated static let stateKey = "dj-session"

    @Published private(set) var isActive = false
    @Published private(set) var isGenerating = false
    @Published private(set) var direction = DJEngine.direction(for: DJIntent(), current: nil, memory: .empty)
    @Published private(set) var current: Song?
    @Published private(set) var upcoming: [Song] = []
    @Published private(set) var message: String?
    @Published var showsExplanations: Bool = UserDefaults.standard.object(forKey: DJSession.explanationsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsExplanations, forKey: Self.explanationsKey) }
    }

    private weak var player: Player?
    private weak var library: Library?
    private var picks: [String: DJPick] = [:]
    private var sessionIds: Set<String> = []
    private var played: [Song] = []
    private var signals = SessionSignals()
    private var variation = 0
    private var generation = 0
    private var task: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var queueObserver: AnyCancellable?
    private var restored = false

    private enum Request: Sendable {
        case instruction(String)
        case direction(DJDirection)
    }

    private enum Mode {
        case replaceUpcoming
        case extend
    }

    private struct Outcome: Sendable {
        var direction: DJDirection
        var picks: [DJPick]
        var online: Bool
    }

    private init() {}

    func attach(library: Library, player: Player) {
        self.library = library
        self.player = player
    }

    var canSave: Bool { isActive && (current != nil || !upcoming.isEmpty) }

    func reason(for song: Song) -> DJReason? { picks[song.videoId]?.reason }

    func isNew(_ song: Song) -> Bool { picks[song.videoId]?.isNew ?? false }

    func restoreIfNeeded() {
        guard !restored, !isActive else { return }
        restored = true
        Task { [weak self] in
            guard let state = await IntelligenceFeatureCache.shared.load(DJSessionState.self, key: Self.stateKey)?.value,
                  let self, !self.isActive, self.task == nil else { return }
            self.direction = state.direction
            self.variation = state.variation
        }
    }

    func start() {
        guard !isGenerating else { return }
        run(.direction(direction), mode: .replaceUpcoming)
    }

    func instruct(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        variation += 1
        run(.instruction(trimmed), mode: .replaceUpcoming)
    }

    func regenerate() {
        variation += 1
        run(.direction(DJEngine.direction(
            for: direction.intent, current: direction.seed ?? player?.current, memory: MusicMemoryManager.shared.snapshot,
            variation: variation, modelPlan: direction.usedModel ? DJModelPlan(title: direction.title, queries: direction.queries) : nil
        )), mode: .replaceUpcoming)
    }

    func resetDirection() {
        variation += 1
        run(.direction(DJEngine.direction(for: DJIntent(), current: nil, memory: MusicMemoryManager.shared.snapshot, variation: variation)), mode: .replaceUpcoming)
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        eventTask?.cancel()
        eventTask = nil
        queueObserver = nil
        isActive = false
        isGenerating = false
        sessionIds.removeAll()
        played.removeAll()
        picks.removeAll()
        signals = SessionSignals()
        upcoming = []
        current = nil
        message = nil
    }

    func more(like song: Song) {
        signals.more(like: song)
        MusicMemoryManager.shared.setFeedback(1, for: song)
        persistState()
    }

    func less(like song: Song) {
        signals.less(like: song)
        MusicMemoryManager.shared.setFeedback(-1, for: song)
        pruneBlocked()
        persistState()
    }

    @discardableResult
    func saveAsPlaylist() -> String? {
        guard let library else { return nil }
        var songs = played
        if let current { songs.append(current) }
        songs += upcoming
        var seen = Set<String>()
        songs = songs.filter { seen.insert($0.videoId).inserted }
        guard !songs.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        let name = "DJ · \(direction.title)"
        return library.createPlaylist(name, description: "\(direction.detail) — saved \(formatter.string(from: Date()))", songs: songs)
    }

    private func run(_ request: Request, mode: Mode) {
        guard let player, let library else { return }
        generation += 1
        let token = generation
        task?.cancel()
        isGenerating = true
        message = nil
        let playing = player.current
        let queue = player.queue
        let upNext = Array(player.upNext)
        var exclude = Set(played.map(\.videoId)).union(signals.playedIds)
        if let playing { exclude.insert(playing.videoId) }
        if mode == .extend { exclude.formUnion(queue.map(\.videoId)) }
        let librarySongs = library.allLibrarySongs
        let store = library.intelligenceStore
        let signals = signals
        let variation = variation
        let excluded = exclude
        let after = mode == .extend ? upNext.last ?? playing : playing
        task = Task { [weak self] in
            let outcome = await Self.build(
                request: request, current: playing, after: after,
                librarySongs: librarySongs, store: store, signals: signals, exclude: excluded, variation: variation
            )
            guard let self, token == self.generation, !Task.isCancelled else { return }
            self.isGenerating = false
            self.task = nil
            guard player.current?.videoId == playing?.videoId else {
                if self.isActive { self.syncQueue() }
                return
            }
            self.apply(outcome, mode: mode)
        }
    }

    private func apply(_ outcome: Outcome, mode: Mode) {
        guard let player else { return }
        if mode == .replaceUpcoming { direction = outcome.direction }
        guard !outcome.picks.isEmpty else {
            if mode == .replaceUpcoming {
                message = outcome.online
                    ? "Nothing playable matched “\(outcome.direction.title)”. Try another direction."
                    : "You're offline, so DJ can only use downloaded music — and nothing downloaded fits this direction."
            }
            return
        }
        if !outcome.online {
            message = "You're offline. DJ is using downloaded music only."
        }
        let songs = outcome.picks.map(\.song)
        for pick in outcome.picks { picks[pick.id] = pick }
        sessionIds.formUnion(songs.map(\.videoId))
        if player.current == nil {
            player.play(songs)
        } else {
            if let playing = player.current { sessionIds.insert(playing.videoId) }
            if mode == .extend {
                player.appendAutomatic(songs)
            } else {
                let automatic = IndexSet(player.upNext.enumerated().compactMap { offset, song in
                    player.isManuallyQueued(song) ? nil : offset
                })
                player.remove(at: automatic)
                player.appendAutomatic(songs)
            }
        }
        if !isActive {
            isActive = true
            observeSession()
        }
        syncQueue()
        persistState()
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
                guard let self, self.isActive else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: ListeningEvent) {
        guard signals.record(event) else { return }
        guard case let .session(session) = event else { return }
        if session.countsAsPlay, !played.contains(where: { $0.videoId == session.song.videoId }), sessionIds.contains(session.song.videoId) {
            played.append(session.song)
            if played.count > 200 { played.removeFirst(played.count - 200) }
        }
        guard session.isSkip else { return }
        pruneBlocked()
        if signals.consecutiveSkips >= 2, !isGenerating {
            signals.consecutiveSkips = 0
            variation += 1
            run(.direction(direction), mode: .replaceUpcoming)
            message = "Adjusting after your skips"
        }
    }

    private func pruneBlocked() {
        guard isActive, let player else { return }
        let offsets = IndexSet(player.upNext.enumerated().compactMap { offset, song in
            sessionIds.contains(song.videoId) && !player.isManuallyQueued(song) && signals.isBlocked(song) ? offset : nil
        })
        if !offsets.isEmpty { player.remove(at: offsets) }
    }

    private func syncQueue() {
        guard isActive, let player else { return }
        guard let playing = player.current, (sessionIds.contains(playing.videoId) || player.isManuallyQueued(playing)) else {
            stop()
            return
        }
        let next = Array(player.upNext)
        if current != playing { current = playing }
        if upcoming != next { upcoming = next }
        if next.count <= DJEngine.refillThreshold, !isGenerating {
            run(.direction(direction), mode: .extend)
        }
    }

    private func persistState() {
        let state = DJSessionState(
            direction: direction, picks: upcoming.compactMap { picks[$0.videoId] }, signals: signals, variation: variation, savedAt: Date()
        )
        Task.detached(priority: .utility) {
            await IntelligenceFeatureCache.shared.store(state, key: Self.stateKey)
        }
    }

    private nonisolated static func build(
        request: Request, current: Song?, after: Song?, librarySongs: [Song], store: LibraryStore,
        signals: SessionSignals, exclude: Set<String>, variation: Int
    ) async -> Outcome {
        let now = Date()
        let memory = await MusicMemoryStore.shared.snapshot()
        let online = await IntelligenceInputs.isOnline()
        let direction: DJDirection
        switch request {
        case let .direction(existing):
            direction = existing
        case let .instruction(text):
            var artists = memory.topArtists(limit: 60)
            var seenArtists = Set(artists.map(MusicMemorySnapshot.key))
            for song in librarySongs.prefix(2_000) {
                let name = MusicMemorySnapshot.primaryArtist(song.artist)
                if artists.count < 400, seenArtists.insert(MusicMemorySnapshot.key(name)).inserted { artists.append(name) }
            }
            let intent = DJIntentParser.parse(text, knownArtists: artists)
            var modelPlan: DJModelPlan?
            if intent.action == .steer, !intent.isFullyRecognized {
                modelPlan = await DJModelPlanner.plan(instruction: text, current: current, memory: memory)
            }
            direction = DJEngine.direction(for: intent, current: current, memory: memory, variation: variation, modelPlan: modelPlan)
        }
        guard !Task.isCancelled else { return Outcome(direction: direction, picks: [], online: online) }

        let plan = DJEngine.plan(for: direction, library: librarySongs, memory: memory, signals: signals, variation: variation, now: now)
        let downloaded = Set(store.downloads.map(\.song.videoId))
        let analyses = await IntelligenceInputs.analyses(for: librarySongs.filter { $0.isLocalTrack || downloaded.contains($0.videoId) })
        var candidates = DJEngine.libraryCandidates(for: direction, library: librarySongs, memory: memory, analyses: analyses, now: now)
        if online {
            if plan.usesCatalog {
                candidates += await catalogCandidates(for: plan)
            }
        } else {
            candidates = candidates.filter { $0.song.isLocalTrack || downloaded.contains($0.song.videoId) }
        }
        guard !Task.isCancelled else { return Outcome(direction: direction, picks: [], online: online) }

        var libraryIds = Set(librarySongs.map(\.videoId))
        libraryIds.formUnion(store.history.map(\.song.videoId))
        let recent = direction.intent.action == .moreLikeThis ? [] : IntelligenceInputs.recentlyPlayedIds(in: memory, now: now)
        var selected = DJEngine.select(
            candidates: candidates, direction: direction, plan: plan, memory: memory, signals: signals, libraryIds: libraryIds,
            exclude: exclude.union(recent), analyses: analyses, after: after, now: now, seed: UInt64.random(in: 0...UInt64.max)
        )
        if plan.newOnly {
            let allowed = Set(RecommendationEngine.filterNewRecommendations(selected.map(\.song), excluding: store, now: now).map(\.videoId))
            selected = selected.filter { allowed.contains($0.id) }
        }
        return Outcome(direction: direction, picks: selected, online: online)
    }

    private nonisolated static func catalogCandidates(for plan: DJPlan) async -> [CatalogCandidate] {
        let signature = (plan.queries + plan.radioSeeds.map(\.videoId)).joined(separator: "|")
        let key = "dj-pool-" + CacheStorage.fnv1a(signature)
        if let cached = await IntelligenceFeatureCache.shared.load(DJPool.self, key: key, allowStale: false)?.value {
            return cached.candidates
        }
        let fetched = await IntelligenceCatalog.candidates(queries: plan.queries, radioSeeds: plan.radioSeeds)
        if !fetched.isEmpty, !Task.isCancelled {
            await IntelligenceFeatureCache.shared.store(DJPool(candidates: fetched), key: key)
        }
        return fetched
    }
}

private struct DJPool: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var song: Song
        var query: String?
        var seed: Song?
        var rank: Int
        var poolSize: Int
    }

    var entries: [Entry]

    init(candidates: [CatalogCandidate]) {
        entries = candidates.map { candidate in
            switch candidate.source {
            case let .search(query):
                return Entry(song: candidate.song, query: query, seed: nil, rank: candidate.rank, poolSize: candidate.poolSize)
            case let .radio(seed):
                return Entry(song: candidate.song, query: nil, seed: seed, rank: candidate.rank, poolSize: candidate.poolSize)
            case .library:
                return Entry(song: candidate.song, query: nil, seed: nil, rank: candidate.rank, poolSize: candidate.poolSize)
            }
        }
    }

    var candidates: [CatalogCandidate] {
        entries.map { entry in
            let source: CatalogCandidate.Source = entry.query.map { .search(query: $0) } ?? entry.seed.map { .radio(seed: $0) } ?? .library
            return CatalogCandidate(song: entry.song, source: source, rank: entry.rank, poolSize: entry.poolSize)
        }
    }
}
