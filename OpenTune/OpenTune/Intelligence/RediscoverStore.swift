import Foundation
import OpenTuneCore

@MainActor
final class RediscoverStore: ObservableObject {
    static let shared = RediscoverStore()
    nonisolated static let cacheKey = "rediscover"

    @Published private(set) var collections: [RediscoverCollection] = []
    @Published private(set) var generatedAt: Date?

    private weak var library: Library?
    private var payload: RediscoverPayload?
    private var task: Task<Void, Never>?

    private init() {}

    func attach(library: Library) {
        self.library = library
    }

    func collection(_ kind: RediscoverCollectionKind) -> RediscoverCollection? {
        collections.first { $0.kind == kind }
    }

    func activate() {
        refresh(force: false)
    }

    func refresh(force: Bool) {
        guard task == nil, let store = library?.intelligenceStore else { return }
        let known = payload
        task = Task { [weak self] in
            if known == nil, let cached = await Self.cached() {
                self?.apply(cached)
            }
            let fresh = await Self.revalidate(store: store, known: self?.payload, force: force)
            guard let self else { return }
            if let fresh { self.apply(fresh) }
            self.task = nil
        }
    }

    func refreshAndWait(force: Bool = false) async {
        refresh(force: force)
        await task?.value
    }

    private func apply(_ payload: RediscoverPayload) {
        self.payload = payload
        if collections != payload.collections { collections = payload.collections }
        generatedAt = payload.generatedAt
    }

    private nonisolated static func cached() async -> RediscoverPayload? {
        await IntelligenceFeatureCache.shared.load(RediscoverPayload.self, key: cacheKey)?.value
    }

    private nonisolated static func revalidate(store: LibraryStore, known: RediscoverPayload?, force: Bool) async -> RediscoverPayload? {
        let now = Date()
        let memory = await MusicMemoryStore.shared.snapshot()
        let fingerprint = RediscoverGenerator.fingerprint(memory: memory, libraryFingerprint: store.libraryFingerprint, now: now)
        guard force || RediscoverGenerator.needsRefresh(known, fingerprint: fingerprint, now: now) else { return nil }
        return await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: .backgroundRefresh) {
            let collections = RediscoverGenerator.collections(memory: memory, library: RediscoverLibraryFacts(store: store), now: now)
            let payload = RediscoverPayload(collections: collections, fingerprint: fingerprint, generatedAt: now)
            await IntelligenceFeatureCache.shared.store(payload, key: cacheKey)
            return payload
        }
    }
}
