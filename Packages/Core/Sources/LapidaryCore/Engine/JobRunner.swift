import Foundation

/// One card: every attempt of one job, in order, so its events are totally ordered.
struct JobRunner: Sendable {
    let transport: any HTTPTransport
    let secrets: any SecretStore
    let catalog: ModelCatalog
    let clock: any Clock<Duration>
    let retry: RetryPolicy
    let timeouts: Timeouts
    let log: Log
    let emit: @Sendable (RunEvent) -> Void

    private static let maxErrorBodyBytes = 1 << 20

    func run(_ job: RunJob, plan: RunPlan, gate: ProviderGate) async {
        let elapsed = clock.stopwatch()
        do {
            let result = try await attempts(job, plan: plan, gate: gate, elapsed: elapsed)
            log("job finished", .provider(job.account.kind), .model(job.account.model), .attempt(result.attempts))
            emit(.finished(job.id, result))
        } catch {
            // No per-job cancelled events: `.runCompleted(cancelled: true)` says it all.
            if Task.isCancelled { return }
            log("job failed", .provider(job.account.kind), .model(job.account.model))
            emit(.failed(job.id, Self.normalize(error)))
        }
    }

    private func attempts(_ job: RunJob, plan: RunPlan, gate: ProviderGate,
                          elapsed: @Sendable () -> Duration) async throws -> CardResult {
        let adapter = wireAdapter(for: job.account.wire)
        let policy = catalog.policy(for: job.account)
        let key = try await loadKey(for: job.account)
        let nonce = Nonce()
        let prompt = PromptBuilder.build(plan, job: job, nonce: nonce)

        var cap = min(
            job.maxOutputTokens ?? RetryPolicy.defaultOutputCap(characters: plan.text.count),
            policy.maxOutputTokensCap
        )
        var notes: [CardNote] = []
        var attempt = 0, transientRetries = 0, raisedCap = false

        func card(_ text: String, _ finish: Finish, usage: TokenUsage? = nil) -> CardResult {
            let diff = job.preset.showsDiff && !text.isEmpty ? WordDiff.compute(old: plan.text, new: text) : nil
            return CardResult(text: text, finish: finish, usage: usage, attempts: attempt,
                              duration: elapsed(), notes: notes, diff: diff)
        }

        while true {
            attempt += 1
            try await gate.acquire()
            emit(.started(job.id, attempt: attempt))
            log("attempt started", .provider(job.account.kind), .model(job.account.model), .attempt(attempt))

            let outcome: Result<Attempt, any Error>
            do {
                let request = try adapter.makeRequest(prompt, account: job.account, policy: policy,
                                                      key: key, maxOutputTokens: cap)
                outcome = .success(try await stream(request, adapter: adapter, job: job, nonce: nonce))
            } catch {
                outcome = .failure(error)
            }
            await gate.release()

            switch outcome {
            case .failure(let error):
                if Task.isCancelled { throw CancellationError() }
                let failure = Self.normalize(error)
                if case .refused(let detail) = failure { return card("", .refused(detail)) }
                guard failure.isTransient, transientRetries < retry.maxRetries else { throw failure }

                transientRetries += 1
                let delay = retry.delay(retry: transientRetries, after: failure)
                emit(.text(job.id, snapshot: ""))
                emit(.retrying(job.id, after: delay, reason: failure))
                log("retrying", .provider(job.account.kind), .attempt(attempt))
                try await clock.pause(for: delay)

            case .success(let result):
                notes += result.notes
                let text = OutputCleaner.clean(result.raw, nonce: nonce)
                switch result.finish {
                case .refused(let detail):
                    return card("", .refused(detail), usage: result.usage)   // partial text is discarded
                case .complete where text.isEmpty:
                    throw LapidaryError.emptyOutput
                case .truncated where text.isEmpty:
                    // Reasoning counts toward the cap, so a tight one can leave no text at all.
                    guard !raisedCap, cap < policy.maxOutputTokensCap else { throw LapidaryError.emptyOutput }
                    raisedCap = true
                    cap = min(cap * 2, policy.maxOutputTokensCap)
                    notes.append(.outputCapRaised(to: cap))
                    emit(.retrying(job.id, after: .zero, reason: .emptyOutput))
                default:
                    return card(text, result.finish, usage: result.usage)
                }
            }
        }
    }

