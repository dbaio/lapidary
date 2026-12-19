import Foundation
import Synchronization
import Testing
@testable import LapidaryCore

private let stoppedPaths = Mutex<[String: Int]>([:])

/// Answers inside the process, so the real URLSession path runs with no network.
private final class StubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        func respond(_ status: Int, _ headers: [String: String] = [:], body: String, finish: Bool = true) {
            if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            if finish { client?.urlProtocolDidFinishLoading(self) }
        }

        if url.path.hasPrefix("/ok") {
            respond(200, body: Make.sse(["Over", " URLSession ☕"]))
        } else if url.path.hasPrefix("/hang") {
            // Real SSE responses declare their type. Without it URLSession holds back the first
            // 512 bytes to sniff the content, and a short partial reply never arrives.
            respond(200, ["Content-Type": "text/event-stream"], body: Make.partial(["Partial"]), finish: false)
        } else if url.path.hasPrefix("/limited") {
            respond(429, ["Retry-After": "0"], body: #"{"error":{"type":"rate_limit_error","message":"slow"}}"#)
        } else {
            respond(401, body: #"{"error":{"type":"authentication_error","message":"bad key"}}"#)
        }
    }

    override func stopLoading() {
        guard let path = request.url?.path else { return }
        stoppedPaths.withLock { $0[path, default: 0] += 1 }
    }
}

@Suite(.timeLimit(.minutes(1))) struct URLSessionTransportTests {
    private let transport: URLSessionTransport = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSessionTransport(session: URLSession(configuration: configuration))
    }()

    private func engine() -> RunEngine {
        RunEngine(transport: transport, secrets: FakeSecrets(), catalog: Make.catalog,
                  retry: RetryPolicy(jitter: { .zero }))
    }

    private func plan(path: String) -> RunPlan {
        var account = Make.account()
        account.baseURL = URL(string: "https://stub.test/\(path)")!
        return Make.plan(jobs: [RunJob(preset: Make.preset(), account: account)])
    }

    private func collect(_ handle: RunHandle) async -> [RunEvent] {
        var events: [RunEvent] = []
        for await event in handle.events { events.append(event) }
        return events
    }

    @Test func deliversStatusAndBytes() async throws {
        let request = URLRequest(url: URL(string: "https://stub.test/ok/bytes")!)
        let (response, stream) = try await transport.send(request)
        var bytes: [UInt8] = []
        for try await byte in stream { bytes.append(byte) }
        #expect(response.statusCode == 200)
        #expect(String(decoding: bytes, as: UTF8.self) == Make.sse(["Over", " URLSession ☕"]))
    }

    @Test func cancellingTheConsumerCancelsTheURLSessionTask() async throws {
        let path = "/hang/direct"
        let consumer = Task {
            let (_, stream) = try await transport.send(URLRequest(url: URL(string: "https://stub.test\(path)")!))
            for try await _ in stream {}
        }
        try await Task.sleep(for: .milliseconds(50))
        consumer.cancel()

        for _ in 0..<5000 where stoppedPaths.withLock({ $0[path] == nil }) { try await Task.sleep(for: .milliseconds(1)) }
        #expect(stoppedPaths.withLock { $0[path] } == 1)
    }

    @Test func runThroughTheEngineOnARealClock() async {
        let events = await collect(await engine().run(plan(path: "ok")))
        #expect(events.finished.first?.text == "Over URLSession ☕")
        #expect(events.cancelled == false)
    }

    @Test func httpErrorBodyAndStatusReachTheAdapter() async {
        let events = await collect(await engine().run(plan(path: "denied")))
        #expect(events.failures == [.http(status: 401, code: "authentication_error", message: "bad key")])
    }

    @Test func realHeadersReachRetryAfter() async {
        let events = await collect(await engine().run(plan(path: "limited")))
        #expect(events.delays == [.zero, .zero])
        #expect(events.failures == [.rateLimited(retryAfter: .zero, quotaExhausted: false)])
    }

    @Test func cancellingARunCancelsTheURLSessionTask() async throws {
        let handle = await engine().run(plan(path: "hang/run"))
        var events: [RunEvent] = []
        for await event in handle.events {
            events.append(event)
            if case .text(_, let snapshot) = event, !snapshot.isEmpty { handle.cancel() }
        }
        #expect(events.snapshots == ["Partial"])
        #expect(events.retryReasons.isEmpty)
        #expect(events.cancelled == true)
        #expect(events.filter(\.isTerminal).isEmpty)

        let path = "/hang/run/v1/messages"
        for _ in 0..<5000 where stoppedPaths.withLock({ $0[path] == nil }) { try await Task.sleep(for: .milliseconds(1)) }
        #expect(stoppedPaths.withLock { $0[path] } == 1)
    }
}
