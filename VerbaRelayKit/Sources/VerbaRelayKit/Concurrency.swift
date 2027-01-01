/// How many recordings of a batch may be on their way at the same time.
public enum ParallelLimit {
    public static let range = 1...5

    public static func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Runs `body` for every index below `count`, never more than `limit` at once; the next
/// one starts, in order, as soon as one has ended. After cancellation no more start.
@MainActor
public func forEachLimited(
    count: Int, limit: Int, _ body: @escaping @MainActor @Sendable (Int) async -> Void
) async {
    await withTaskGroup(of: Void.self) { group in
        var next = 0
        var running = 0
        while true {
            while running < max(limit, 1), next < count, !Task.isCancelled {
                let index = next
                group.addTask { await body(index) }
                next += 1
                running += 1
            }
            guard await group.next() != nil else { return }
            running -= 1
        }
    }
}

/// Lets one piece of work through at a time, in the order of arrival: the phone's speech
/// and language models are not run side by side.
@MainActor
public final class SerialGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Runs `body` when the gate is free. A caller that was cancelled while it waited
    /// gets `CancellationError` instead.
    public func run<T: Sendable>(_ body: @MainActor () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty {
                busy = false
            } else {
                waiting.removeFirst().resume()
            }
        }
        try Task.checkCancellation()
        return try await body()
    }
}
