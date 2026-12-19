import Foundation
import Synchronization
import Testing
@testable import LapidaryCore

enum Fixture {
    static func data(_ path: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(path)", withExtension: nil))
        return try Data(contentsOf: url)
    }

    static func text(_ path: String) throws -> String {
        String(decoding: try data(path), as: UTF8.self)
    }

    static func allStreams() throws -> [String] {
        let root = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        return files.compactMap { $0 as? URL }
            .filter { $0.lastPathComponent.hasSuffix(".synthetic.sse") }
            .map { "\($0.deletingLastPathComponent().lastPathComponent)/\($0.lastPathComponent)" }
            .sorted()
    }
}

/// Runs a whole fixture through a real parser and decoder.
struct Decoded {
    var text = ""
    var finish: Finish?
    var usage: TokenUsage?
    var notes: [CardNote] = []
    var done = false

    init(_ path: String, _ adapter: any WireAdapter) throws {
        var parser = SSEParser()
        var decoder = adapter.makeDecoder()
        let events = parser.feed(try Fixture.data(path)) + parser.finish()
        for event in events {
            for delta in try decoder.consume(event) {
                switch delta {
                case .text(let chunk): text += chunk
                case .finish(let finish): self.finish = finish
                case .usage(let usage): self.usage = usage
                case .note(let note): notes.append(note)
                case .done: done = true
                }
            }
        }
    }

    /// The error a fixture ends in, or nil.
    static func error(_ path: String, _ adapter: any WireAdapter) throws -> LapidaryError? {
        do {
            _ = try Decoded(path, adapter)
            return nil
        } catch let error as LapidaryError {
            return error
        }
    }
}

// MARK: - Test clock

/// A clock that only moves when told to, so timeouts and backoff need no real waiting.
final class TestClock: Clock, Sendable {
    typealias Duration = Swift.Duration

    struct Instant: InstantProtocol {
        var offset: Swift.Duration = .zero
        func advanced(by duration: Swift.Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Swift.Duration { other.offset - offset }
        static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
    }

    private struct Sleeper {
        let id: UUID, deadline: Instant, continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Instant()
        var sleepers: [Sleeper] = []
    }

    private let state = Mutex(State())

    /// For runs with several jobs in backoff at once, where advancing for one would wake another.
    /// Sleeps of 8s or less return at once. The timeouts are longer, so they still wait.
    let skipsBackoff: Bool

