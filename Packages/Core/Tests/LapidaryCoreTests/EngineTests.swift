import Foundation
import Synchronization
import Testing
@testable import LapidaryCore

@Suite(.timeLimit(.minutes(1))) struct EngineTests {
    private let clock = TestClock()

    // MARK: Happy path and ordering

    @Test func streamsSnapshotsThenFinishes() async throws {
        let transport = FakeTransport([.sse(Make.sse(["Hello", " world"]))])
        let engine = Make.engine(transport, clock: clock)
        let events = await drive(await engine.run(Make.plan()), clock: clock)

        #expect(events.attempts == [1])
        #expect(events.snapshots == ["Hello", "Hello world"])
        #expect(events.finished.first?.text == "Hello world")
        #expect(events.finished.first?.finish == .complete)
        #expect(events.finished.first?.attempts == 1)
        #expect(events.finished.first?.usage?.output == 5)
        #expect(events.cancelled == false)
    }

    @Test func noJobsStillCompletes() async {
        let engine = Make.engine(FakeTransport([]), clock: clock)
        let events = await drive(await engine.run(Make.plan(jobs: [])), clock: clock)
        #expect(events.count == 1)
        #expect(events.cancelled == false)
    }

    @Test func eventsAreOrderedPerJobWithOneTerminalAndRunCompletedLast() async throws {
        let clock = TestClock(skipsBackoff: true)
        let jobs = (0..<24).map { index in
            RunJob(preset: Make.preset("P\(index)"), account: Make.account(host: "h\(index).test"))
        }
        let transport = FakeTransport { request, attempt in
            let index = Int(request.url?.host?.dropFirst().prefix { $0.isNumber } ?? "") ?? 0
            switch (index % 4, attempt) {
            case (1, 0): return .status(500)
            case (2, _): return .status(401)
            case (3, 0): return .drop(partial: Make.partial(["gone"]), .networkConnectionLost)
            default: return .sse(Make.sse(["a", "b", "c"]))
            }
        }
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan(jobs: jobs)), clock: clock)

        guard case .runCompleted(cancelled: false)? = events.last else {
            Issue.record("runCompleted must be last")
            return
        }
        let completions = events.filter { if case .runCompleted = $0 { true } else { false } }
        #expect(completions.count == 1)

        for job in jobs {
            let own = events.filter { $0.jobID == job.id }
            let terminals = own.filter(\.isTerminal)
            #expect(terminals.count == 1)
            #expect(own.last?.isTerminal == true)

            guard case .started(_, attempt: 1)? = own.first else {
                Issue.record("a job must start with attempt 1")
                continue
            }
            var attempt = 0
            for event in own {
                if case .started(_, let number) = event {
                    attempt += 1
                    #expect(number == attempt)
                }
            }
        }
    }

    // MARK: Isolation

    @Test func oneCardFailsAlone() async throws {
        let bad = RunJob(preset: Make.preset("Bad"), account: Make.account(host: "bad.test"))
        let slow = RunJob(preset: Make.preset("Slow"), account: Make.account(host: "slow.test"))
        let good = RunJob(preset: Make.preset("Good"), account: Make.account(host: "good.test"))
        let latch = Latch()
        let transport = FakeTransport { request, _ in
            switch request.url?.host {
            case "bad.test": return .status(400, body: #"{"error":{"type":"invalid_request_error","message":"nope"}}"#)
            case "slow.test":
                await latch.wait()   // finishes only after the other two have reported
                return .sse(Make.sse(["slow ok"]))
            default: return .sse(Make.sse(["good ok"]))
            }
        }
        let handle = await Make.engine(transport, clock: clock).run(Make.plan(jobs: [bad, slow, good]))

        var events: [RunEvent] = []
        for await event in handle.events {
            events.append(event)
            if events.filter(\.isTerminal).count == 2 { await latch.open() }
        }

        let outcomes = Dictionary(uniqueKeysWithValues: events.compactMap { event -> (UUID, RunEvent)? in
            guard event.isTerminal, let id = event.jobID else { return nil }
            return (id, event)
        })
        #expect(outcomes.count == 3)
        if case .failed(_, let error)? = outcomes[bad.id] {
            #expect(error == .http(status: 400, code: "invalid_request_error", message: "nope"))
        } else {
            Issue.record("the bad job must fail")
        }
        for id in [slow.id, good.id] {
            if case .finished? = outcomes[id] {} else { Issue.record("a healthy job must finish") }
        }
        #expect(events.cancelled == false)
    }

    @Test func missingKeyFailsTheCardWithoutARequest() async {
        let transport = FakeTransport([.sse(Make.sse(["x"]))])
        let engine = Make.engine(transport, clock: clock, secrets: FakeSecrets(key: nil))
        let events = await drive(await engine.run(Make.plan()), clock: clock)
        #expect(events.failures == [.missingAPIKey])
        #expect(transport.requests.isEmpty)
    }

    @Test func keylessProviderRunsWithoutAKey() async throws {
        let account = try #require(Make.catalog.makeAccount(kind: .ollama, model: "llama9"))
        let chat = "data: {\"choices\":[{\"delta\":{\"content\":\"local\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        let transport = FakeTransport([.sse(chat)])
        let engine = Make.engine(transport, clock: clock, secrets: FakeSecrets(key: nil))
        let events = await drive(await engine.run(Make.plan(jobs: [RunJob(preset: Make.preset(), account: account)])), clock: clock)
        #expect(events.finished.first?.text == "local")
    }

    // MARK: Retries

    @Test func retriesTransientErrorsWithRetryAfter() async {
        let transport = FakeTransport([
            .status(429, headers: ["Retry-After": "3"], body: #"{"error":{"type":"rate_limit_error","message":"slow"}}"#),
            .sse(Make.sse(["ok"])),
        ])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.delays == [.seconds(3)])
        #expect(events.attempts == [1, 2])
        #expect(events.finished.first?.text == "ok")
        #expect(events.finished.first?.attempts == 2)
    }

    @Test func backsOffExponentiallyAndGivesUpAfterTwoRetries() async {
        let transport = FakeTransport([.status(500)])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.delays == [.milliseconds(500), .seconds(1)])
        #expect(events.attempts == [1, 2, 3])
        #expect(events.failures == [.http(status: 500, code: nil, message: nil)])
        #expect(transport.requests.count == 3)
    }

    @Test(arguments: [
        (429, #"{"error":{"type":"rate_limit_error","message":"cap","details":{"error_code":"enforced_spend_limit_reached"}}}"#),
        (401, #"{"error":{"type":"authentication_error","message":"bad key"}}"#),
        (404, #"{"error":{"type":"not_found_error","message":"model: x"}}"#),
        (400, #"{"error":{"type":"invalid_request_error","message":"bad"}}"#),
    ])
    func neverRetries(status: Int, body: String) async {
        let clock = TestClock()
        let transport = FakeTransport([.status(status, body: body)])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.retryReasons.isEmpty)
        #expect(events.failures.count == 1)
        #expect(transport.requests.count == 1)
    }

    @Test func midStreamErrorDiscardsPartialTextAndRestarts() async throws {
        let failing = Make.partial(["Partial"]) + """
            event: error
            data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}


            """
        let transport = FakeTransport([.sse(failing), .sse(Make.sse(["Fresh"]))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)

        #expect(events.snapshots == ["Partial", "", "Fresh"])
        #expect(events.retryReasons == [.overloaded(retryAfter: nil)])
        #expect(events.finished.first?.text == "Fresh")
    }

    @Test func droppedConnectionRestarts() async {
        let transport = FakeTransport([
            .drop(partial: Make.partial(["Partial"]), .networkConnectionLost),
            .sse(Make.sse(["Fresh"])),
        ])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.retryReasons == [.network(.networkConnectionLost)])
        #expect(events.finished.first?.text == "Fresh")
    }

    @Test func streamEndingWithoutATerminalEventCountsAsADrop() async {
        let transport = FakeTransport([.sse(Make.partial(["Partial"])), .sse(Make.sse(["Fresh"]))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.retryReasons == [.network(.networkConnectionLost)])
        #expect(events.finished.first?.text == "Fresh")
    }

    @Test func malformedStreamFailsWithoutRetry() async {
        let transport = FakeTransport([.sse("data: {not json\n\n")])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.failures == [.malformedStream("invalid JSON in event")])
        #expect(transport.requests.count == 1)
    }

    // MARK: Refusal, truncation, empty output

    @Test func refusalDiscardsPartialOutputAndDoesNotRetry() async throws {
        let refusal = Make.partial(["Partial"]) + """
            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber","explanation":"Declined."}},"usage":{"output_tokens":3}}

            event: message_stop
            data: {"type":"message_stop"}


            """
        let transport = FakeTransport([.sse(refusal)])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)

        let result = try #require(events.finished.first)
        #expect(result.text.isEmpty)
        #expect(result.finish == .refused("Declined."))
        #expect(transport.requests.count == 1)
    }

    @Test func httpRefusalBecomesARefusedCard() async throws {
        let account = try #require(Make.catalog.makeAccount(kind: .gemini))
        let transport = FakeTransport([.status(400, body: #"{"error":{"code":"prompt_blocked_safety","message":"Blocked."}}"#)])
        let plan = Make.plan(jobs: [RunJob(preset: Make.preset(), account: account)])
        let events = await drive(await Make.engine(transport, clock: clock).run(plan), clock: clock)
        #expect(events.finished.first?.finish == .refused("Blocked."))
        #expect(events.failures.isEmpty)
    }

    @Test func truncatedWithTextSurfacesWithoutRetry() async {
        let transport = FakeTransport([.sse(Make.sse(["Cut off"], stop: "max_tokens"))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.finished.first?.finish == .truncated)
        #expect(events.finished.first?.text == "Cut off")
        #expect(transport.requests.count == 1)
    }

    @Test func emptyWithLengthStopRetriesOnceWithDoubledCap() async throws {
        let transport = FakeTransport([.sse(Make.sse([], stop: "max_tokens")), .sse(Make.sse(["Done"]))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)

        let caps = try transport.bodies().map { $0["max_tokens"]?.intValue }
        #expect(caps == [1024, 2048])
        #expect(events.finished.first?.text == "Done")
        #expect(events.finished.first?.notes == [.outputCapRaised(to: 2048)])
    }

    @Test func emptyWithLengthStopRetriesOnlyOnce() async throws {
        let transport = FakeTransport([.sse(Make.sse([], stop: "max_tokens"))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.failures == [.emptyOutput])
        #expect(transport.requests.count == 2)
    }

    @Test func onlyReasoningBeforeTheCapCountsAsEmpty() async throws {
        let transport = FakeTransport([.sse(Make.sse(["<think>still going"], stop: "max_tokens")), .sse(Make.sse(["Done"]))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(transport.requests.count == 2)
        #expect(events.finished.first?.text == "Done")
    }

    @Test func emptyWithNormalStopFails() async {
        let transport = FakeTransport([.sse(Make.sse([]))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.failures == [.emptyOutput])
        #expect(transport.requests.count == 1)
    }

    // MARK: Caps

    @Test func defaultOutputCapFormula() {
        #expect(RetryPolicy.defaultOutputCap(characters: 0) == 1024)
        #expect(RetryPolicy.defaultOutputCap(characters: 1000) == 1024)
        #expect(RetryPolicy.defaultOutputCap(characters: 3000) == 2256)
        #expect(RetryPolicy.defaultOutputCap(characters: 10) == 1024)
    }

    @Test func longerOutputCapAlwaysBeatsTheCapThatWasCutOff() {
        // Short inputs keep the old first step of 4096.
        #expect(RetryPolicy.longerOutputCap(jobCap: nil, characters: 1000) == 4096)
        // 6000 characters ran on 4256, so 4096 would have been shorter.
        #expect(RetryPolicy.longerOutputCap(jobCap: nil, characters: 6000) == 8512)
        #expect(RetryPolicy.longerOutputCap(jobCap: 8512, characters: 6000) == 17024)
        #expect(RetryPolicy.longerOutputCap(jobCap: 512, characters: 6000) == 2048)
        // The engine had already doubled the cap inside the run.
        #expect(RetryPolicy.longerOutputCap(jobCap: nil, characters: 6000, notes: [.outputCapRaised(to: 8512)]) == 17024)
        #expect(RetryPolicy.longerOutputCap(jobCap: 4096, characters: 100, notes: [.servedByFallback(model: "m")]) == 8192)

        for characters in stride(from: 0, through: 60_000, by: 500) {
            #expect(RetryPolicy.longerOutputCap(jobCap: nil, characters: characters) > RetryPolicy.defaultOutputCap(characters: characters))
        }
    }

    @Test func outputCapComesFromTheInputAndIsClampedToThePolicy() async throws {
        let long = String(repeating: "x", count: 3000)
        let huge = String(repeating: "x", count: 900_000)
        let account = Make.account(model: "claude-haiku-4-5")

        for (text, expected) in [(long, 2256), (huge, 64000)] {
            let transport = FakeTransport([.sse(Make.sse(["ok"]))])
            let plan = Make.plan(text: text, jobs: [RunJob(preset: Make.preset(), account: account)])
            _ = await drive(await Make.engine(transport, clock: clock).run(plan), clock: clock)
            #expect(try transport.bodies().first?["max_tokens"]?.intValue == expected)
        }
    }

    @Test func jobOverrideSetsTheCap() async throws {
        let transport = FakeTransport([.sse(Make.sse(["ok"]))])
        let job = RunJob(preset: Make.preset(), account: Make.account(), maxOutputTokens: 77)
        _ = await drive(await Make.engine(transport, clock: clock).run(Make.plan(jobs: [job])), clock: clock)
        #expect(try transport.bodies().first?["max_tokens"]?.intValue == 77)
    }

    @Test func gateCapsConcurrencyPerAccount() async throws {
        let account = Make.account(maxConcurrent: 2)
        let jobs = (0..<6).map { _ in RunJob(preset: Make.preset(), account: account) }
        let latch = Latch()
        let flight = Mutex((now: 0, peak: 0))
        let transport = FakeTransport { _, _ in
            flight.withLock { $0.now += 1; $0.peak = max($0.peak, $0.now) }
            await latch.wait()
            flight.withLock { $0.now -= 1 }
            return .sse(Make.sse(["ok"]))
        }
        let handle = await Make.engine(transport, clock: clock).run(Make.plan(jobs: jobs))

        for _ in 0..<5000 where transport.requests.count < 2 { try await Task.sleep(for: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.requests.count == 2)   // the third job is still at the gate

        await latch.open()
        let events = await drive(handle, clock: clock)
        #expect(events.finished.count == 6)
        #expect(flight.withLock { $0.peak } == 2)
    }

    /// A leaked slot would hang the retry and every later card on the account.
    @Test func failedAttemptsGiveTheirSlotBack() async {
        let clock = TestClock(skipsBackoff: true)
        let account = Make.account(maxConcurrent: 1)
        let jobs = (0..<3).map { _ in RunJob(preset: Make.preset(), account: account) }
        let transport = FakeTransport { _, index in
            switch index {
            case 0: .status(500)
            case 1: .status(400, body: #"{"error":{"type":"invalid_request_error","message":"bad"}}"#)
            default: .sse(Make.sse(["ok"]))
            }
        }
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan(jobs: jobs)), clock: clock)
        #expect(events.finished.count == 2)
        #expect(events.failures.count == 1)
    }

    @Test func differentAccountsDoNotShareAGate() async throws {
        let jobs = (0..<3).map { RunJob(preset: Make.preset(), account: Make.account(host: "h\($0).test", maxConcurrent: 1)) }
        let latch = Latch()
        let transport = FakeTransport { _, _ in
            await latch.wait()
            return .sse(Make.sse(["ok"]))
        }
        let handle = await Make.engine(transport, clock: clock).run(Make.plan(jobs: jobs))
        for _ in 0..<5000 where transport.requests.count < 3 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(transport.requests.count == 3)
        await latch.open()
        #expect(await drive(handle, clock: clock).finished.count == 3)
    }

    @Test func bundledDefaultsGiveOllamaOneSlot() throws {
        #expect(try #require(Make.catalog.makeAccount(kind: .ollama, model: "x")).maxConcurrent == 1)
        #expect(try #require(Make.catalog.makeAccount(kind: .anthropic)).maxConcurrent == 4)
    }

    // MARK: Timeouts

    @Test func firstByteTimeout() async throws {
        let transport = FakeTransport([.hang(), .sse(Make.sse(["ok"]))])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan())
        var iterator = handle.events.makeAsyncIterator()
        #expect(await iterator.next()?.jobID != nil)   // started

        await clock.waitForSleeper(lasting: .seconds(20))
        clock.advance(by: .seconds(20))

        var events: [RunEvent] = []
        while let event = await iterator.next() {
            events.append(event)
            if case .retrying(_, let after, _) = event {
                await clock.waitForSleeper(lasting: after)
                clock.advance(by: after)
            }
        }
        #expect(events.retryReasons == [.timeout])
        #expect(events.finished.first?.text == "ok")
        #expect(transport.terminated == 1)   // the hung stream was cancelled
    }

    @Test func idleTimeoutRunsFromTheLastByte() async throws {
        let transport = FakeTransport([.hang(partial: Make.partial(["Partial"])), .sse(Make.sse(["ok"]))])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan())
        var iterator = handle.events.makeAsyncIterator()

        var seen: [RunEvent] = []
        while seen.snapshots.isEmpty, let event = await iterator.next() { seen.append(event) }

        // The first-byte deadline passes without firing, because a byte came.
        await clock.waitForAnySleeper()
        clock.advance(by: .seconds(20))
        await clock.waitForSleeper(lasting: .seconds(10))
        #expect(seen.retryReasons.isEmpty)
        clock.advance(by: .seconds(10))

        while let event = await iterator.next() {
            seen.append(event)
            if case .retrying(_, let after, _) = event {
                await clock.waitForSleeper(lasting: after)
                clock.advance(by: after)
            }
        }
        #expect(seen.retryReasons == [.timeout])
        #expect(seen.snapshots == ["Partial", "", "ok"])
    }

    @Test func totalTimeoutFiresEvenWhileBytesKeepArriving() async throws {
        let stream = ManualStream()
        let transport = FakeTransport([.manual(stream), .sse(Make.sse(["ok"]))])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan())
        var iterator = handle.events.makeAsyncIterator()
        var seen: [RunEvent] = []

        // Every 25s a chunk arrives, so the 30s idle timeout never fires. Each sleeper it waits
        // for is the idle deadline of the chunk before last: 30s, 55s, then 80s.
        stream.push(Make.partial(["0 "]))
        while seen.snapshots.count < 1, let event = await iterator.next() { seen.append(event) }
        await clock.waitForAnySleeper()
        clock.advance(by: .seconds(25))
        for index in 1...3 {
            await clock.waitForSleeper(lasting: .seconds(5))
            stream.push(Make.partial(["\(index) "]))
            while seen.snapshots.count < index + 1, let event = await iterator.next() { seen.append(event) }
            if index < 3 { clock.advance(by: .seconds(25)) }
        }
        #expect(seen.retryReasons.isEmpty)

        clock.advance(by: .seconds(5))                      // t=80s, idle now points at 105s
        await clock.waitForSleeper(lasting: .seconds(10))   // the 90s total is what is left
        clock.advance(by: .seconds(10))

        while let event = await iterator.next() {
            seen.append(event)
            if case .retrying(_, let after, _) = event {
                await clock.waitForSleeper(lasting: after)
                clock.advance(by: after)
            }
        }
        #expect(seen.retryReasons == [.timeout])
        #expect(seen.finished.first?.text == "ok")
    }

    @Test func gateWaitDoesNotCountTowardTheDeadlines() async throws {
        let account = Make.account(maxConcurrent: 1)
        let jobs = (0..<2).map { _ in RunJob(preset: Make.preset(), account: account) }
        let latch = Latch()
        let transport = FakeTransport { _, index in
            if index == 0 { await latch.wait() }
            return .sse(Make.sse(["ok"]))
        }
        let handle = await Make.engine(transport, clock: clock).run(Make.plan(jobs: jobs))

        await clock.waitForSleeper(lasting: .seconds(20))
        clock.advance(by: .seconds(19))     // the first job is nearly out of time
        await latch.open()

        let events = await drive(handle, clock: clock)
        #expect(events.finished.count == 2)
        #expect(events.retryReasons.isEmpty)
    }

    @Test func durationComesFromTheInjectedClock() async throws {
        let transport = FakeTransport([.status(500), .sse(Make.sse(["ok"]))])
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.finished.first?.duration == .milliseconds(500))
    }

    // MARK: Cancellation

    @Test func cancelStopsAHungStreamWithoutPerJobEvents() async throws {
        let transport = FakeTransport([.hang(partial: Make.partial(["Partial"]))])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan())

        var events: [RunEvent] = []
        for await event in handle.events {
            events.append(event)
            if !events.snapshots.isEmpty, events.snapshots.count == 1, !event.isCompletion { handle.cancel() }
        }

        #expect(events.cancelled == true)
        #expect(events.filter(\.isTerminal).isEmpty)
        #expect(events.retryReasons.isEmpty)
        #expect(transport.requests.count == 1)
        #expect(transport.terminated == 1)
    }

    @Test func cancelWhileWaitingAtTheGate() async throws {
        let account = Make.account(maxConcurrent: 1)
        let jobs = (0..<3).map { _ in RunJob(preset: Make.preset(), account: account) }
        let transport = FakeTransport([.hang()])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan(jobs: jobs))

        for _ in 0..<5000 where transport.requests.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(10))
        handle.cancel()

        var events: [RunEvent] = []
        for await event in handle.events { events.append(event) }
        #expect(events.cancelled == true)
        #expect(events.filter(\.isTerminal).isEmpty)
        #expect(transport.requests.count == 1)
    }

    /// The panel gives each card its own run, so turning one preset off cancels only that card.
    @Test func cancellingOneRunLeavesAnotherOnTheSameAccountRunning() async throws {
        let account = Make.account(maxConcurrent: 1)
        let transport = FakeTransport([.hang(), .sse(Make.sse(["ok"]))])
        let engine = Make.engine(transport, clock: clock)

        let first = await engine.run(Make.plan(jobs: [RunJob(preset: Make.preset("First"), account: account)]))
        for _ in 0..<5000 where transport.requests.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        let second = await engine.run(Make.plan(jobs: [RunJob(preset: Make.preset("Second"), account: account)]))
        try await Task.sleep(for: .milliseconds(20))
        #expect(transport.requests.count == 1)   // the second run waits for the account's only slot

        first.cancel()
        let events = await drive(second, clock: clock)
        #expect(events.finished.first?.text == "ok")
        #expect(events.cancelled == false)

        var firstEvents: [RunEvent] = []
        for await event in first.events { firstEvents.append(event) }
        #expect(firstEvents.cancelled == true)
        #expect(firstEvents.filter(\.isTerminal).isEmpty)
        #expect(transport.requests.count == 2)
        #expect(transport.terminated == 1)   // the first card's request was really dropped
    }

    @Test func cancelDuringBackoff() async throws {
        let transport = FakeTransport([.status(500)])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan())

        var events: [RunEvent] = []
        for await event in handle.events {
            events.append(event)
            if case .retrying = event { handle.cancel() }
        }
        #expect(events.cancelled == true)
        #expect(events.filter(\.isTerminal).isEmpty)
        #expect(transport.requests.count == 1)
    }

    @Test func cancelBeforeAnythingRunsStillCompletes() async {
        let transport = FakeTransport([.hang()])
        let handle = await Make.engine(transport, clock: clock).run(Make.plan())
        handle.cancel()
        var events: [RunEvent] = []
        for await event in handle.events { events.append(event) }
        #expect(events.cancelled == true)
    }

    @Test func finishedCardsSurviveALaterCancel() async throws {
        let fast = RunJob(preset: Make.preset("Fast"), account: Make.account(host: "fast.test"))
        let hung = RunJob(preset: Make.preset("Hung"), account: Make.account(host: "hung.test"))
        let transport = FakeTransport { request, _ in
            request.url?.host == "fast.test" ? .sse(Make.sse(["done"])) : .hang()
        }
        let handle = await Make.engine(transport, clock: clock).run(Make.plan(jobs: [fast, hung]))

        var events: [RunEvent] = []
        for await event in handle.events {
            events.append(event)
            if event.isTerminal { handle.cancel() }
        }
        #expect(events.finished.count == 1)
        #expect(events.failures.isEmpty)
        #expect(events.cancelled == true)
    }

    /// Only a cancelled run may go quiet: otherwise a card would never reach a terminal event.
    @Test func cancellationErrorInAnUncancelledRunStillEndsTheCard() async {
        let transport = FakeTransport { _, _ in throw CancellationError() }
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.failures == [.cancelled])
        #expect(events.cancelled == false)
    }

    @Test func droppingTheEventStreamCancelsTheRun() async throws {
        let transport = FakeTransport([.hang(partial: Make.partial(["x"]))])
        do {
            let handle = await Make.engine(transport, clock: clock).run(Make.plan())
            var iterator = handle.events.makeAsyncIterator()
            _ = await iterator.next()   // started
            _ = await iterator.next()   // text: the stream exists now
        }
        for _ in 0..<5000 where transport.terminated == 0 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(transport.terminated == 1)
    }

    // MARK: Output

    @Test func cleansEchoedTagsAndThinkingFromSnapshotsAndResult() async throws {
        let transport = FakeTransport { request, _ in
            let body = try JSONValue.parse(try #require(request.httpBody))
            let user = body["messages"]?[0]?["content"]?.stringValue ?? ""
            let tag = String(user.dropFirst().prefix { $0 != ">" })
            return .sse(Make.sse(["<think>plan</think>", "<\(tag)>", "Clean", " text", "</\(tag)>"]))
        }
        let events = await drive(await Make.engine(transport, clock: clock).run(Make.plan()), clock: clock)
        #expect(events.finished.first?.text == "Clean text")
        #expect(!events.snapshots.contains { $0.contains("<") })
    }

    @Test func diffOnlyWhenThePresetAsksForIt() async throws {
        let shows = RunJob(preset: Make.preset("A", showsDiff: true), account: Make.account(host: "a.test"))
        let hides = RunJob(preset: Make.preset("B", showsDiff: false), account: Make.account(host: "b.test"))
        let transport = FakeTransport([.sse(Make.sse(["Some input txt."]))])
        let plan = Make.plan(jobs: [shows, hides])
        let events = await drive(await Make.engine(transport, clock: clock).run(plan), clock: clock)

        var results: [UUID: CardResult] = [:]
        for case .finished(let id, let result) in events { results[id] = result }
        #expect(results[shows.id]?.diff != nil)
        #expect(try #require(results[shows.id]?.diff).changeRatio > 0)
        #expect(results[hides.id]?.diff == nil)
    }
}

extension RunEvent {
    var jobID: UUID? {
        switch self {
        case .started(let id, _), .text(let id, _), .retrying(let id, _, _), .finished(let id, _), .failed(let id, _): id
        case .runCompleted: nil
        }
    }

    var isTerminal: Bool {
        switch self {
        case .finished, .failed: true
        default: false
        }
    }

    var isCompletion: Bool {
        if case .runCompleted = self { true } else { false }
    }
}

@Suite(.timeLimit(.minutes(1))) struct RetryPolicyTests {
    private let policy = RetryPolicy(jitter: { .milliseconds(100) })

    @Test func exponentialWithJitter() {
        #expect(policy.delay(retry: 1, after: .timeout) == .milliseconds(600))
        #expect(policy.delay(retry: 2, after: .timeout) == .milliseconds(1100))
        #expect(policy.delay(retry: 3, after: .timeout) == .milliseconds(2100))
    }

    @Test func cappedAtEightSeconds() {
        #expect(policy.delay(retry: 12, after: .timeout) == .seconds(8))
    }

    @Test func retryAfterWinsAndIsCapped() {
        #expect(policy.delay(retry: 1, after: .rateLimited(retryAfter: .seconds(3), quotaExhausted: false)) == .seconds(3))
        #expect(policy.delay(retry: 1, after: .overloaded(retryAfter: .seconds(60))) == .seconds(8))
    }

    @Test func defaultJitterStaysSmall() {
        let delay = RetryPolicy().delay(retry: 1, after: .timeout)
        #expect(delay >= .milliseconds(500))
        #expect(delay < .milliseconds(750))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ProviderGateTests {
    @Test func grantsUpToTheLimitThenWakesInOrder() async throws {
        let gate = ProviderGate(limit: 1)
        try await gate.acquire()

        let order = Mutex<[Int]>([])
        let first = Task {
            try await gate.acquire()
            order.withLock { $0.append(1) }
            await gate.release()
        }
        try await Task.sleep(for: .milliseconds(20))
        let second = Task {
            try await gate.acquire()
            order.withLock { $0.append(2) }
            await gate.release()
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(order.withLock { $0 }.isEmpty)

        await gate.release()
        try await first.value
        try await second.value
        #expect(order.withLock { $0 } == [1, 2])
    }

    @Test func cancelledWaiterLeavesWithoutASlot() async throws {
        let gate = ProviderGate(limit: 1)
        try await gate.acquire()

        let waiter = Task { try await gate.acquire() }
        try await Task.sleep(for: .milliseconds(20))
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }

        await gate.release()
        try await gate.acquire()   // the slot is free again, not leaked to the dead waiter
        await gate.release()
    }

    @Test func alreadyCancelledTaskIsTurnedAway() async {
        let gate = ProviderGate(limit: 4)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await gate.acquire()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func limitIsAtLeastOne() {
        #expect(ProviderGate(limit: 0).limit == 1)
    }
}
