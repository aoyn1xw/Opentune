import XCTest
@testable import OpenTuneCore

// MARK: Test doubles

@MainActor
private final class InMemoryLibraryWriter: TransferLibraryWriting {
    var playlists: [LocalPlaylist] = []
    var liked: [Song] = []
    /** The Nth `createImportedPlaylist` call (1-based) silently fails to store anything. */
    var failCreateOnCall: Int?
    private(set) var createCalls = 0
    private var nextID = 1

    var allPlaylists: [LocalPlaylist] { playlists }

    func playlist(withID id: String) -> LocalPlaylist? { playlists.first { $0.id == id } }

    func createImportedPlaylist(name: String, description: String?, songs: [Song], folderName: String?) -> String {
        createCalls += 1
        let id = "pl-\(nextID)"
        nextID += 1
        if createCalls == failCreateOnCall { return id }
        playlists.append(LocalPlaylist(id: id, name: name, songs: songs, createdAt: Date(), description: description, folderId: folderName))
        return id
    }

    func setSongs(_ songs: [Song], forPlaylist id: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].songs = songs
    }

    func deleteImportedPlaylist(id: String) { playlists.removeAll { $0.id == id } }

    func isLiked(_ song: Song) -> Bool { liked.contains { $0.videoId == song.videoId } }

    func setLiked(_ isLiked: Bool, song: Song) {
        liked.removeAll { $0.videoId == song.videoId }
        if isLiked { liked.insert(song, at: 0) }
    }

    func add(_ name: String, songs: [Song]) -> String {
        let id = "existing-\(nextID)"
        nextID += 1
        playlists.append(LocalPlaylist(id: id, name: name, songs: songs, createdAt: Date()))
        return id
    }

    func songs(named name: String) -> [String]? { playlists.first { $0.name == name }?.songs.map(\.videoId) }
}

private func song(_ name: String) -> Song { Song(videoId: "v-\(name)", title: name, artist: "Artist") }

private enum Behavior: Sendable {
    case exact(Song)
    case potential([Song])
    case ambiguous([Song])
    case unavailable
    case fail
    /** Fails the first time, then matches exactly. */
    case failOnce(Song)
    /** Never returns until cancelled. */
    case hang
}

private actor FakeMatcher: TrackMatching {
    private var behaviors: [String: Behavior]
    private let delay: Duration?
    private(set) var calls: [String: Int] = [:]
    private(set) var cancellations = 0
    private(set) var maxInFlight = 0
    private var inFlight = 0

    init(_ behaviors: [String: Behavior] = [:], delay: Duration? = nil) {
        self.behaviors = behaviors
        self.delay = delay
    }

    var totalCalls: Int { calls.values.reduce(0, +) }

    func match(_ track: SourceTrack) async throws -> TrackMatchResult {
        calls[track.id, default: 0] += 1
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        let behavior = behaviors[track.id] ?? .exact(song(track.title))
        do {
            if let delay { try await Task.sleep(for: delay) }
            if case .hang = behavior { try await Task.sleep(for: .seconds(3_600)) }
        } catch {
            cancellations += 1
            throw error
        }
        switch behavior {
        case let .exact(s):
            return TrackMatchResult(sourceTrackID: track.id, classification: .exact, candidates: [MatchCandidate(song: s, score: 1)], chosen: s)
        case let .potential(songs):
            return TrackMatchResult(sourceTrackID: track.id, classification: .potential, candidates: songs.map { MatchCandidate(song: $0, score: 0.6) })
        case let .ambiguous(songs):
            return TrackMatchResult(sourceTrackID: track.id, classification: .ambiguous, candidates: songs.map { MatchCandidate(song: $0, score: 0.5) })
        case .unavailable:
            return TrackMatchResult(sourceTrackID: track.id, classification: .unavailable)
        case .fail:
            throw TransferError.network("offline")
        case let .failOnce(s):
            if calls[track.id] == 1 { throw TransferError.network("offline") }
            return TrackMatchResult(sourceTrackID: track.id, classification: .high, chosen: s)
        case .hang:
            throw CancellationError()
        }
    }
}

private actor FakeMemory: TransferMatchMemory {
    private(set) var remembered: [String] = []
    func song(forISRC isrc: String) async -> Song? { nil }
    func song(forProvider provider: String, id: String) async -> Song? { nil }
    func remember(_ song: Song, for track: SourceTrack) async { remembered.append(song.videoId) }
}

private func track(_ id: String, _ position: Int, title: String? = nil) -> SourceTrack {
    SourceTrack(id: id, position: position, title: title ?? id, artists: ["Artist"])
}

private func playlist(_ id: String, _ name: String, _ ids: [String], kind: SourcePlaylist.Kind = .playlist, titles: [String: String] = [:]) -> SourcePlaylist {
    SourcePlaylist(
        id: id, providerID: .spotify, kind: kind, name: name, description: "about \(name)",
        tracks: ids.enumerated().map { track($0.element, $0.offset, title: titles[$0.element]) })
}

// MARK: Tests

