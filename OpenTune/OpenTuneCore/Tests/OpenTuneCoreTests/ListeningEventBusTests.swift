import Foundation
import Testing
@testable import OpenTuneCore

private func song(_ id: String, duration: String = "3:20") -> Song {
    Song(videoId: id, title: "Title \(id)", artist: "Artist \(id)", durationText: duration)
}

@Test func sessionQualifiesAfterThirtySecondsOrHalfTheTrack() {
    let start = Date(timeIntervalSince1970: 1_000)
    let short = ListeningSession(song: song("a"), startedAt: start, listenedMs: 12_000, trackDurationMs: 200_000, endReason: .skippedNext)
    #expect(!short.countsAsPlay)
    #expect(short.isSkip)

    let thirty = ListeningSession(song: song("a"), startedAt: start, listenedMs: 30_000, trackDurationMs: 200_000, endReason: .skippedNext)
    #expect(thirty.countsAsPlay)
    #expect(!thirty.isSkip)

    let halfOfShortTrack = ListeningSession(song: song("b"), startedAt: start, listenedMs: 11_000, trackDurationMs: 20_000, endReason: .replaced)
    #expect(halfOfShortTrack.countsAsPlay)

    let finished = ListeningSession(song: song("c"), startedAt: start, listenedMs: 150_000, trackDurationMs: 200_000, endReason: .finished)
    #expect(finished.isCompleted)

    let unknownDuration = ListeningSession(song: song("d"), startedAt: start, listenedMs: 5_000, trackDurationMs: 0, endReason: .stopped)
    #expect(!unknownDuration.countsAsPlay)
    #expect(!unknownDuration.isSkip)
}

@Test func busDeliversEveryEventToEverySubscriberOnce() async {
    let bus = ListeningEventBus()
    let first = bus.events()
    let second = bus.events()
    #expect(bus.subscriberCount == 2)

    let liked = song("x")
    bus.publish(.likeChanged(song: liked, liked: true, at: Date()))
    bus.publish(.historyCleared(at: Date()))

    for stream in [first, second] {
        var iterator = stream.makeAsyncIterator()
        guard case let .likeChanged(received, isLiked, _)? = await iterator.next() else {
            Issue.record("expected likeChanged first")
            return
        }
        #expect(received.videoId == "x")
        #expect(isLiked)
        guard case .historyCleared? = await iterator.next() else {
            Issue.record("expected historyCleared second")
            return
        }
    }
}

@Test func shuffleUpcomingKeepsCurrentAndManualEntriesAheadOfTheOrder() {
    var queue = QueueState(songs: ["a", "b", "c", "d", "e"].map { song($0) }, start: 1)
    queue.playNext(song("m"))
    queue.shuffleUpcoming(ordered: [song("e"), song("a"), song("zz")])

    #expect(queue.isShuffled)
    #expect(queue.index == 0)
    #expect(queue.songs.map(\.videoId) == ["b", "m", "e", "a", "c", "d"])

    queue.toggleShuffle()
    #expect(!queue.isShuffled)
    #expect(queue.current?.videoId == "b")
    #expect(queue.songs.map(\.videoId) == ["a", "b", "m", "c", "d", "e"])
}

@Test func shuffleUpcomingPreservesIntentionalDuplicates() {
    var queue = QueueState(songs: [song("a"), song("b"), song("b"), song("c")], start: 0)
    queue.shuffleUpcoming(ordered: [song("c"), song("b"), song("b")])
    #expect(queue.songs.map(\.videoId) == ["a", "c", "b", "b"])
}
