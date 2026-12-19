import Foundation

public struct AnthropicMessages: WireAdapter {
    public init() {}

    public var family: WireFamily { .anthropicMessages }

    public func makeRequest(_ prompt: BuiltPrompt, account: ProviderAccount, policy: ModelPolicy,
                            key: Secret?, maxOutputTokens: Int) throws -> URLRequest {
        guard let key else { throw LapidaryError.missingAPIKey }
        let body: JSONValue = [
            "model": .string(account.model),
            "system": .string(prompt.system),
            "messages": [["role": "user", "content": .string(prompt.user)]],
            policy.tokenLimitKey.rawValue: .int(maxOutputTokens),
            "stream": true,
        ]
        var auth = ["Authorization": "Bearer \(key.reveal())"]
        if let workspaceID = account.workspaceID { auth["anthropic-workspace-id"] = workspaceID }
        return try jsonRequest(url: account.baseURL.appending(path: "v1/messages"), body: body, policy: policy, auth: auth)
    }

    public func makeDecoder() -> any StreamDecoder { Decoder() }

    public func mapError(status: Int, headers: [String: String], body: Data) -> LapidaryError {
        let error = (try? JSONValue.parse(body))?["error"]
        return Self.error(status: status, body: error, retryAfter: retryAfter(in: headers))
    }

    private static func error(status: Int, body: JSONValue?, retryAfter: Duration?) -> LapidaryError {
        let code = body?["details"]?["error_code"]?.stringValue
        return classify(
            status: status,
            code: body?["type"]?.stringValue,
            message: body?["message"]?.stringValue,
            retryAfter: retryAfter,
            quotaExhausted: code == "enforced_spend_limit_reached"
        )
    }

    /// An error event on a 200 stream has no status of its own, only the type a status would carry.
    private static func status(forErrorType type: String?) -> Int {
        switch type {
        case "invalid_request_error": 400
        case "authentication_error": 401
        case "billing_error": 402
        case "permission_error": 403
        case "not_found_error": 404
        case "request_too_large": 413
        case "rate_limit_error": 429
        case "timeout_error": 504
        case "overloaded_error": 529
        default: 500
        }
    }

    private struct Decoder: StreamDecoder {
        var usage = TokenUsage()

        mutating func consume(_ event: SSEEvent) throws -> [WireDelta] {
            let json = try parseEvent(event)
            switch json["type"]?.stringValue ?? event.event {
            case "message_start":
                absorb(json["message"]?["usage"])
                return []

            case "content_block_start":
                // A server fallback continues on the same stream; earlier text stays valid.
                guard json["content_block"]?["type"]?.stringValue == "fallback",
                      let model = json["content_block"]?["to"]?["model"]?.stringValue
                else { return [] }
                return [.note(.servedByFallback(model: model))]

            case "content_block_delta":
                guard json["delta"]?["type"]?.stringValue == "text_delta",
                      let text = json["delta"]?["text"]?.stringValue
                else { return [] }
                return [.text(text)]

            case "message_delta":
                absorb(json["usage"])
                var deltas: [WireDelta] = [.usage(usage)]
                if let delta = json["delta"], let reason = delta["stop_reason"]?.stringValue {
                    deltas.append(.finish(Self.finish(reason: reason, delta: delta)))
                }
                return deltas

            case "message_stop":
                return [.done]

            case "error":
                let error = json["error"]
                let status = AnthropicMessages.status(forErrorType: error?["type"]?.stringValue)
                throw AnthropicMessages.error(status: status, body: error, retryAfter: nil)

            default:
                return []
            }
        }

        /// Counts are cumulative, and `message_delta` may leave out what `message_start` gave.
        private mutating func absorb(_ json: JSONValue?) {
            usage.input = json?["input_tokens"]?.intValue ?? usage.input
            usage.output = json?["output_tokens"]?.intValue ?? usage.output
            usage.reasoning = json?["output_tokens_details"]?["thinking_tokens"]?.intValue ?? usage.reasoning
        }

        private static func finish(reason: String, delta: JSONValue) -> Finish {
            switch reason {
            case "max_tokens", "model_context_window_exceeded": .truncated
            case "refusal": .refused(delta["stop_details"]?["explanation"]?.stringValue)
            default: .complete
            }
        }
    }
}
