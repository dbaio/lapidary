import Foundation
import Testing
@testable import LapidaryCore

/// These fixtures are hand-written from the docs, so they test what we believe the wire looks like.
@Suite struct WireDecodingTests {
    private let anthropic = AnthropicMessages()
    private let openAI = OpenAIResponses()
    private let gemini = GeminiInteractions()
    private let chat = ChatCompletions()

    private static let families: [(String, any WireAdapter)] = [
        ("anthropic", AnthropicMessages()), ("openai", OpenAIResponses()),
        ("gemini", GeminiInteractions()), ("chat", ChatCompletions()),
    ]

    @Test(arguments: 0..<4)
    func happyPath(family: Int) throws {
        let (name, adapter) = Self.families[family]
        let decoded = try Decoded("\(name)/happy-path.synthetic.sse", adapter)
        #expect(decoded.text == "Hello, wörld ☕")
        #expect(decoded.finish == .complete)
        #expect(decoded.done)
        #expect(decoded.usage?.input == 25)
        #expect(decoded.usage?.output == 15)
    }

    @Test(arguments: 0..<4)
    func keepAliveAndUnknownEventsAreIgnored(family: Int) throws {
        let (name, adapter) = Self.families[family]
        let decoded = try Decoded("\(name)/keep-alive.synthetic.sse", adapter)
        #expect(decoded.text == "Alive")
        #expect(decoded.finish == .complete)
    }

    @Test(arguments: 0..<4)
    func truncated(family: Int) throws {
        let (name, adapter) = Self.families[family]
        let decoded = try Decoded("\(name)/truncated.synthetic.sse", adapter)
        #expect(decoded.text == "Cut off mid")
        #expect(decoded.finish == .truncated)
    }

    @Test(arguments: 0..<3)
    func thinkingFirstNeverReachesTheText(family: Int) throws {
        let (name, adapter) = Self.families[family]
        let decoded = try Decoded("\(name)/thinking-first.synthetic.sse", adapter)
        #expect(decoded.text == "Rewritten.")
        #expect(decoded.finish == .complete)
        #expect(decoded.usage?.reasoning == 32)
    }

    @Test func chatThinkingTagsAreLeftForTheCleaner() throws {
        let decoded = try Decoded("chat/thinking-first.synthetic.sse", chat)
        let nonce = Nonce(rawValue: "00000000")!
        #expect(OutputCleaner.clean(decoded.text, nonce: nonce) == "Rewritten.")
    }

    @Test func anthropicRefusalCarriesTheExplanation() throws {
        let decoded = try Decoded("anthropic/refusal.synthetic.sse", anthropic)
        #expect(decoded.finish == .refused("This request was declined."))
    }

    @Test func anthropicFallbackKeepsEarlierTextAndNotesTheModel() throws {
        let decoded = try Decoded("anthropic/fallback.synthetic.sse", anthropic)
        #expect(decoded.text == "Kept and continued.")
        #expect(decoded.finish == .complete)
        #expect(decoded.notes == [.servedByFallback(model: "claude-sonnet-5")])
    }

    @Test func openAIRefusal() throws {
        let decoded = try Decoded("openai/refusal.synthetic.sse", openAI)
        #expect(decoded.text.isEmpty)
        #expect(decoded.finish == .refused("I can't help with that."))
    }

    @Test func geminiRefusalArrivesAsAnErrorEvent() throws {
        #expect(try Decoded.error("gemini/refusal.synthetic.sse", gemini) == .refused("The response was blocked for safety reasons."))
    }

    @Test func chatRefusal() throws {
        let decoded = try Decoded("chat/refusal.synthetic.sse", chat)
        #expect(decoded.finish == .refused("I can't help with that."))
    }

    @Test func contentFilter() throws {
        #expect(try Decoded.error("openai/content-filter.synthetic.sse", openAI) == .contentFiltered)
        #expect(try Decoded.error("chat/content-filter.synthetic.sse", chat) == .contentFiltered)
    }

