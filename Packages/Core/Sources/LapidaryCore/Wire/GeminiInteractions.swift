import Foundation

public struct GeminiInteractions: WireAdapter {
    public init() {}

    public var family: WireFamily { .geminiInteractions }

    public func makeRequest(_ prompt: BuiltPrompt, account: ProviderAccount, policy: ModelPolicy,
                            key: Secret?, maxOutputTokens: Int) throws -> URLRequest {
        guard let key else { throw LapidaryError.missingAPIKey }
        let body: JSONValue = [
            "model": .string(account.model),
            "system_instruction": .string(prompt.system),
            "input": .string(prompt.user),
            "generation_config": [policy.tokenLimitKey.rawValue: .int(maxOutputTokens)],
            "stream": true,
            "store": false,
        ]
        var url = account.baseURL.appending(path: "v1beta/interactions")
        url.append(queryItems: [URLQueryItem(name: "alt", value: "sse")])
        return try jsonRequest(url: url, body: body, policy: policy, auth: ["x-goog-api-key": key.reveal()])
    }

    public func makeDecoder() -> any StreamDecoder { Decoder() }

    public func mapError(status: Int, headers: [String: String], body: Data) -> LapidaryError {
        let json = try? JSONValue.parse(body)
        let error = json?["error"]
        let code = error?["code"]?.stringValue ?? error?["status"]?.stringValue
        let message = error?["message"]?.stringValue

        if status == 400, Self.isRefusal(code) { return .refused(message) }

        // Google sends the wait in the body, and 429 covers both per-minute and daily limits.
        let raw = String(decoding: body, as: UTF8.self)
        return classify(
            status: status, code: code, message: message,
            retryAfter: retryAfter(in: headers) ?? Self.retryDelay(error),
            quotaExhausted: raw.contains("PerDay") || isQuotaCode(code)
        )
    }

    /// Not documented for this API: the names are those Gemini uses for blocked content elsewhere.
    private static func isRefusal(_ code: String?) -> Bool {
        guard let code = code?.lowercased() else { return false }
        return ["safety", "blocked", "prohibited", "recitation", "refus"].contains { code.contains($0) }
    }

    private static func retryDelay(_ error: JSONValue?) -> Duration? {
        guard case .array(let details)? = error?["details"] else { return nil }
        for detail in details {
            if let delay = detail["retryDelay"]?.stringValue, delay.hasSuffix("s"),
               let seconds = Double(delay.dropLast()) {
                return .seconds(seconds)
            }
        }
        return nil
    }

    private static func streamed(_ error: JSONValue?) -> LapidaryError {
        let code = error?["code"]?.stringValue
        let message = error?["message"]?.stringValue
        if isRefusal(code) { return .refused(message) }
        let status = switch code?.lowercased() {
        case "invalid_argument", "invalid_request", "bad_request": 400
        case "unauthenticated": 401
        case "permission_denied": 403
        case "not_found": 404
        case "resource_exhausted", "rate_limit_exceeded", "too_many_requests": 429
        case "unavailable", "service_unavailable": 503
        case "gateway_timeout", "deadline_exceeded": 504
        default: 500
        }
        return classify(status: status, code: code, message: message, retryAfter: nil, quotaExhausted: isQuotaCode(code))
    }

    private struct Decoder: StreamDecoder {
        var nonOutputSteps: Set<Int> = []

        mutating func consume(_ event: SSEEvent) throws -> [WireDelta] {
            if event.data == "[DONE]" { return [.done] }
            let json = try parseEvent(event)
            switch json["event_type"]?.stringValue ?? event.event {
            case "step.start":
                if let index = json["index"]?.intValue, json["step"]?["type"]?.stringValue != "model_output" {
                    nonOutputSteps.insert(index)
                }
                return []

            case "step.delta":
                guard json["delta"]?["type"]?.stringValue == "text",
                      let text = json["delta"]?["text"]?.stringValue,
                      !nonOutputSteps.contains(json["index"]?.intValue ?? -1)
                else { return [] }
                return [.text(text)]

            case "interaction.completed":
                return try Self.completion(json["interaction"])

            case "error":
                throw GeminiInteractions.streamed(json["error"])

            default:
                return []
            }
        }

        private static func completion(_ interaction: JSONValue?) throws -> [WireDelta] {
            var deltas: [WireDelta] = []
            if let usage = interaction?["usage"] {
                deltas.append(.usage(TokenUsage(
                    input: usage["total_input_tokens"]?.intValue,
                    output: usage["total_output_tokens"]?.intValue,
                    reasoning: usage["total_thought_tokens"]?.intValue
                )))
            }
            switch interaction?["status"]?.stringValue {
            case "failed":
                throw GeminiInteractions.streamed(interaction?["errors"]?[0])
            case "cancelled":
                throw LapidaryError.cancelled
            case "incomplete":
                deltas.append(.finish(.truncated))
            default:
                deltas.append(.finish(.complete))
            }
            return deltas
        }
    }
}
