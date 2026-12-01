import Testing
@testable import OpenTuneCore

@Test func replacingWorkPreservesCancellationOfReplacement() async {
    let scheduler = BackgroundWorkCoordinator()
    let (events, signal) = AsyncStream<String>.makeStream()
    var iterator = events.makeAsyncIterator()
    let (gate, release) = AsyncStream<Void>.makeStream()
    let (replacementGate, finish) = AsyncStream<Void>.makeStream()

    await scheduler.schedule(key: "mix", lane: .visibleUI, priority: .visibleContent) {
        signal.yield("original")
        // A dependency can finish after its caller was cancelled.
        await Task.detached { for await _ in gate { break } }.value
    }
    #expect(await iterator.next() == "original")
    await scheduler.schedule(key: "mix", lane: .visibleUI, priority: .visibleContent) {
        signal.yield("replacement")
        await Task.detached { for await _ in replacementGate { break } }.value
        signal.yield(Task.isCancelled ? "cancelled" : "finished")
    }
    #expect(await iterator.next() == "replacement")
    release.finish()
    while await scheduler.diagnostics().completedCount == 0 { await Task.yield() }
    await scheduler.cancel(key: "mix")
    finish.finish()
    #expect(await iterator.next() == "cancelled")
}