    @Test func midStreamErrorsAreTransientAndTyped() throws {
        #expect(try Decoded.error("anthropic/mid-stream-error.synthetic.sse", anthropic) == .overloaded(retryAfter: nil))
        #expect(try Decoded.error("openai/mid-stream-error.synthetic.sse", openAI)
            == .http(status: 500, code: "server_error", message: "The server had an error."))
        #expect(try Decoded.error("gemini/mid-stream-error.synthetic.sse", gemini)
            == .http(status: 504, code: "gateway_timeout", message: "Deadline expired before operation could complete."))

        // OpenRouter: finish_reason "error" with a numeric status in the error object.
        let openRouter = try Decoded.error("chat/mid-stream-error.synthetic.sse", chat)
        #expect(openRouter == .http(status: 502, code: "502", message: "Provider disconnected."))
        #expect(openRouter?.isTransient == true)
    }

    @Test func chatTopLevelErrorInStream() throws {
        #expect(try Decoded.error("chat/top-level-error.synthetic.sse", chat) == .rateLimited(retryAfter: nil, quotaExhausted: false))
    }

    @Test func failedResponses() throws {
        #expect(try Decoded.error("openai/failed.synthetic.sse", openAI) == .rateLimited(retryAfter: nil, quotaExhausted: false))
        #expect(try Decoded.error("gemini/failed.synthetic.sse", gemini) == .http(status: 500, code: "internal", message: "Something broke."))
    }

    @Test func openRouterCommentsAndUsageInALateChunkWithNonEmptyChoices() throws {
        let decoded = try Decoded("chat/openrouter-comments-usage.synthetic.sse", chat)
        #expect(decoded.text == "Hello")
        #expect(decoded.finish == .complete)
        #expect(decoded.usage == TokenUsage(input: 25, output: 15, reasoning: 4))
    }

    @Test func deepSeekReasoningContentIsIgnored() throws {
        let decoded = try Decoded("chat/deepseek-reasoning.synthetic.sse", chat)
        #expect(decoded.text == "Rewritten.")
        #expect(decoded.finish == .complete)
    }

    @Test func invalidJSONIsMalformed() {
        var decoder = anthropic.makeDecoder()
        #expect(throws: LapidaryError.malformedStream("invalid JSON in event")) {
            try decoder.consume(SSEEvent(data: "{not json"))
        }
    }

    @Test func geminiTextInsideAThoughtStepIsNotOutput() throws {
        var decoder = gemini.makeDecoder()
        _ = try decoder.consume(SSEEvent(data: #"{"index":0,"step":{"type":"thought"},"event_type":"step.start"}"#))
        let deltas = try decoder.consume(SSEEvent(data: #"{"index":0,"delta":{"text":"secret","type":"text"},"event_type":"step.delta"}"#))
        #expect(deltas.isEmpty)
    }

    // MARK: Error bodies

    private func errorBody(_ path: String, _ adapter: any WireAdapter, status: Int, headers: [String: String] = [:]) throws -> LapidaryError {
        adapter.mapError(status: status, headers: headers, body: try Fixture.data(path))
    }

    @Test func anthropicErrorBodies() throws {
        #expect(try errorBody("anthropic/error-429.synthetic.json", anthropic, status: 429, headers: ["retry-after": "7"])
            == .rateLimited(retryAfter: .seconds(7), quotaExhausted: false))
        #expect(try errorBody("anthropic/error-spend-cap.synthetic.json", anthropic, status: 429)
            == .rateLimited(retryAfter: nil, quotaExhausted: true))

        // Shown verbatim, since it is the only way to learn a workspace ID is needed.
        let badRequest = try errorBody("anthropic/error-400.synthetic.json", anthropic, status: 400)
        #expect(badRequest == .http(
            status: 400, code: "invalid_request_error",
            message: "This API key is not scoped to a workspace, so this request must include the anthropic-workspace-id header."
        ))
        #expect(try errorBody("anthropic/error-404.synthetic.json", anthropic, status: 404) == .modelNotFound("model: claude-nope"))
    }

    @Test func openAIErrorBodies() throws {
        #expect(try errorBody("openai/error-429.synthetic.json", openAI, status: 429, headers: ["Retry-After": "3"])
            == .rateLimited(retryAfter: .seconds(3), quotaExhausted: false))
        #expect(try errorBody("openai/error-spend-cap.synthetic.json", openAI, status: 429)
            == .rateLimited(retryAfter: nil, quotaExhausted: true))
        #expect(try errorBody("openai/error-400.synthetic.json", openAI, status: 400) == .unsupportedParameter("reasoning.effort"))
        #expect(try errorBody("openai/error-404.synthetic.json", openAI, status: 404)
            == .modelNotFound("The model `gpt-nope` does not exist or you do not have access to it."))
    }

    @Test func geminiErrorBodies() throws {
        #expect(try errorBody("gemini/error-429.synthetic.json", gemini, status: 429)
            == .rateLimited(retryAfter: .seconds(23), quotaExhausted: false))
        #expect(try errorBody("gemini/error-429.synthetic.json", gemini, status: 429, headers: ["retry-after": "5"])
            == .rateLimited(retryAfter: .seconds(5), quotaExhausted: false))
        #expect(try errorBody("gemini/error-spend-cap.synthetic.json", gemini, status: 429)
            == .rateLimited(retryAfter: nil, quotaExhausted: true))
        #expect(try errorBody("gemini/error-400.synthetic.json", gemini, status: 400)
            == .http(status: 400, code: "invalid_argument", message: "thinking_level minimal is not supported for this model."))
        #expect(try errorBody("gemini/error-400-refusal.synthetic.json", gemini, status: 400)
            == .refused("The prompt was blocked for safety reasons."))
        #expect(try errorBody("gemini/error-404.synthetic.json", gemini, status: 404) == .modelNotFound("Model gemini-nope not found."))
    }

    @Test func chatErrorBodies() throws {
        #expect(try errorBody("chat/error-429.synthetic.json", chat, status: 429, headers: ["retry-after": "2"])
            == .rateLimited(retryAfter: .seconds(2), quotaExhausted: false))
        #expect(try errorBody("chat/error-spend-cap.synthetic.json", chat, status: 429)
            == .rateLimited(retryAfter: nil, quotaExhausted: true))
        // Mistral puts the fields at the top level, Ollama sends a bare string.
        #expect(try errorBody("chat/error-400.synthetic.json", chat, status: 400)
            == .http(status: 400, code: "3051", message: "Extra inputs are not permitted"))
        #expect(try errorBody("chat/error-404.synthetic.json", chat, status: 404) == .modelNotFound("model 'llama-nope' not found"))
    }

    @Test func overloadAndNonJSONBodies() {
        #expect(anthropic.mapError(status: 529, headers: [:], body: Data("{}".utf8)) == .overloaded(retryAfter: nil))
        #expect(openAI.mapError(status: 503, headers: ["retry-after": "4"], body: Data("<html>".utf8)) == .overloaded(retryAfter: .seconds(4)))
        #expect(chat.mapError(status: 502, headers: [:], body: Data("bad gateway".utf8)) == .http(status: 502, code: nil, message: nil))
    }

    @Test func httpDateRetryAfterIsIgnored() {
        #expect(retryAfter(in: ["Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"]) == nil)
    }

    @Test func userMessagesKeepProviderTextVerbatim() {
        let message = "This API key is not scoped to a workspace."
        #expect(LapidaryError.http(status: 400, code: "invalid_request_error", message: message).userMessage.contains(message))
        #expect(LapidaryError.modelNotFound(message).userMessage.contains(message))
        #expect(LapidaryError.refused(message).userMessage.contains(message))
    }

    @Test func transienceRules() {
        #expect(LapidaryError.network(.timedOut).isTransient)
        #expect(LapidaryError.timeout.isTransient)
        #expect(LapidaryError.http(status: 408, code: nil, message: nil).isTransient)
        #expect(LapidaryError.http(status: 500, code: nil, message: nil).isTransient)
        #expect(LapidaryError.overloaded(retryAfter: nil).isTransient)
        #expect(LapidaryError.rateLimited(retryAfter: nil, quotaExhausted: false).isTransient)

        #expect(!LapidaryError.rateLimited(retryAfter: nil, quotaExhausted: true).isTransient)
        #expect(!LapidaryError.http(status: 400, code: nil, message: nil).isTransient)
        #expect(!LapidaryError.http(status: 401, code: nil, message: nil).isTransient)
        #expect(!LapidaryError.modelNotFound("x").isTransient)
        #expect(!LapidaryError.refused(nil).isTransient)
        #expect(!LapidaryError.missingAPIKey.isTransient)
        #expect(!LapidaryError.emptyOutput.isTransient)
        #expect(!LapidaryError.malformedStream("x").isTransient)
    }
}
