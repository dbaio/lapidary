import Foundation

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<UInt8, any Error>)
}

public protocol WireAdapter: Sendable {
    var family: WireFamily { get }
    func makeRequest(_ prompt: BuiltPrompt, account: ProviderAccount, policy: ModelPolicy,
                     key: Secret?, maxOutputTokens: Int) throws -> URLRequest
    func makeDecoder() -> any StreamDecoder
    func mapError(status: Int, headers: [String: String], body: Data) -> LapidaryError
}

public protocol StreamDecoder {
    mutating func consume(_ event: SSEEvent) throws -> [WireDelta]
}

public enum WireDelta: Hashable, Sendable {
    case text(String)
    case usage(TokenUsage)
    case finish(Finish)
    case note(CardNote)
    case done                   // nothing useful follows, stop reading
}

public func wireAdapter(for family: WireFamily) -> any WireAdapter {
    switch family {
    case .anthropicMessages: AnthropicMessages()
    case .openAIResponses: OpenAIResponses()
    case .geminiInteractions: GeminiInteractions()
    case .chatCompletions: ChatCompletions()
    }
}

/// Authentication goes on last, so a policy header can never replace it.
func jsonRequest(url: URL, body: JSONValue, policy: ModelPolicy, auth: [String: String]) throws -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    for (name, value) in policy.headers { request.setValue(value, forHTTPHeaderField: name) }
    for (name, value) in auth { request.setValue(value, forHTTPHeaderField: name) }
    request.httpBody = try body.merging(policy.bodyPatch).encoded()
    return request
}

func parseEvent(_ event: SSEEvent) throws -> JSONValue {
    do {
        return try JSONValue.parse(Data(event.data.utf8))
    } catch {
        throw LapidaryError.malformedStream("invalid JSON in event")
    }
}

func classify(status: Int, code: String?, message: String?, retryAfter: Duration?, quotaExhausted: Bool) -> LapidaryError {
    switch status {
    case 429: .rateLimited(retryAfter: retryAfter, quotaExhausted: quotaExhausted)
    case 503, 529: .overloaded(retryAfter: retryAfter)
    case 404: .modelNotFound(message ?? "")
    default: .http(status: status, code: code, message: message)
    }
}

/// Seconds only. An HTTP-date falls back to exponential backoff.
func retryAfter(in headers: [String: String]) -> Duration? {
    guard let value = headers.first(where: { $0.key.lowercased() == "retry-after" })?.value,
          let seconds = Double(value.trimmingCharacters(in: .whitespaces)), seconds >= 0
    else { return nil }
    return .seconds(seconds)
}

func isQuotaCode(_ code: String?) -> Bool {
    guard let code = code?.lowercased() else { return false }
    return ["quota", "billing", "spend", "credit"].contains { code.contains($0) }
}