@MainActor
final class CoordinatorTests: XCTestCase {
    private var dir: URL!
    private var writer: InMemoryLibraryWriter!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ot-coord-\(UUID().uuidString)", isDirectory: true)
        writer = InMemoryLibraryWriter()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeCoordinator(
        _ matcher: FakeMatcher, memory: FakeMemory? = nil, concurrency: Int = 4
    ) -> (TransferCoordinator, TransferSessionStore, UnmatchedTrackStore) {
        let store = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let unmatched = UnmatchedTrackStore(directory: dir)
        let c = TransferCoordinator(store: store, unmatched: unmatched, matcher: matcher, writer: writer, memory: memory, maxConcurrentMatches: concurrency)
        return (c, store, unmatched)
    }

    @discardableResult
    private func waitFor(
        _ c: TransferCoordinator, _ id: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
        _ predicate: (TransferSession) -> Bool
    ) async throws -> TransferSession {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let s = await c.session(id), predicate(s) { return s }
            try await Task.sleep(for: .milliseconds(5))
        }
        let s = await c.session(id)
        XCTFail("timed out; status \(String(describing: s?.status)) processed \(s?.progress.processed ?? -1)", file: file, line: line)
        throw CancellationError()
    }

    private func runToEnd(_ c: TransferCoordinator, _ id: String) async throws -> TransferSession {
        await c.start(id)
        return try await waitFor(c, id) { [.completed, .awaitingReview, .failed, .cancelled].contains($0.status) }
    }

    // MARK: Matching, checkpoints, lifecycle

    func testFullRunAutoAppliesWithBoundedConcurrency() async throws {
        let matcher = FakeMatcher(delay: .milliseconds(2))
        let memory = FakeMemory()
        let (c, store, _) = makeCoordinator(matcher, memory: memory, concurrency: 3)
        let ids = (0..<30).map { "t\($0)" }
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ids)], options: TransferOptions())
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(writer.songs(named: "Mix"), ids.map { "v-\($0)" })
        XCTAssertEqual(writer.playlists.first?.description, "about Mix")
        XCTAssertEqual(done.report?.tracksImported, 30)
        XCTAssertEqual(done.report?.playlistsCreated, 1)
        XCTAssertEqual(done.progress.processed, 30)
        XCTAssertEqual(done.progress.matched, 30)
        XCTAssertGreaterThan(done.accumulatedActiveSeconds, 0)
        XCTAssertGreaterThan(done.report?.activeDuration ?? 0, 0)
        let maxInFlight = await matcher.maxInFlight
        XCTAssertLessThanOrEqual(maxInFlight, 3)
        XCTAssertGreaterThan(maxInFlight, 1)
        let remembered = await memory.remembered.count
        XCTAssertEqual(remembered, 30)
        let persisted = await store.session(s.id)
        XCTAssertEqual(persisted?.status, .completed)
    }

    func testCheckpointRecoveryAfterCrashNeverRepeatsCompletedWork() async throws {
        let ids = (0..<40).map { "t\($0)" }
        var behaviors: [String: Behavior] = [:]
        for id in ids[30...] { behaviors[id] = .hang }
        let first = FakeMatcher(behaviors)
        let (c1, _, _) = makeCoordinator(first, concurrency: 2)
        let s = try await c1.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ids)], options: TransferOptions())
        await c1.start(s.id)
        try await waitFor(c1, s.id) { $0.progress.processed == 30 }
        // "Crash": abandon c1 (it never gets to save again) and reopen from disk.
        let reopened = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let onDiskFetched = await reopened.session(s.id)
        let onDisk = try XCTUnwrap(onDiskFetched)
        XCTAssertEqual(onDisk.status, .running)
        let checkpointed = onDisk.results["p1"]?.count ?? 0
        XCTAssertEqual(checkpointed, TransferCoordinator.checkpointInterval)

        let second = FakeMatcher()
        let c2 = TransferCoordinator(store: reopened, unmatched: UnmatchedTrackStore(directory: dir), matcher: second, writer: writer)
        await c2.markInterruptedSessionsOnLaunch()
        let interrupted = await c2.session(s.id)?.status
        XCTAssertEqual(interrupted, .interrupted)
        await c2.resume(s.id)
        let done = try await waitFor(c2, s.id) { $0.status == .completed }
        let calls = await second.calls
        XCTAssertEqual(calls.values.reduce(0, +), 40 - checkpointed)
        for id in onDisk.results["p1"]!.keys { XCTAssertNil(calls[id], "\(id) was matched again") }
        XCTAssertEqual(writer.songs(named: "Mix"), ids.map { "v-\($0)" })
        XCTAssertEqual(done.report?.tracksImported, 40)
    }

    func testPauseSettlesInFlightAndResumeContinues() async throws {
        let ids = (0..<20).map { "t\($0)" }
        let matcher = FakeMatcher(delay: .milliseconds(15))
        let (c, store, _) = makeCoordinator(matcher, concurrency: 2)
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ids)], options: TransferOptions())
        await c.start(s.id)
        try await waitFor(c, s.id) { $0.progress.processed >= 4 }
        await c.pause(s.id)
        try await Task.sleep(for: .milliseconds(150))
        let pausedFetched = await c.session(s.id)
        let paused = try XCTUnwrap(pausedFetched)
        XCTAssertEqual(paused.status, .paused)
        let callsAtPause = await matcher.totalCalls
        XCTAssertEqual(paused.progress.processed, callsAtPause, "in-flight matches settled and were recorded")
        XCTAssertLessThan(callsAtPause, 20)
        let persisted = await store.session(s.id)
        XCTAssertEqual(persisted?.results["p1"]?.count, callsAtPause, "pause checkpoints")
        try await Task.sleep(for: .milliseconds(60))
        let stillPaused = await matcher.totalCalls
        XCTAssertEqual(stillPaused, callsAtPause)

        await c.resume(s.id)
        let done = try await waitFor(c, s.id) { $0.status == .completed }
        let calls = await matcher.calls
        XCTAssertEqual(calls.count, 20)
        XCTAssertTrue(calls.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(done.report?.tracksImported, 20)
    }

    func testPauseThenImmediateResumeDoesNotRepeatWork() async throws {
        let ids = (0..<12).map { "t\($0)" }
        let matcher = FakeMatcher(delay: .milliseconds(10))
        let (c, _, _) = makeCoordinator(matcher, concurrency: 3)
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ids)], options: TransferOptions())
        await c.start(s.id)
        try await waitFor(c, s.id) { $0.progress.processed >= 2 }
        await c.pause(s.id)
        await c.resume(s.id)
        _ = try await waitFor(c, s.id) { $0.status == .completed }
        let calls = await matcher.calls
        XCTAssertEqual(calls.count, 12)
        XCTAssertTrue(calls.values.allSatisfy { $0 == 1 })
    }

    func testCancelStopsPromptlyAndAppliesNothing() async throws {
        var behaviors: [String: Behavior] = [:]
        for i in 3..<10 { behaviors["t\(i)"] = .hang }
        let matcher = FakeMatcher(behaviors)
        let (c, store, unmatched) = makeCoordinator(matcher, concurrency: 2)
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", (0..<10).map { "t\($0)" })], options: TransferOptions())
        await c.start(s.id)
        try await waitFor(c, s.id) { $0.progress.processed == 3 }
        try await Task.sleep(for: .milliseconds(20))
        await c.cancel(s.id)
        let cancelled = try await waitFor(c, s.id) { $0.status == .cancelled }
        try await Task.sleep(for: .milliseconds(50))
        let cancellations = await matcher.cancellations
        XCTAssertEqual(cancellations, 2, "both hanging matches were cancelled")
        XCTAssertEqual(cancelled.progress.failed, 0, "cancellation isn't a failure")
        XCTAssertTrue(writer.playlists.isEmpty)
        let persisted = await store.session(s.id)?.status
        XCTAssertEqual(persisted, .cancelled)
        let none = await unmatched.all()
        XCTAssertTrue(none.isEmpty)
        await c.start(s.id)
        let stays = await c.session(s.id)?.status
        XCTAssertEqual(stays, .cancelled)
        do {
            _ = try await c.apply(s.id)
            XCTFail("apply after cancel must throw")
        } catch {
            XCTAssertEqual(error as? TransferCoordinatorError, .sessionCancelled)
        }
    }

    func testRetryFailedRematchesOnlyFailedTracks() async throws {
        let matcher = FakeMatcher(["t1": .failOnce(song("fixed")), "t3": .failOnce(song("fixed3"))])
        let (c, _, _) = makeCoordinator(matcher)
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ["t0", "t1", "t2", "t3"])], options: TransferOptions())
        let failed = try await runToEnd(c, s.id)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.progress.failed, 2)
        XCTAssertNotNil(failed.errorMessage)
        XCTAssertEqual(failed.result(playlistID: "p1", trackID: "t1")?.decision, .failed)
        XCTAssertTrue(writer.playlists.isEmpty)

        await c.retryFailed(s.id)
        let done = try await waitFor(c, s.id) { $0.status == .completed }
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-t0", "v-fixed", "v-t2", "v-fixed3"])
        let calls = await matcher.calls
        XCTAssertEqual(calls, ["t0": 1, "t1": 2, "t2": 1, "t3": 2])
        XCTAssertEqual(done.report?.failures, [])
    }

    func testRetrySingleTrackThenApplyAnywayRecordsFailures() async throws {
        let matcher = FakeMatcher(["t1": .failOnce(song("fixed")), "t2": .fail])
        let (c, _, unmatched) = makeCoordinator(matcher)
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ["t0", "t1", "t2"])], options: TransferOptions())
        _ = try await runToEnd(c, s.id)
        try await c.retry(s.id, playlistID: "p1", trackID: "t1")
        let afterRetryFetched = await c.session(s.id)
        let afterRetry = try XCTUnwrap(afterRetryFetched)
        XCTAssertEqual(afterRetry.result(playlistID: "p1", trackID: "t1")?.decision, .autoAccepted)
        XCTAssertEqual(afterRetry.status, .failed, "t2 still failed")
        do {
            try await c.retry(s.id, playlistID: "p1", trackID: "t2")
            XCTFail("retry should rethrow")
        } catch {
            XCTAssertEqual(error as? TransferError, .network("offline"))
        }
        let report = try await c.apply(s.id)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-t0", "v-fixed"])
        XCTAssertEqual(report.unmatched, 1)
        XCTAssertEqual(report.failures.count, 1)
        let items = await unmatched.all()
        XCTAssertEqual(items.map(\.sourceTrack.id), ["t2"])
        XCTAssertEqual(items.first?.intendedIndex, 2)
    }

    func testEventsReachMultipleSubscribers() async throws {
        let matcher = FakeMatcher(delay: .milliseconds(1))
        let (c, _, _) = makeCoordinator(matcher)
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", (0..<10).map { "t\($0)" })], options: TransferOptions())
        func collect() -> Task<(progress: [TransferProgress], finished: TransferSession?), Never> {
            let stream = c.events()
            return Task {
                var progress: [TransferProgress] = []
                for await event in stream {
                    switch event {
                    case let .progress(id, p) where id == s.id: progress.append(p)
                    case let .finished(session) where session.id == s.id: return (progress, session)
                    default: break
                    }
                }
                return (progress, nil)
            }
        }
        let a = collect()
        let b = collect()
        await c.start(s.id)
        for task in [a, b] {
            let result = await task.value
            XCTAssertEqual(result.finished?.status, .completed)
            XCTAssertFalse(result.progress.isEmpty)
            XCTAssertNotNil(result.progress.first(where: { $0.phase == .matching })?.startedAt)
            XCTAssertEqual(result.progress.last?.processed, 10)
            XCTAssertEqual(result.progress.last?.total, 10)
            XCTAssertEqual(result.progress.last?.matched, 10)
            XCTAssertEqual(result.progress.last?.phase, .finished)
        }
    }

    func testMarkInterruptedOnLaunch() async throws {
        let store = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let running = TransferSession(providerID: .file, title: "r", status: .running, playlists: [playlist("p1", "Mix", ["t0"])])
        let paused = TransferSession(providerID: .file, title: "p", status: .paused, playlists: [playlist("p1", "Mix", ["t0"])])
        try await store.save(running)
        try await store.save(paused)
        let c = TransferCoordinator(store: store, unmatched: UnmatchedTrackStore(directory: dir), matcher: FakeMatcher(), writer: writer)
        await c.markInterruptedSessionsOnLaunch()
        let reopened = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let r = await reopened.session(running.id)?.status
        let p = await reopened.session(paused.id)?.status
        XCTAssertEqual(r, .interrupted)
        XCTAssertEqual(p, .paused)
        let all = await c.sessions().count
        XCTAssertEqual(all, 2)
        try await c.remove(running.id)
        let remaining = await TransferSessionStore(directory: dir.appendingPathComponent("Sessions")).all().map(\.id)
        XCTAssertEqual(remaining, [paused.id])
        let fromCoordinator = await c.sessions().map(\.id)
        XCTAssertEqual(fromCoordinator, [paused.id])
    }

    // MARK: Review

    func testReviewResolutionFlows() async throws {
        let matcher = FakeMatcher([
            "p": .potential([song("p1"), song("p2")]),
            "q": .ambiguous([song("q1"), song("q2")]),
            "r": .potential([song("r1")]),
            "s": .potential([song("s1")]),
        ])
        let memory = FakeMemory()
        let (c, _, unmatched) = makeCoordinator(matcher, memory: memory)
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("pl", "Mix", ["a", "p", "q", "r", "s", "b"])], options: TransferOptions())
        let review = try await runToEnd(c, s.id)
        XCTAssertEqual(review.status, .awaitingReview)
        XCTAssertEqual(review.pendingReviewCount, 4)
        XCTAssertEqual(review.progress.needsReview, 4)
        XCTAssertTrue(writer.playlists.isEmpty)

        do {
            try await c.resolve(s.id, playlistID: "pl", trackID: "q", decision: .manual, song: nil)
            XCTFail("manual needs a song")
        } catch { XCTAssertEqual(error as? TransferCoordinatorError, .songRequired) }
        do {
            try await c.resolve(s.id, playlistID: "pl", trackID: "q", decision: .autoAccepted, song: song("q1"))
            XCTFail("autoAccepted isn't a user decision")
        } catch { XCTAssertEqual(error as? TransferCoordinatorError, .invalidDecision(.autoAccepted)) }

        try await c.resolve(s.id, playlistID: "pl", trackID: "p", decision: .accepted, song: nil)
        try await c.resolve(s.id, playlistID: "pl", trackID: "q", decision: .manual, song: song("manual"))
        try await c.resolve(s.id, playlistID: "pl", trackID: "r", decision: .rejected, song: nil)
        try await c.resolve(s.id, playlistID: "pl", trackID: "s", decision: .skipped, song: nil)
        let resolvedFetched = await c.session(s.id)
        let resolved = try XCTUnwrap(resolvedFetched)
        XCTAssertEqual(resolved.pendingReviewCount, 0)
        XCTAssertEqual(resolved.progress.needsReview, 0)
        XCTAssertEqual(resolved.progress.matched, 4)

        let report = try await c.apply(s.id)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-a", "v-p1", "v-manual", "v-b"])
        XCTAssertEqual(report.unmatched, 1)
        XCTAssertEqual(report.skipped, 1)
        let items = await unmatched.all()
        XCTAssertEqual(items.map(\.sourceTrack.id), ["r"], "rejected goes to Unmatched Music, skipped doesn't")
        XCTAssertEqual(items.first?.intendedIndex, 3)
        XCTAssertEqual(items.first?.reason, .potential)
        try await Task.sleep(for: .milliseconds(50))
        let remembered = Set(await memory.remembered)
        XCTAssertTrue(remembered.isSuperset(of: ["v-a", "v-b", "v-p1", "v-manual"]))
        XCTAssertFalse(remembered.contains("v-r1"))

        do {
            try await c.resolve(s.id, playlistID: "pl", trackID: "r", decision: .accepted, song: song("late"))
            XCTFail("completed sessions can't change")
        } catch { XCTAssertEqual(error as? TransferCoordinatorError, .sessionFinished) }
    }

    func testUncertainMatchesSkippedWhenReviewIsOff() async throws {
        let matcher = FakeMatcher(["p": .potential([song("p1")]), "u": .unavailable])
        let (c, _, unmatched) = makeCoordinator(matcher)
        var options = TransferOptions()
        options.reviewUncertainMatches = false
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("pl", "Mix", ["a", "p", "u"])], options: options)
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-a"])
        // Left out of the playlist by the options, but kept in Unmatched Music to resolve later.
        XCTAssertEqual(done.report?.skipped, 0)
        XCTAssertEqual(done.report?.unmatched, 2)
        let items = await unmatched.all()
        XCTAssertEqual(Set(items.map(\.sourceTrack.id)), ["p", "u"])
        XCTAssertEqual(items.first { $0.sourceTrack.id == "u" }?.intendedIndex, 1)
    }

    func testTracksTheListenerSkipsStayOutOfUnmatchedMusic() async throws {
        let matcher = FakeMatcher(["p": .potential([song("p1")])])
        let (c, _, unmatched) = makeCoordinator(matcher)
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("pl", "Mix", ["a", "p"])], options: TransferOptions())
        let review = try await runToEnd(c, s.id)
        XCTAssertEqual(review.status, .awaitingReview)
        try await c.resolve(s.id, playlistID: "pl", trackID: "p", decision: .skipped, song: nil)
        let report = try await c.apply(s.id)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(report.unmatched, 0)
        let items = await unmatched.all()
        XCTAssertTrue(items.isEmpty)
    }

    // MARK: Apply

    func testApplyIsIdempotent() async throws {
        let (c, _, unmatched) = makeCoordinator(FakeMatcher(["u": .unavailable]))
        var options = TransferOptions()
        options.skipUnavailableTracks = false
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "One", ["a", "u"]), playlist("p2", "Two", ["b"])], options: options)
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(done.status, .completed)
        let again = try await c.apply(s.id)
        XCTAssertEqual(writer.playlists.count, 2)
        XCTAssertEqual(again.playlistsCreated, 2)
        XCTAssertEqual(again.tracksImported, 2)
        let items = await unmatched.all()
        XCTAssertEqual(items.count, 1)
    }

    func testApplyAfterCrashMidwayDoesNotDuplicate() async throws {
        let (c1, store, _) = makeCoordinator(FakeMatcher(["r": .potential([song("r1")])]))
        let s = try await c1.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "One", ["a"]), playlist("p2", "Two", ["b", "r"])], options: TransferOptions())
        _ = try await runToEnd(c1, s.id)
        try await c1.resolve(s.id, playlistID: "p2", trackID: "r", decision: .accepted, song: nil)
        // Simulate a crash right after the first playlist was written and recorded.
        let crashedFetched = await store.session(s.id)
        var crashed = try XCTUnwrap(crashedFetched)
        let writtenID = writer.createImportedPlaylist(name: "One", description: nil, songs: [song("a")], folderName: nil)
        crashed.applied["p1"] = AppliedPlaylistRecord(sourcePlaylistID: "p1", mode: .created, playlistID: writtenID, playlistName: "One", addedSongIDs: ["v-a"])
        crashed.status = .running
        try await store.save(crashed)

        let reopened = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let c2 = TransferCoordinator(store: reopened, unmatched: UnmatchedTrackStore(directory: dir), matcher: FakeMatcher(), writer: writer)
        await c2.markInterruptedSessionsOnLaunch()
        let report = try await c2.apply(s.id)
        XCTAssertEqual(writer.playlists.map(\.name).sorted(), ["One", "Two"])
        XCTAssertEqual(writer.songs(named: "Two"), ["v-b", "v-r1"])
        XCTAssertEqual(report.playlistsCreated, 2)
        XCTAssertEqual(report.tracksImported, 3)
    }

    func testCrashBetweenWriteAndRecordIsAdoptedNotRepeated() async throws {
        let (c1, store, _) = makeCoordinator(FakeMatcher(["r": .potential([song("r1")])]))
        let s = try await c1.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "One", ["a", "b", "r"])], options: TransferOptions())
        let review = try await runToEnd(c1, s.id)
        XCTAssertEqual(review.status, .awaitingReview)
        // The intent was saved and the playlist written, then the app died before recording it.
        let fetched = await store.session(s.id)
        var crashed = try XCTUnwrap(fetched)
        let before = writer.playlists.map(\.id)
        _ = writer.createImportedPlaylist(name: "One", description: nil, songs: [song("a"), song("b")], folderName: nil)
        crashed.pendingWrites = ["p1": PendingPlaylistWrite(
            sourcePlaylistID: "p1", existingPlaylistIDs: before, targetPlaylistID: nil,
            expectedSongIDs: ["v-a", "v-b"], addedSongIDs: ["v-a", "v-b"], previousSongs: nil, mode: .created,
            startedAt: Date().addingTimeInterval(-0.5))]
        crashed.applied = [:]
        crashed.status = .running
        try await store.save(crashed)

        let reopened = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let c2 = TransferCoordinator(store: reopened, unmatched: UnmatchedTrackStore(directory: dir), matcher: FakeMatcher(), writer: writer)
        await c2.markInterruptedSessionsOnLaunch()
        let report = try await c2.apply(s.id)
        XCTAssertEqual(writer.playlists.map(\.name), ["One"], "the interrupted write is adopted, not repeated")
        XCTAssertEqual(report.playlistsCreated, 1)
        let after = await c2.session(s.id)
        XCTAssertNil(after?.pendingWrites?["p1"])
        XCTAssertNotNil(after?.applied["p1"]?.playlistID)
    }

    func testIntentWithoutAWriteStillWrites() async throws {
        let (c1, store, _) = makeCoordinator(FakeMatcher())
        let s = try await c1.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "One", ["a"])], options: TransferOptions())
        await c1.pause(s.id)
        let fetched = await store.session(s.id)
        var crashed = try XCTUnwrap(fetched)
        crashed.pendingWrites = ["p1": PendingPlaylistWrite(
            sourcePlaylistID: "p1", existingPlaylistIDs: [], targetPlaylistID: nil, expectedSongIDs: ["v-a"],
            addedSongIDs: ["v-a"], previousSongs: nil, mode: .created)]
        crashed.status = .interrupted
        try await store.save(crashed)
        let reopened = TransferSessionStore(directory: dir.appendingPathComponent("Sessions"))
        let c2 = TransferCoordinator(store: reopened, unmatched: UnmatchedTrackStore(directory: dir), matcher: FakeMatcher(), writer: writer)
        await c2.resume(s.id)
        _ = try await waitFor(c2, s.id) { $0.status == .completed }
        XCTAssertEqual(writer.songs(named: "One"), ["v-a"])
        XCTAssertEqual(writer.playlists.count, 1)
    }

    func testImportIntoThisPlaylistTargetsByIDNotName() async throws {
        let first = writer.createImportedPlaylist(name: "Road Trip", description: nil, songs: [song("x")], folderName: nil)
        let second = writer.createImportedPlaylist(name: "Road Trip", description: nil, songs: [song("y")], folderName: nil)
        let (c, _, _) = makeCoordinator(FakeMatcher())
        var options = TransferOptions()
        options.mergeTargetPlaylistIDs = ["src": second]
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("src", "Something Else", ["a", "y"])], options: options)
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(writer.playlist(withID: second)?.songs.map(\.videoId), ["v-y", "v-a"])
        XCTAssertEqual(writer.playlist(withID: first)?.songs.map(\.videoId), ["v-x"])
        XCTAssertEqual(writer.playlists.count, 2)
        XCTAssertEqual(done.report?.playlistsMerged, 1)
        try await c.undo(s.id)
        XCTAssertEqual(writer.playlist(withID: second)?.songs.map(\.videoId), ["v-y"])
    }

    func testConflictPolicies() async throws {
        let existingSongs = [song("x"), song("a")]
        func run(_ policy: TransferConflictPolicy, renames: [String: String] = [:]) async throws -> (TransferSession, String) {
            writer = InMemoryLibraryWriter()
            let existingID = writer.add("Road Trip", songs: existingSongs)
            try? FileManager.default.removeItem(at: dir)
            let (c, _, _) = makeCoordinator(FakeMatcher())
            var options = TransferOptions()
            options.conflictOverrides = ["p1": policy]
            options.renames = renames
            let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "road trip", ["a", "b"])], options: options)
            let done = try await runToEnd(c, s.id)
            XCTAssertEqual(done.status, .completed, "\(policy)")
            if policy == .merge || policy == .replace {
                try await c.undo(s.id)
                XCTAssertEqual(writer.playlist(withID: existingID)?.songs, existingSongs, "undo restores \(policy)")
                let undone = await c.session(s.id)
                XCTAssertEqual(undone?.status, .cancelled)
                XCTAssertEqual(undone?.applied.isEmpty, true)
            }
            return (done, existingID)
        }

        var (done, existingID) = try await run(.createSeparate)
        XCTAssertEqual(writer.playlists.map(\.name), ["Road Trip", "road trip (2)"])
        XCTAssertEqual(done.report?.playlistsCreated, 1)

        // Merge without preserved duplicates leaves out songs already there.
        writer = InMemoryLibraryWriter()
        (done, existingID) = try await run(.merge)
        XCTAssertEqual(done.applied["p1"]?.mode, .merged)
        XCTAssertEqual(done.applied["p1"]?.addedSongIDs, ["v-b"])
        XCTAssertEqual(done.applied["p1"]?.previousSongs, existingSongs)
        XCTAssertEqual(done.report?.playlistsMerged, 1)
        XCTAssertEqual(done.report?.duplicatesSkipped, 1)
        XCTAssertEqual(writer.playlists.count, 1)

        (done, existingID) = try await run(.replace)
        XCTAssertEqual(done.applied["p1"]?.mode, .replaced)
        XCTAssertEqual(done.report?.playlistsReplaced, 1)

        (done, existingID) = try await run(.skip)
        XCTAssertEqual(done.applied["p1"]?.mode, .skipped)
        XCTAssertEqual(done.report?.playlistsSkipped, 1)
        XCTAssertEqual(writer.playlists.count, 1)
        XCTAssertEqual(writer.playlist(withID: existingID)?.songs, existingSongs)

        (done, _) = try await run(.rename, renames: ["p1": "  Summer  "])
        XCTAssertEqual(writer.playlists.map(\.name), ["Road Trip", "Summer"])
        (done, _) = try await run(.rename)
        XCTAssertEqual(writer.playlists.map(\.name), ["Road Trip", "road trip (Imported)"])
    }

    func testMergeAndReplaceWrittenSongs() async throws {
        for policy in [TransferConflictPolicy.merge, .replace] {
            writer = InMemoryLibraryWriter()
            _ = writer.add("Road Trip", songs: [song("x")])
            try? FileManager.default.removeItem(at: dir)
            let (c, _, _) = makeCoordinator(FakeMatcher())
            var options = TransferOptions()
            options.conflictPolicy = policy
            let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "Road Trip", ["a", "b"])], options: options)
            _ = try await runToEnd(c, s.id)
            XCTAssertEqual(writer.songs(named: "Road Trip"), policy == .merge ? ["v-x", "v-a", "v-b"] : ["v-a", "v-b"])
        }
    }

    func testWriterFailureRollsBackThisApply() async throws {
        writer.failCreateOnCall = 2
        let (c, store, unmatched) = makeCoordinator(FakeMatcher())
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "One", ["a"]), playlist("p2", "Two", ["b"])], options: TransferOptions())
        let failed = try await runToEnd(c, s.id)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertNotNil(failed.errorMessage)
        XCTAssertTrue(failed.applied.isEmpty)
        XCTAssertTrue(writer.playlists.isEmpty, "the first playlist was rolled back")
        let persisted = await store.session(s.id)
        XCTAssertEqual(persisted?.applied.isEmpty, true)
        let items = await unmatched.all()
        XCTAssertTrue(items.isEmpty)

        do {
            writer.failCreateOnCall = 3
            _ = try await c.apply(s.id)
            XCTFail("second attempt fails on its first create too")
        } catch {
            guard case .applyFailed = error as? TransferCoordinatorError else { return XCTFail("\(error)") }
        }
        writer.failCreateOnCall = nil
        let report = try await c.apply(s.id)
        XCTAssertEqual(report.playlistsCreated, 2)
        XCTAssertEqual(writer.playlists.map(\.name), ["One", "Two"])
    }

    func testDuplicatesPreservedOrSkippedInOrder() async throws {
        let titles = ["1": "A", "2": "B", "3": "A", "4": "C", "5": "B"]
        for preserve in [false, true] {
            writer = InMemoryLibraryWriter()
            try? FileManager.default.removeItem(at: dir)
            let (c, _, _) = makeCoordinator(FakeMatcher())
            var options = TransferOptions()
            options.preserveDuplicates = preserve
            let s = try await c.createSession(
                provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ["1", "2", "3", "4", "5"], titles: titles)], options: options)
            let done = try await runToEnd(c, s.id)
            if preserve {
                XCTAssertEqual(writer.songs(named: "Mix"), ["v-A", "v-B", "v-A", "v-C", "v-B"])
                XCTAssertEqual(done.report?.duplicatesPreserved, 2)
                XCTAssertEqual(done.report?.duplicatesSkipped, 0)
            } else {
                XCTAssertEqual(writer.songs(named: "Mix"), ["v-A", "v-B", "v-C"])
                XCTAssertEqual(done.report?.duplicatesPreserved, 0)
                XCTAssertEqual(done.report?.duplicatesSkipped, 2)
            }
        }
    }

    func testOptionsNamesDescriptionsAndFolder() async throws {
        let (c, _, _) = makeCoordinator(FakeMatcher())
        var options = TransferOptions()
        options.preservePlaylistNames = false
        options.preserveDescriptions = false
        options.collectionFolderName = "From Spotify"
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "One", ["a"]), playlist("p2", "Two", ["b"])], options: TransferOptions())
        try await c.setOptions(s.id, options)
        _ = try await runToEnd(c, s.id)
        XCTAssertEqual(writer.playlists.map(\.name), ["Imported Playlist 1", "Imported Playlist 2"])
        XCTAssertTrue(writer.playlists.allSatisfy { $0.description == nil && $0.folderId == "From Spotify" })
        do {
            try await c.setOptions(s.id, TransferOptions())
            XCTFail("options are locked after apply")
        } catch { XCTAssertEqual(error as? TransferCoordinatorError, .sessionFinished) }
    }

    func testLikedSongsImportAndUndo() async throws {
        writer.setLiked(true, song: song("b"))
        let (c, _, _) = makeCoordinator(FakeMatcher())
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("liked", "Liked Songs", ["a", "b", "c"], kind: .likedSongs)], options: TransferOptions())
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(writer.songs(named: "Liked Songs (from Spotify)"), ["v-a", "v-b", "v-c"])
        XCTAssertEqual(writer.liked.map(\.videoId), ["v-a", "v-c", "v-b"], "newly liked keep source order on top")
        XCTAssertEqual(done.applied["liked"]?.likedSongIDs, ["v-a", "v-c"])
        XCTAssertEqual(done.report?.favoritesAdded, 2)

        try await c.undo(s.id)
        XCTAssertTrue(writer.playlists.isEmpty)
        XCTAssertEqual(writer.liked.map(\.videoId), ["v-b"], "songs liked before the import stay liked")
        let undone = await c.session(s.id)
        XCTAssertEqual(undone?.status, .cancelled)
        XCTAssertNil(undone?.report)
    }

    func testLikedSongsWithSkipPolicyOnlyLikes() async throws {
        _ = writer.add("Liked Songs (from Spotify)", songs: [])
        let (c, _, _) = makeCoordinator(FakeMatcher())
        var options = TransferOptions()
        options.conflictPolicy = .skip
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("liked", "Liked", ["a"], kind: .likedSongs)], options: options)
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(done.applied["liked"]?.mode, .likedOnly)
        XCTAssertEqual(writer.liked.map(\.videoId), ["v-a"])
        XCTAssertEqual(writer.playlists.count, 1)
    }

    // MARK: Unmatched Music

    func testUnmatchedIntendedIndexAndResolveRestoresPosition() async throws {
        let matcher = FakeMatcher(["x": .unavailable, "y": .unavailable, "z": .unavailable])
        let (c, _, unmatched) = makeCoordinator(matcher)
        var options = TransferOptions()
        options.skipUnavailableTracks = false
        let s = try await c.createSession(
            provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ["x", "a", "y", "z", "b"])], options: options)
        let done = try await runToEnd(c, s.id)
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(done.report?.unmatched, 3)
        let playlistID = try XCTUnwrap(done.applied["p1"]?.playlistID)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-a", "v-b"])
        var items = await unmatched.all()
        XCTAssertEqual(items.map(\.sourceTrack.id), ["x", "y", "z"])
        XCTAssertEqual(items.map(\.intendedIndex), [0, 1, 1])
        XCTAssertTrue(items.allSatisfy { $0.destinationPlaylistID == playlistID })

        // Resolve out of order; each lands where it belonged.
        let z = items[2].id, x = items[0].id, y = items[1].id
        var used = try await unmatched.resolve(id: z, with: song("Z"), fallbackPlaylistID: nil, writer: writer)
        XCTAssertEqual(used, playlistID)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-a", "v-Z", "v-b"])
        used = try await unmatched.resolve(id: x, with: song("X"), fallbackPlaylistID: nil, writer: writer)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-X", "v-a", "v-Z", "v-b"])
        used = try await unmatched.resolve(id: y, with: song("Y"), fallbackPlaylistID: nil, writer: writer)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-X", "v-a", "v-Y", "v-Z", "v-b"])
        items = await unmatched.all()
        XCTAssertTrue(items.isEmpty)
    }

    func testResolveFallsBackWhenDestinationDeleted() async throws {
        let (c, _, unmatched) = makeCoordinator(FakeMatcher(["x": .unavailable]))
        var options = TransferOptions()
        options.skipUnavailableTracks = false
        let s = try await c.createSession(provider: .spotify, title: "x", playlists: [playlist("p1", "Mix", ["a", "x"])], options: options)
        let done = try await runToEnd(c, s.id)
        writer.deleteImportedPlaylist(id: try XCTUnwrap(done.applied["p1"]?.playlistID))
        let itemFetched = await unmatched.all().first
        let item = try XCTUnwrap(itemFetched)

        let none = try await unmatched.resolve(id: item.id, with: song("X"), fallbackPlaylistID: nil, writer: writer)
        XCTAssertNil(none)
        let kept = await unmatched.all().count
        XCTAssertEqual(kept, 1, "nothing written, item kept")

        let other = writer.add("Other", songs: [song("o")])
        let used = try await unmatched.resolve(id: item.id, with: song("X"), fallbackPlaylistID: other, writer: writer)
        XCTAssertEqual(used, other)
        XCTAssertEqual(writer.songs(named: "Other"), ["v-o", "v-X"])
        let left = await unmatched.all().count
        XCTAssertEqual(left, 0)
    }

    func testDuplicateTrackIDsAreMadeUnique() async throws {
        let (c, _, _) = makeCoordinator(FakeMatcher())
        let p = SourcePlaylist(id: "p1", providerID: .file, name: "Mix", tracks: [track("t", 0, title: "A"), track("t", 1, title: "B")])
        let s = try await c.createSession(provider: .file, title: "x", playlists: [p], options: TransferOptions())
        XCTAssertEqual(s.playlists[0].tracks?.map(\.id), ["t", "t#2"])
        _ = try await runToEnd(c, s.id)
        XCTAssertEqual(writer.songs(named: "Mix"), ["v-A", "v-B"])
    }
}