    private func stream(_ request: URLRequest, adapter: any WireAdapter, job: RunJob, nonce: Nonce) async throws -> Attempt {
        try await clock.withDeadlines(timeouts) { beat in
            let (response, bytes) = try await transport.send(request)
            guard (200...299).contains(response.statusCode) else {
                log("http error", .provider(job.account.kind), .status(response.statusCode))
                throw await Self.httpError(response, bytes: bytes, adapter: adapter, beat: beat)
            }
            return try await read(bytes, adapter: adapter, jobID: job.id, nonce: nonce, beat: beat)
        }
    }

    private func read(_ bytes: AsyncThrowingStream<UInt8, any Error>, adapter: any WireAdapter,
                      jobID: RunJob.ID, nonce: Nonce, beat: @Sendable () -> Void) async throws -> Attempt {
        var parser = SSEParser()
        var decoder = adapter.makeDecoder()
        var attempt = AttemptState()

        func absorb(_ events: [SSEEvent]) throws {
            for event in events where !attempt.done {
                for delta in try decoder.consume(event) {
                    if attempt.apply(delta, nonce: nonce) { emit(.text(jobID, snapshot: attempt.snapshot)) }
                }
            }
        }

        for try await byte in bytes {
            beat()
            try absorb(parser.feed(CollectionOfOne(byte)))
            if attempt.done { break }
        }

        // A cancelled AsyncThrowingStream just ends, which must not read as a dropped connection.
        try Task.checkCancellation()
        if !attempt.done { try absorb(parser.finish()) }
        if parser.overflowed { throw LapidaryError.malformedStream("line over the size cap") }
        guard let finish = attempt.finish else { throw LapidaryError.network(.networkConnectionLost) }
        return Attempt(raw: attempt.raw, finish: finish, usage: attempt.usage, notes: attempt.notes)
    }

    private func loadKey(for account: ProviderAccount) async throws -> Secret? {
        let key = try? await secrets.secret(account.keyRef)
        if key == nil, catalog.provider(account.kind)?.auth != ProviderDefaults.Auth.none {
            throw LapidaryError.missingAPIKey
        }
        return key
    }

    private static func httpError(_ response: HTTPURLResponse, bytes: AsyncThrowingStream<UInt8, any Error>,
                                  adapter: any WireAdapter, beat: @Sendable () -> Void) async -> LapidaryError {
        var body = Data()
        do {
            for try await byte in bytes where body.count < maxErrorBodyBytes {
                beat()
                body.append(byte)
            }
        } catch {
            // Whatever arrived is still the best description of the failure.
        }
        var headers: [String: String] = [:]
        for case (let name as String, let value as String) in response.allHeaderFields {
            headers[name.lowercased()] = value
        }
        return adapter.mapError(status: response.statusCode, headers: headers, body: body)
    }

    private static func normalize(_ error: any Error) -> LapidaryError {
        switch error {
        case let error as LapidaryError: error
        case let error as URLError where error.code == .cancelled: .cancelled
        case let error as URLError: .network(error.code)
        case is CancellationError: .cancelled
        default: .network(.unknown)
        }
    }
}

/// What a finished attempt returns. A failed attempt throws, so its partial text goes with it.
private struct Attempt: Sendable {
    let raw: String, finish: Finish, usage: TokenUsage?, notes: [CardNote]
}

private struct AttemptState {
    var raw = ""
    var snapshot = ""
    var finish: Finish?
    var usage: TokenUsage?
    var notes: [CardNote] = []
    var done = false

    /// Returns true when the visible text changed.
    mutating func apply(_ delta: WireDelta, nonce: Nonce) -> Bool {
        switch delta {
        case .text(let text):
            raw += text
            let cleaned = OutputCleaner.cleanPartial(raw, nonce: nonce)
            guard cleaned != snapshot else { return false }
            snapshot = cleaned
            return true
        case .usage(let usage): self.usage = usage
        case .finish(let finish): self.finish = finish
        case .note(let note): notes.append(note)
        case .done: done = true
        }
        return false
    }
}
