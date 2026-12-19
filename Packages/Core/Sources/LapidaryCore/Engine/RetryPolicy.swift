public struct RetryPolicy: Sendable {
    public var maxRetries = 2
    public var baseDelay: Duration = .milliseconds(500)
    public var maxDelay: Duration = .seconds(8)
    public var jitter: @Sendable () -> Duration

    public init(jitter: @escaping @Sendable () -> Duration = { .milliseconds(Int.random(in: 0..<250)) }) {
        self.jitter = jitter
    }

    /// `Retry-After`, or `0.5s * 2^n` plus jitter, capped. `retry` counts from 1.
    public func delay(retry: Int, after error: LapidaryError) -> Duration {
        min(maxDelay, error.retryAfter ?? baseDelay * (1 << (retry - 1)) + jitter())
    }

    public static func defaultOutputCap(characters: Int) -> Int {
        max(1024, characters / 3 * 2 + 256)
    }

    /// The cap for retrying a cut-off result: twice what that run was allowed. A job with no cap
    /// of its own ran on the default for its input, and the engine may have raised it since.
    public static func longerOutputCap(jobCap: Int?, characters: Int, notes: [CardNote] = []) -> Int {
        let raised = notes.compactMap { note in
            if case .outputCapRaised(let cap) = note { cap } else { nil }
        }.max() ?? 0
        return max(jobCap ?? max(2048, defaultOutputCap(characters: characters)), raised, 1024) * 2
    }
}

public struct Timeouts: Sendable {
    public var firstByte: Duration = .seconds(20)
    public var idle: Duration = .seconds(30)
    public var total: Duration = .seconds(90)

    public init() {}
}
