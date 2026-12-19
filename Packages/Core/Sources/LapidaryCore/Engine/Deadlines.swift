import Synchronization

extension Clock<Duration> {
    /// Races `body` against the first-byte, idle and total timeouts. `body` calls `beat` on every byte.
    func withDeadlines<T: Sendable>(
        _ timeouts: Timeouts,
        _ body: @escaping @Sendable (_ beat: @escaping @Sendable () -> Void) async throws -> T
    ) async throws -> T {
        let start = now
        let pulse = Pulse<Instant>()

        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await body { pulse.beat(now) }
            }
            group.addTask {
                // Sleeps to the nearest deadline, then looks again, since a beat may have moved it.
                while true {
                    let lastBeat = pulse.last
                    let deadline = Swift.min(
                        start.advanced(by: timeouts.total),
                        lastBeat?.advanced(by: timeouts.idle) ?? start.advanced(by: timeouts.firstByte)
                    )
                    if now >= deadline { throw LapidaryError.timeout }
                    try await sleep(until: deadline, tolerance: nil)
                }
            }

            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw LapidaryError.timeout }
            return result
        }
    }

    func stopwatch() -> @Sendable () -> Duration {
        let start = now
        return { start.duration(to: now) }
    }

    func pause(for duration: Duration) async throws {
        try await sleep(until: now.advanced(by: duration), tolerance: nil)
    }
}

private final class Pulse<Instant: InstantProtocol>: Sendable {
    private let lastBeat = Mutex<Instant?>(nil)

    var last: Instant? { lastBeat.withLock { $0 } }

    func beat(_ now: Instant) { lastBeat.withLock { $0 = now } }
}
