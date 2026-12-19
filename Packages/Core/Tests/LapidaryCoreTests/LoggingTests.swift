import Foundation
import Synchronization
import Testing
@testable import LapidaryCore

final class SpyLogger: LogSink {
    private let lines = Mutex<[String]>([])

    func write(_ message: StaticString, _ fields: [LogField]) {
        let line = "\(message) \(fields)"
        lines.withLock { $0.append(line) }
    }

    var all: [String] { lines.withLock { $0 } }
}

@Suite(.timeLimit(.minutes(1))) struct LoggingTests {
    private let input = "MY-PRIVATE-INPUT-TEXT"
    private let key = "sk-test-KEY-never-log-me"
    private let output = "MY-PRIVATE-OUTPUT-TEXT"

    /// Every path that logs: success, retry, HTTP error, refusal and failure.
    @Test func inputOutputAndKeysNeverReachALog() async throws {
        let clock = TestClock(skipsBackoff: true)
        let spy = SpyLogger()
        let providerEcho = #"{"error":{"type":"invalid_request_error","message":"\#(input) was rejected"}}"#
        let hosts = ["ok", "retry", "bad", "refused", "drop"]
        let jobs = hosts.map { RunJob(preset: Make.preset($0), account: Make.account(host: "\($0).test")) }

        let transport = FakeTransport { [output] request, attempt in
            switch (request.url?.host, attempt) {
            case ("retry.test", 0): return .status(500, body: providerEcho)
            case ("bad.test", _): return .status(400, body: providerEcho)
            case ("refused.test", _): return .sse(Make.sse([output], stop: "refusal"))
            case ("drop.test", 0): return .drop(partial: Make.partial([output]), .networkConnectionLost)
            default: return .sse(Make.sse([output]))
            }
        }
        let engine = Make.engine(transport, clock: clock, log: Log(sink: spy))
        let events = await drive(await engine.run(Make.plan(text: input, jobs: jobs)), clock: clock)

        #expect(events.failures.count == 1)     // the paths really ran
        #expect(events.finished.count == 4)
        #expect(!spy.all.isEmpty)
        #expect(spy.all.contains { $0.contains("http error") })
        #expect(spy.all.contains { $0.contains("retrying") })
        #expect(spy.all.contains { $0.contains("job failed") })

        // The spy would catch a leak: the key and text did go out on the wire.
        let body = String(decoding: try #require(transport.requests.first?.httpBody), as: UTF8.self)
        #expect(body.contains(input))
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization")?.contains(key) == true)

        for line in spy.all {
            #expect(!line.contains(input))
            #expect(!line.contains(output))
            #expect(!line.contains(key))
            #expect(!line.contains("Bearer"))
        }
    }

    @Test func secretRedactsEverywhere() {
        let secret = Secret(key)
        #expect("\(secret)" == "<redacted>")
        #expect(String(describing: secret) == "<redacted>")
        #expect(String(reflecting: secret) == "<redacted>")
        #expect(secret.reveal() == key)

        var dumped = ""
        dump(secret, to: &dumped)
        #expect(!dumped.contains(key))
        #expect(!"\([secret])".contains(key))
        #expect(!"\(["key": secret])".contains(key))
    }

    @Test func builtPromptRedactsEverywhere() {
        let plan = Make.plan(text: input)
        let prompt = PromptBuilder.build(plan, job: plan.jobs[0], nonce: Nonce())
        #expect(prompt.user.contains(input))
        #expect(!"\(prompt)".contains(input))
        #expect(!String(reflecting: prompt).contains(input))

        var dumped = ""
        dump(prompt, to: &dumped)
        #expect(!dumped.contains(input))
    }

    @Test func logAcceptsOnlyAClosedFieldSet() {
        let spy = SpyLogger()
        let log = Log(sink: spy)
        log("hello", .provider(.anthropic), .status(429), .attempt(2), .tokens(10), .model("m"))
        #expect(spy.all.count == 1)
        Log.off("dropped")
    }
}
