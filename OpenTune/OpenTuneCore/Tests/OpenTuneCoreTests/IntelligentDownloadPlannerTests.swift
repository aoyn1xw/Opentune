import Foundation
import Testing
@testable import OpenTuneCore

private let planNow = Date(timeIntervalSince1970: 1_800_000_000)
private let megabyte: Int64 = 1 << 20
private let day: TimeInterval = 86_400

private func planSong(_ id: String, artist: String = "Artist") -> Song {
    Song(videoId: id, title: "Title \(id)", artist: artist, durationText: "3:00")
}

private func enabledPreferences(_ configure: (inout IntelligentDownloadPreferences) -> Void = { _ in }) -> IntelligentDownloadPreferences {
    var preferences = IntelligentDownloadPreferences()
    preferences.isEnabled = true
    preferences.enabledSources = Set(IntelligentDownloadSource.allCases)
    preferences.storageLimitBytes = 100 * megabyte
    configure(&preferences)
    return preferences
}

private func ledger(_ completed: [(id: String, bytes: Int64, completedDaysAgo: Double, playedDaysAgo: Double?)]) -> IntelligentDownloadLedger {
    var ledger = IntelligentDownloadLedger()
    for item in completed {
        let completedAt = planNow.addingTimeInterval(-item.completedDaysAgo * day)
        ledger.recordQueued(planSong(item.id), source: .favorites, at: completedAt)
        ledger.markCompleted(item.id, bytes: item.bytes, at: completedAt)
        if let played = item.playedDaysAgo {
            ledger.markPlayed(item.id, at: planNow.addingTimeInterval(-played * day))
        }
    }
    return ledger
}

private func goodConditions() -> IntelligentDownloadConditions {
    IntelligentDownloadConditions(isOnline: true, isWiFi: true, isCharging: true, isLowPowerMode: false, isThermallyConstrained: false, freeDiskBytes: 10 << 30)
}

