import Combine
import Foundation
import OpenTuneCore

@MainActor
final class IntelligentShuffleController: ObservableObject {
    static let shared = IntelligentShuffleController()
    static let includeKey = "player.shuffleIncludeRecommendations"
    static let maxRecommendations = 8

    @Published var includeRecommendations: Bool = UserDefaults.standard.bool(forKey: IntelligentShuffleController.includeKey) {
        didSet {
            guard includeRecommendations != oldValue else { return }
            UserDefaults.standard.set(includeRecommendations, forKey: Self.includeKey)
            if includeRecommendations { evaluate() } else { removeRecommendations() }
        }
    }
    @Published private(set) var recommendedIds: Set<String> = []

    private weak var player: Player?
    private var cancellables: Set<AnyCancellable> = []
    private var task: Task<Void, Never>?
    private var sessionIds: Set<String> = []

    private init() {}

    func attach(player: Player) {
        self.player = player
        player.intelligentShuffleOrder = { songs, current in
            IntelligentShuffle.order(songs, after: current, memory: MusicMemoryManager.shared.snapshot)
        }
        cancellables.removeAll()
        Publishers.Merge3(player.$shuffled.map { _ in () }, player.$shuffleMode.map { _ in () }, player.$queue.map { _ in () })
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] in
                Task { @MainActor in self?.evaluate() }
            }
            .store(in: &cancellables)
    }

    private var isEligible: Bool {
        guard let player else { return false }
        return includeRecommendations && player.shuffled && player.shuffleMode == .intelligent && player.current != nil
    }

    private func evaluate() {
        guard let player else { return }
        guard isEligible else {
            if !player.shuffled || player.shuffleMode != .intelligent {
                sessionIds = []
                recommendedIds = []
            }
            return
        }
        let queue = player.queue
        let ids = Set(queue.map(\.videoId))
        if !recommendedIds.isEmpty || !sessionIds.isEmpty {
            let known = sessionIds.union(recommendedIds)
            if ids.intersection(known).count * 2 >= ids.count { return }
            sessionIds = []
            recommendedIds = []
        }
        let upcoming = Array(player.upNext)
        guard task == nil, upcoming.count >= 2, ids.count == queue.count,
              !upcoming.contains(where: player.isManuallyQueued), let current = player.current else { return }
        let memory = MusicMemoryManager.shared.snapshot
        let limit = min(Self.maxRecommendations, max(2, upcoming.count / 4))
        task = Task { [weak self] in
            let picks = await Self.recommendations(current: current, queue: queue, upcoming: upcoming, memory: memory, limit: limit)
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            guard !picks.isEmpty else { return }
            self.insert(picks, expecting: upcoming)
        }
    }

    private nonisolated static func recommendations(
        current: Song, queue: [Song], upcoming: [Song], memory: MusicMemorySnapshot, limit: Int
    ) async -> [Song] {
        guard await IntelligenceInputs.isOnline() else { return [] }
        let now = Date()
        var seeds = [current]
        seeds += IntelligenceText.ranked(upcoming.filter { !$0.isLocalTrack }, memory: memory, now: now).prefix(2)
        let candidates = await IntelligenceCatalog.candidates(queries: [], radioSeeds: seeds.filter { !$0.isLocalTrack })
        let queueIds = Set(queue.map(\.videoId))
        let queueKeys = Set(queue.map { LibraryDuplicates.key(for: $0) })
        var seenKeys = Set<String>()
        let fresh = candidates.map(\.song).filter { song in
            guard !song.isLocalTrack, !queueIds.contains(song.videoId) else { return false }
            let key = LibraryDuplicates.key(for: song)
            return !queueKeys.contains(key) && seenKeys.insert(key).inserted
        }
        return Array(RecommendationEngine.personalize(fresh, memory: memory, now: now).prefix(limit))
    }

    private func insert(_ picks: [Song], expecting expected: [Song]) {
        guard let player, isEligible else { return }
        let upcoming = Array(player.upNext)
        guard upcoming.map(\.videoId) == expected.map(\.videoId), !upcoming.contains(where: player.isManuallyQueued) else { return }
        let stride = max(2, upcoming.count / (picks.count + 1))
        var merged: [Song] = []
        var remaining = picks[...]
        for (offset, song) in upcoming.enumerated() {
            merged.append(song)
            if (offset + 1) % stride == 0, let pick = remaining.popFirst() { merged.append(pick) }
        }
        let inserted = picks.count - remaining.count
        guard inserted > 0 else { return }
        sessionIds = Set(player.queue.map(\.videoId))
        recommendedIds = Set(picks.prefix(inserted).map(\.videoId))
        player.replaceUpcomingWithRadio(merged)
    }

    private func removeRecommendations() {
        task?.cancel()
        task = nil
        defer {
            recommendedIds = []
            sessionIds = []
        }
        guard let player, !recommendedIds.isEmpty else { return }
        let offsets = IndexSet(player.upNext.enumerated().compactMap { recommendedIds.contains($1.videoId) ? $0 : nil })
        if !offsets.isEmpty { player.remove(at: offsets) }
    }
}