    init(skipsBackoff: Bool = false) {
        self.skipsBackoff = skipsBackoff
    }

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Swift.Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Swift.Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.withLock { state in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if deadline <= state.now || (skipsBackoff && state.now.duration(to: deadline) <= .seconds(8)) {
                        continuation.resume()
                    } else {
                        state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    }
                }
            }
        } onCancel: {
            state.withLock { state in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return }
                state.sleepers.remove(at: index).continuation.resume(throwing: CancellationError())
            }
        }
    }

    func advance(by duration: Swift.Duration) {
        state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            for sleeper in state.sleepers where sleeper.deadline <= now { sleeper.continuation.resume() }
            state.sleepers.removeAll { $0.deadline <= now }
        }
    }

    /// Waits until something sleeps until exactly `duration` from now.
    func waitForSleeper(lasting duration: Swift.Duration) async {
        for _ in 0..<10_000 {
            let found = state.withLock { state in
                let deadline = state.now.advanced(by: duration)
                return state.sleepers.contains { $0.deadline == deadline }
            }
            if found { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("nothing went to sleep for \(duration)")
    }

    /// Waits until the watchdog is asleep, whichever deadline it picked.
    func waitForAnySleeper() async {
        for _ in 0..<10_000 {
            if state.withLock({ !$0.sleepers.isEmpty }) { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("nothing went to sleep")
    }
}

// MARK: - Fake transport

enum FakeReply: Sendable {
    case sse(String)
    case status(Int, headers: [String: String] = [:], body: String = "")
    case hang(partial: String = "")                     // never ends until cancelled
    case drop(partial: String, URLError.Code)           // connection lost mid-stream
    case manual(ManualStream)                           // the test pushes bytes itself
}

/// Lets a test feed a response one piece at a time.
final class ManualStream: Sendable {
    let stream: AsyncThrowingStream<UInt8, any Error>
    private let continuation: AsyncThrowingStream<UInt8, any Error>.Continuation

    init() {
        (stream, continuation) = AsyncThrowingStream.makeStream(of: UInt8.self)
    }

    func push(_ text: String) {
        for byte in text.utf8 { continuation.yield(byte) }
    }
}

final class FakeTransport: HTTPTransport {
    private struct State {
        var requests: [URLRequest] = []
        var open: [AsyncThrowingStream<UInt8, any Error>.Continuation] = []
    }

    private let handler: @Sendable (URLRequest, Int) async throws -> FakeReply
    private let state = Mutex(State())
    private let terminatedCount = Mutex(0)

    /// `handler` gets the request and how many requests went to that host before it.
    init(_ handler: @escaping @Sendable (URLRequest, Int) async throws -> FakeReply) {
        self.handler = handler
    }

    convenience init(_ replies: [FakeReply]) {
        self.init { _, index in replies[min(index, replies.count - 1)] }
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }
    var terminated: Int { terminatedCount.withLock { $0 } }

    func bodies() throws -> [JSONValue] {
        try requests.map { try JSONValue.parse(#require($0.httpBody)) }
    }

    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<UInt8, any Error>) {
        let index = state.withLock { state in
            defer { state.requests.append(request) }
            return state.requests.count(where: { $0.url?.host == request.url?.host })
        }
        let reply = try await handler(request, index)
        try Task.checkCancellation()

        let url = try #require(request.url)
        func response(_ status: Int, _ headers: [String: String] = [:]) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        }

        let (stream, continuation) = AsyncThrowingStream.makeStream(of: UInt8.self)
        continuation.onTermination = { reason in
            if case .cancelled = reason { self.terminatedCount.withLock { $0 += 1 } }
        }
        switch reply {
        case .sse(let text):
            for byte in text.utf8 { continuation.yield(byte) }
            continuation.finish()
            return (try response(200), stream)
        case .status(let status, let headers, let body):
            for byte in body.utf8 { continuation.yield(byte) }
            continuation.finish()
            return (try response(status, headers), stream)
        case .hang(let partial):
            for byte in partial.utf8 { continuation.yield(byte) }
            state.withLock { $0.open.append(continuation) }
            return (try response(200), stream)
        case .drop(let partial, let code):
            for byte in partial.utf8 { continuation.yield(byte) }
            continuation.finish(throwing: URLError(code))
            return (try response(200), stream)
        case .manual(let manual):
            return (try response(200), manual.stream)
        }
    }
}

struct FakeSecrets: SecretStore {
    var key: Secret? = Secret("sk-test-KEY-never-log-me")
    var isPersistent: Bool { false }
    func secret(_ ref: SecretRef) async throws -> Secret? { key }
    func set(_ secret: Secret?, for ref: SecretRef) async throws {}
}

/// A gate a fake reply can wait behind.
actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

// MARK: - Building runs

enum Make {
    static let catalog: ModelCatalog = {
        do { return try ModelCatalog.bundled() } catch { fatalError("bundled catalog: \(error)") }
    }()

    static func preset(_ name: String = "Fix", showsDiff: Bool = false) -> Preset {
        Preset(name: name, instruction: "Fix it.", showsDiff: showsDiff)
    }

    static func account(host: String = "a.test", model: String = "claude-haiku-5-5", maxConcurrent: Int = 4) -> ProviderAccount {
        ProviderAccount(
            kind: .anthropic, wire: .anthropicMessages, baseURL: URL(string: "https://\(host)")!,
            model: model, keyRef: SecretRef(id: "anthropic"), maxConcurrent: maxConcurrent
        )
    }

    static func plan(text: String = "Some input text.", jobs: [RunJob]? = nil) -> RunPlan {
        RunPlan(text: text, jobs: jobs ?? [RunJob(preset: preset(), account: account())])
    }

    /// Fixed jitter, so delays can be asserted.
    static func engine(_ transport: FakeTransport, clock: TestClock, secrets: FakeSecrets = FakeSecrets(), log: Log = .off) -> RunEngine {
        RunEngine(
            transport: transport, secrets: secrets, catalog: catalog, clock: clock,
            retry: RetryPolicy(jitter: { .zero }), log: log
        )
    }

    /// The Anthropic wire format, since the engine is wire-agnostic.
    static func sse(_ chunks: [String], stop: String = "end_turn") -> String {
        partial(chunks) + """
            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"\(stop)"},"usage":{"output_tokens":5}}

            event: message_stop
            data: {"type":"message_stop"}


            """
    }

    static func partial(_ chunks: [String]) -> String {
        chunks.map { chunk in
            let encoded = String(decoding: try! JSONEncoder().encode(chunk), as: UTF8.self)
            return """
                event: content_block_delta
                data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\(encoded)}}


                """
        }.joined()
    }
}

/// Collects a run, advancing the clock past each backoff.
func drive(_ handle: RunHandle, clock: TestClock) async -> [RunEvent] {
    var events: [RunEvent] = []
    for await event in handle.events {
        events.append(event)
        if case .retrying(_, let after, _) = event, after > .zero, !clock.skipsBackoff {
            await clock.waitForSleeper(lasting: after)
            clock.advance(by: after)
        }
    }
    return events
}

extension Array where Element == RunEvent {
    var finished: [CardResult] {
        compactMap { if case .finished(_, let result) = $0 { result } else { nil } }
    }

    var failures: [LapidaryError] {
        compactMap { if case .failed(_, let error) = $0 { error } else { nil } }
    }

    var retryReasons: [LapidaryError] {
        compactMap { if case .retrying(_, _, let reason) = $0 { reason } else { nil } }
    }

    var delays: [Duration] {
        compactMap { if case .retrying(_, let after, _) = $0 { after } else { nil } }
    }

    var snapshots: [String] {
        compactMap { if case .text(_, let snapshot) = $0 { snapshot } else { nil } }
    }

    var attempts: [Int] {
        compactMap { if case .started(_, let attempt) = $0 { attempt } else { nil } }
    }

    var cancelled: Bool? {
        if case .runCompleted(let cancelled)? = last { cancelled } else { nil }
    }
}
