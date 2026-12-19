import Foundation

/// OpenAI and xAI.
public struct OpenAIResponses: WireAdapter {
    public init() {}

    public var family: WireFamily { .openAIResponses }

    public func makeRequest(_ prompt: BuiltPrompt, account: ProviderAccount, policy: ModelPolicy,
                            key: Secret?, maxOutputTokens: Int) throws -> URLRequest {
        guard let key else { throw LapidaryError.missingAPIKey }
        let body: JSONValue = [
            "model": .string(account.model),
            "instructions": .string(prompt.system),
            "input": .string(prompt.user),
            policy.tokenLimitKey.rawValue: .int(maxOutputTokens),
            "store": false,
            "stream": true,
        ]
        return try jsonRequest(
            url: account.baseURL.appending(path: "v1/responses"), body: body, policy: policy,
            auth: ["Authorization": "Bearer \(key.reveal())"]
        )
    }

    public func makeDecoder() -> any StreamDecoder { Decoder() }

    public func mapError(status: Int, headers: [String: String], body: Data) -> LapidaryError {
        OpenAIStyleError.map(status: status, headers: headers, body: body)
    }

    private struct Decoder: StreamDecoder {
        var refusal = ""

        mutating func consume(_ event: SSEEvent) throws -> [WireDelta] {
            let json = try parseEvent(event)
            switch json["type"]?.stringValue ?? event.event {
            case "response.output_text.delta":
                return (json["delta"]?.stringValue).map { [.text($0)] } ?? []

            case "response.refusal.delta":
                refusal += json["delta"]?.stringValue ?? ""
                return []

            case "response.refusal.done":
                refusal = json["refusal"]?.stringValue ?? refusal
                return []

            case "response.completed":
                let finish: Finish = refusal.isEmpty ? .complete : .refused(refusal)
                return Self.usage(json) + [.finish(finish), .done]

            case "response.incomplete":
                if json["response"]?["incomplete_details"]?["reason"]?.stringValue == "content_filter" {
                    throw LapidaryError.contentFiltered
                }
                return Self.usage(json) + [.finish(refusal.isEmpty ? .truncated : .refused(refusal)), .done]

            case "response.failed":
                throw OpenAIStyleError.streamed(json["response"]?["error"])

            case "error":
                throw OpenAIStyleError.streamed(json)

            default:
                return []
            }
        }

        private static func usage(_ json: JSONValue) -> [WireDelta] {
            guard let usage = json["response"]?["usage"] else { return [] }
            return [.usage(TokenUsage(
                input: usage["input_tokens"]?.intValue,
                output: usage["output_tokens"]?.intValue,
                reasoning: usage["output_tokens_details"]?["reasoning_tokens"]?.intValue
            ))]
        }
    }
}

/// `{"error":{"message","type","code","param"}}` and the variants of OpenAI-compatible servers:
/// a numeric code (OpenRouter), a bare string (Ollama), top-level fields (Mistral).
enum OpenAIStyleError {
    static func map(status: Int, headers: [String: String], body: Data) -> LapidaryError {
        let json = try? JSONValue.parse(body)
        let error = json?["error"]
        let message = error?["message"]?.stringValue ?? error?.stringValue
            ?? json?["message"]?.stringValue ?? json?["detail"]?.stringValue
        let code = codeString(error?["code"]) ?? codeString(json?["code"])
        let type = error?["type"]?.stringValue ?? json?["type"]?.stringValue

        if status == 400, code == "unsupported_parameter" || code == "unsupported_value" {
            return .unsupportedParameter(error?["param"]?.stringValue ?? message)
        }
        return classify(
            status: status, code: code ?? type, message: message,
            retryAfter: retryAfter(in: headers),
            quotaExhausted: isQuotaCode(code) || isQuotaCode(type)
        )
    }

    /// In-stream errors arrive on a 200. A number is a real status; an unknown name counts as a
    /// server failure, which is what makes it restart.
    static func streamed(_ error: JSONValue?) -> LapidaryError {
        let code = codeString(error?["code"])
        let message = error?["message"]?.stringValue
        switch code {
        case "content_filter": return .contentFiltered
        case "invalid_prompt", "bio_policy", "misalignment_policy_violation": return .refused(message)
        case "rate_limit_exceeded": return .rateLimited(retryAfter: nil, quotaExhausted: false)
        default: break
        }
        if isQuotaCode(code) { return .rateLimited(retryAfter: nil, quotaExhausted: true) }
        let status = error?["code"]?.intValue ?? 500
        return classify(status: status, code: code, message: message, retryAfter: nil, quotaExhausted: false)
    }

    private static func codeString(_ value: JSONValue?) -> String? {
        value?.stringValue ?? value?.intValue.map(String.init)
    }
}