@Suite struct IntelligentDownloadPlannerTests {
    @Test func intelligentDownloadsAreOffByDefaultAndDecodeAdditively() throws {
        let defaults = IntelligentDownloadPreferences()
        #expect(!defaults.isEnabled)
        #expect(defaults.wifiOnly)
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: defaults, conditions: goodConditions()) == .disabled)

        let decoded = try JSONDecoder().decode(IntelligentDownloadPreferences.self, from: Data(#"{"isEnabled":true,"sourceOrder":["predicted","predicted"]}"#.utf8))
        #expect(decoded.isEnabled)
        #expect(decoded.sourceOrder.first == .predicted)
        #expect(Set(decoded.sourceOrder) == Set(IntelligentDownloadSource.allCases))
        #expect(decoded.sourceOrder.count == IntelligentDownloadSource.allCases.count)
        #expect(decoded.storageLimitBytes == 1 << 30)

        let plan = IntelligentDownloadPlanner.plan(
            preferences: defaults,
            candidates: [.favorites: [planSong("a")]],
            downloadedIds: [],
            ledger: IntelligentDownloadLedger(),
            averageTrackBytes: megabyte,
            now: planNow
        )
        #expect(plan.enqueue.isEmpty)
        #expect(plan.evictions.isEmpty)
    }

    @Test func downloadJobOriginDefaultsToManualForExistingQueues() throws {
        let legacy = try JSONEncoder().encode(DownloadJob(song: planSong("legacy")))
        var object = try #require(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object.removeValue(forKey: "origin")
        let decoded = try JSONDecoder().decode(DownloadJob.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.origin == .manual)
        #expect(!decoded.isAutomatic)

        let automatic = DownloadJob(song: planSong("auto"), priority: .low, origin: .automatic)
        let roundTrip = try JSONDecoder().decode(DownloadJob.self, from: JSONEncoder().encode(automatic))
        #expect(roundTrip.isAutomatic)
    }

    @Test func gateReportsWhyItIsWaiting() {
        var preferences = enabledPreferences { $0.wifiOnly = true; $0.chargingOnly = true }
        var conditions = goodConditions()
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == nil)

        conditions.isOnline = false
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .offline)
        conditions.isOnline = true
        conditions.isWiFi = false
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .waitingForWiFi)
        preferences.wifiOnly = false
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == nil)
        conditions.isCharging = false
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .waitingForPower)
        preferences.chargingOnly = false
        conditions.isLowPowerMode = true
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .lowPowerMode)
        conditions.isLowPowerMode = false
        conditions.isThermallyConstrained = true
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .thermal)
        conditions.isThermallyConstrained = false
        conditions.freeDiskBytes = DownloadManager.minimumFreeSpaceBytes - 1
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .lowDiskSpace)
        conditions.freeDiskBytes = nil
        preferences.isPaused = true
        #expect(IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: conditions) == .paused)
        #expect(IntelligentDownloadWaitReason.waitingForWiFi.title == "Waiting for Wi-Fi")
        #expect(IntelligentDownloadWaitReason.waitingForPower.title == "Waiting for power")
        #expect(IntelligentDownloadWaitReason.storageLimitReached.title == "Storage limit reached")
    }

    @Test func enqueuePlanFitsTheStorageBudget() {
        let preferences = enabledPreferences { $0.storageLimitBytes = 10 * megabyte }
        let songs = (0..<8).map { planSong("f\($0)") }
        let plan = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: [.favorites: songs],
            downloadedIds: [],
            ledger: IntelligentDownloadLedger(),
            averageTrackBytes: 3 * megabyte,
            now: planNow,
            batchLimit: 20
        )
        #expect(plan.enqueue.map(\.song.videoId) == ["f0", "f1", "f2"])
        #expect(plan.isStorageLimited)

        let used = ledger([("owned", 6 * megabyte, 1, 0.5)])
        let withUsage = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: [.favorites: songs],
            downloadedIds: ["owned", "manual"],
            pendingAutomaticCount: 1,
            ledger: used,
            averageTrackBytes: 3 * megabyte,
            now: planNow,
            batchLimit: 20
        )
        #expect(withUsage.enqueue.isEmpty)
        #expect(withUsage.isStorageLimited)
        #expect(withUsage.projectedBytes == 6 * megabyte)

        let unknownSize = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: [.favorites: songs],
            downloadedIds: [],
            ledger: IntelligentDownloadLedger(),
            averageTrackBytes: nil,
            now: planNow,
            batchLimit: 4
        )
        #expect(unknownSize.enqueue.count == 4)
        #expect(!unknownSize.isStorageLimited)

        #expect(IntelligentDownloadPlanner.fitsBudget(expectedBytes: 4 * megabyte, usedBytes: 6 * megabyte, limitBytes: 10 * megabyte))
        #expect(!IntelligentDownloadPlanner.fitsBudget(expectedBytes: 5 * megabyte, usedBytes: 6 * megabyte, limitBytes: 10 * megabyte))
        #expect(IntelligentDownloadPlanner.fitsBudget(expectedBytes: 0, usedBytes: 9 * megabyte, limitBytes: 10 * megabyte))
        #expect(!IntelligentDownloadPlanner.fitsBudget(expectedBytes: 0, usedBytes: 10 * megabyte, limitBytes: 10 * megabyte))
        #expect(IntelligentDownloadPlanner.averageTrackBytes([4 * megabyte, 0, 6 * megabyte]) == 5 * megabyte)
        #expect(IntelligentDownloadPlanner.averageTrackBytes([]) == nil)
    }

    @Test func sourcesAreDrainedInTheConfiguredPriorityOrder() {
        let preferences = enabledPreferences {
            $0.sourceOrder = [.recentlyPlayed, .selectedPlaylists, .favorites, .frequentlyPlayed, .personalizedMixes, .predicted]
            $0.enabledSources = [.recentlyPlayed, .favorites, .selectedPlaylists]
        }
        let candidates: [IntelligentDownloadSource: [Song]] = [
            .favorites: [planSong("shared"), planSong("fav1"), planSong("fav2")],
            .recentlyPlayed: [planSong("recent1"), planSong("shared")],
            .selectedPlaylists: [planSong("list1"), planSong("downloaded"), planSong("pending"), planSong("blocked")],
            .predicted: [planSong("never")],
        ]
        let plan = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: candidates,
            downloadedIds: ["downloaded"],
            pendingIds: ["pending"],
            pendingAutomaticCount: 1,
            blockedIds: ["blocked"],
            ledger: IntelligentDownloadLedger(),
            averageTrackBytes: megabyte,
            now: planNow,
            batchLimit: 5
        )
        #expect(plan.enqueue.map(\.song.videoId) == ["recent1", "shared", "list1", "fav1"])
        #expect(plan.enqueue.map(\.source) == [.recentlyPlayed, .recentlyPlayed, .selectedPlaylists, .favorites])
        #expect(!plan.isStorageLimited)
    }

    @Test func manualDownloadsAreNeverEvicted() {
        let preferences = enabledPreferences { $0.storageLimitBytes = 5 * megabyte; $0.unusedDays = 7 }
        var owned = ledger([("auto-old", 4 * megabyte, 60, nil), ("auto-new", 4 * megabyte, 1, 0.2), ("kept", 4 * megabyte, 90, nil)])
        let promoted = owned.promoteToManual(["kept", "unknown"])
        #expect(promoted == 1)
        #expect(!owned.owns("kept"))
        #expect(owned.ownedIds == ["auto-old", "auto-new"])

        let downloaded: Set<String> = ["auto-old", "auto-new", "kept", "manual-old", "manual-big"]
        let plan = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: [:],
            downloadedIds: downloaded,
            ledger: owned,
            averageTrackBytes: 4 * megabyte,
            now: planNow
        )
        let evicted = Set(plan.evictions.map(\.videoId))
        #expect(evicted == ["auto-old"])
        #expect(evicted.isDisjoint(with: ["kept", "manual-old", "manual-big"]))
        #expect(plan.evictions.first?.reason == .unused)
        #expect(plan.projectedBytes == 4 * megabyte)

        let strict = enabledPreferences { $0.storageLimitBytes = megabyte; $0.autoRemoveUnused = false }
        let overLimit = IntelligentDownloadPlanner.plan(
            preferences: strict,
            candidates: [:],
            downloadedIds: downloaded,
            ledger: owned,
            averageTrackBytes: 4 * megabyte,
            now: planNow
        )
        #expect(Set(overLimit.evictions.map(\.videoId)) == ["auto-old", "auto-new"])
        #expect(overLimit.evictions.allSatisfy { $0.reason == .overLimit })

        let neverRemove = enabledPreferences { $0.storageLimitBytes = megabyte; $0.autoRemoveUnused = false; $0.removeWhenOverLimit = false }
        #expect(IntelligentDownloadPlanner.plan(
            preferences: neverRemove,
            candidates: [:],
            downloadedIds: downloaded,
            ledger: owned,
            averageTrackBytes: 4 * megabyte,
            now: planNow
        ).evictions.isEmpty)
    }

    @Test func evictionRemovesUnusedFirstThenLowestValue() {
        let preferences = enabledPreferences { $0.storageLimitBytes = 9 * megabyte; $0.unusedDays = 30 }
        let owned = ledger([
            ("stale-older", 2 * megabyte, 120, 100),
            ("stale", 2 * megabyte, 80, 45),
            ("low", 4 * megabyte, 10, 5),
            ("mid", 4 * megabyte, 10, 4),
            ("high", 4 * megabyte, 10, 3),
            ("playing", 4 * megabyte, 10, 9),
        ])
        let plan = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: [.favorites: [planSong("stale"), planSong("low"), planSong("fresh")]],
            downloadedIds: owned.ownedIds,
            ledger: owned,
            averageTrackBytes: 4 * megabyte,
            values: ["low": 0.2, "mid": 0.9, "high": 2.4, "playing": 0.1],
            protectedIds: ["playing"],
            now: planNow
        )
        #expect(plan.evictions.map(\.videoId) == ["stale-older", "stale", "low", "mid"])
        #expect(plan.evictions.map(\.reason) == [.unused, .unused, .overLimit, .overLimit])
        #expect(plan.projectedBytes == 8 * megabyte)
        #expect(plan.enqueue.isEmpty)
        #expect(plan.isStorageLimited)

        #expect(IntelligentDownloadPlanner.value(plays: 12, isLiked: true, preference: 0.9, lastActivity: planNow, now: planNow)
            > IntelligentDownloadPlanner.value(plays: 1, isLiked: false, preference: 0.4, lastActivity: planNow.addingTimeInterval(-60 * day), now: planNow))
    }

    @Test func removedAutomaticDownloadsComeBackOnlyAfterTheyArePlayedAgain() {
        let preferences = enabledPreferences()
        var owned = ledger([("gone", 3 * megabyte, 40, nil), ("replayed", 3 * megabyte, 40, nil)])
        let removed = owned.markRemoved(["gone", "replayed"], reason: .unused, at: planNow.addingTimeInterval(-5 * day))
        #expect(removed == 2)
        owned.markPlayed("replayed", at: planNow.addingTimeInterval(-day))
        #expect(owned.ownedIds.isEmpty)
        #expect(owned.ownedBytes == 0)

        let plan = IntelligentDownloadPlanner.plan(
            preferences: preferences,
            candidates: [.favorites: [planSong("gone"), planSong("replayed"), planSong("new")]],
            downloadedIds: [],
            ledger: owned,
            averageTrackBytes: megabyte,
            now: planNow
        )
        #expect(plan.enqueue.map(\.song.videoId) == ["replayed", "new"])

        let forgotten = owned.forgetRemovals(reason: .unused)
        #expect(forgotten == 2)
        #expect(owned.entries.isEmpty)
    }

    @Test func ledgerReconcilesWithTheRealDownloadSet() {
        var book = IntelligentDownloadLedger()
        book.recordQueued(planSong("done"), source: .favorites, at: planNow.addingTimeInterval(-3_600))
        book.recordQueued(planSong("pending"), source: .recentlyPlayed, at: planNow.addingTimeInterval(-3_600))
        book.recordQueued(planSong("failed"), source: .recentlyPlayed, at: planNow.addingTimeInterval(-3_600))
        book.recordQueued(planSong("vanished"), source: .predicted, at: planNow.addingTimeInterval(-3_600))
        book.recordQueued(planSong("deleted"), source: .favorites, at: planNow.addingTimeInterval(-7_200))
        book.markCompleted("deleted", bytes: megabyte, at: planNow.addingTimeInterval(-3_000))

        let changed = book.reconcile(downloads: ["done": 2 * megabyte], pendingIds: ["pending"], failedIds: ["failed"], now: planNow)
        #expect(changed)
        #expect(book.entries["done"]?.completedAt == planNow)
        #expect(book.entries["done"]?.bytes == 2 * megabyte)
        #expect(book.entries["pending"]?.completedAt == nil)
        #expect(book.entries["failed"] != nil)
        #expect(book.entries["vanished"] == nil)
        #expect(book.entries["deleted"]?.removalReason == .user)
        #expect(book.ownedIds == ["done", "pending", "failed"])
        #expect(book.ownedBytes == 2 * megabyte)
        let changedAgain = book.reconcile(downloads: ["done": 2 * megabyte], pendingIds: ["pending"], failedIds: ["failed"], now: planNow.addingTimeInterval(60))
        #expect(!changedAgain)

        book.pruneTombstones(now: planNow.addingTimeInterval(200 * day))
        #expect(book.entries["deleted"] == nil)
    }

    @Test func candidatesComeOnlyFromRealActivity() {
        var preferences = enabledPreferences { $0.selectedPlaylistIds = ["p2"] }
        var history: [PlayRecord] = []
        for index in 0..<3 { history.append(PlayRecord(song: planSong("often"), playedAt: planNow.addingTimeInterval(-Double(index + 20) * day))) }
        history.append(PlayRecord(song: planSong("twice"), playedAt: planNow.addingTimeInterval(-2 * day)))
        history.append(PlayRecord(song: planSong("twice"), playedAt: planNow.addingTimeInterval(-3 * day)))
        history.append(PlayRecord(song: planSong("yesterday"), playedAt: planNow.addingTimeInterval(-day)))
        var local = planSong("local-1")
        local.localFileName = "local-1.mp3"
        let library = IntelligentDownloadLibrary(
            liked: [planSong("liked"), local, planSong("liked")],
            playlists: [
                LocalPlaylist(id: "p1", name: "Ignored", songs: [planSong("ignored")], createdAt: planNow),
                LocalPlaylist(id: "p2", name: "Chosen", songs: [planSong("chosen1"), planSong("chosen2")], createdAt: planNow),
            ],
            history: history,
            librarySongs: [planSong("liked"), planSong("chosen1")],
            mixSongs: [planSong("mix1")]
        )
        var disabled = MusicMemorySnapshot.empty
        disabled.isEnabled = false

        let result = IntelligentDownloadPlanner.candidates(preferences: preferences, library: library, memory: disabled, now: planNow)
        #expect(result[.favorites]?.map(\.videoId) == ["liked"])
        #expect(result[.frequentlyPlayed]?.map(\.videoId) == ["often"])
        #expect(result[.recentlyPlayed]?.map(\.videoId) == ["yesterday", "twice"])
        #expect(result[.selectedPlaylists]?.map(\.videoId) == ["chosen1", "chosen2"])
        #expect(result[.personalizedMixes]?.map(\.videoId) == ["mix1"])
        #expect(result[.predicted]?.isEmpty == true)

        preferences.enabledSources = [.favorites]
        let narrowed = IntelligentDownloadPlanner.candidates(preferences: preferences, library: library, memory: disabled, now: planNow)
        #expect(Set(narrowed.keys) == [.favorites])
    }

    @Test func automaticCleanupRechecksPersistedOwnership() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let origins: [DownloadOrigin?] = [nil, .manual, .automatic, .automatic]
        for (i, origin) in origins.enumerated() {
            let id = String(i)
            try Data([1]).write(to: store.downloadsFolder.appendingPathComponent(id))
            #expect(store.addDownload(DownloadedSong(song: planSong(id), fileName: id, bytes: 1, loudnessDb: nil, origin: origin)))
        }
        store.keepDownloads(["2"])
        let reopened = LibraryStore(directory: directory)
        reopened.removeDownloads(videoIds: ["0", "1", "2", "3"], automaticOnly: true)
        #expect(Set(reopened.downloads.map(\.id)) == ["0", "1", "2"])
        for id in ["0", "1", "2"] {
            #expect(FileManager.default.fileExists(atPath: reopened.downloadsFolder.appendingPathComponent(id).path))
        }
        #expect(!FileManager.default.fileExists(atPath: reopened.downloadsFolder.appendingPathComponent("3").path))
        #expect(!IntelligentDownloadPlanner.fitsBudget(expectedBytes: .max, usedBytes: 1, limitBytes: .max))
    }

    @Test func ledgerStorePersistsPreferencesAndProvenance() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("intelligent-downloads-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = IntelligentDownloadLedgerStore(directory: directory)
        #expect(await store.preferences() == IntelligentDownloadPreferences())
        var preferences = IntelligentDownloadPreferences()
        preferences.isEnabled = true
        preferences.chargingOnly = true
        preferences.selectedPlaylistIds = ["p1"]
        await store.setPreferences(preferences)
        await store.update { ledger in
            ledger.recordQueued(planSong("a"), source: .frequentlyPlayed, at: planNow)
            ledger.markCompleted("a", bytes: 5 * megabyte, at: planNow)
            ledger.lastRunAt = planNow
        }
        await store.flush()

        let reopened = IntelligentDownloadLedgerStore(directory: directory)
        #expect(await reopened.preferences() == preferences)
        let book = await reopened.ledger()
        #expect(book.entries["a"]?.source == .frequentlyPlayed)
        #expect(book.entries["a"]?.bytes == 5 * megabyte)
        #expect(book.lastRunAt == planNow)
        #expect(book.ownedBytes == 5 * megabyte)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ledger.json").path))
    }
}
