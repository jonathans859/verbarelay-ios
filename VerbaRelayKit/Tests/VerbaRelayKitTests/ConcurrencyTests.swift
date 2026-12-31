import Testing
@testable import VerbaRelayKit

@MainActor
private final class Counter {
    var running = 0
    var most = 0
    var done: [Int] = []

    func work(_ index: Int) async {
        running += 1
        most = max(most, running)
        for _ in 0..<5 { await Task.yield() }
        running -= 1
        done.append(index)
    }
}

@MainActor
@Suite struct ConcurrencyTests {
    @Test(arguments: [1, 2, 5])
    func neverMoreThanTheLimitAtOnce(limit: Int) async {
        let counter = Counter()
        await forEachLimited(count: 12, limit: limit) { await counter.work($0) }
        #expect(counter.most == limit)
        #expect(counter.done.sorted() == Array(0..<12))
    }

    @Test func nothingToDoReturns() async {
        let counter = Counter()
        await forEachLimited(count: 0, limit: 3) { await counter.work($0) }
        #expect(counter.done.isEmpty)
    }

    @Test func gateRunsOneAtATime() async {
        let counter = Counter()
        let gate = SerialGate()
        await forEachLimited(count: 6, limit: 3) { index in
            try? await gate.run { await counter.work(index) }
        }
        #expect(counter.most == 1)
        #expect(counter.done.count == 6)
    }

    @Test func limitStaysInRange() {
        #expect(ParallelLimit.clamped(0) == 1)
        #expect(ParallelLimit.clamped(3) == 3)
        #expect(ParallelLimit.clamped(9) == 5)
    }
}
