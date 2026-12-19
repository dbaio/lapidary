import Foundation

/// Everyone else. `stream_options` is left out because strict servers reject unknown fields.
public struct ChatCompletions: WireAdapter {
    public init() {}

    public var family: WireFamily { .chatCompletions }

    public func makeRequest(_ prompt: BuiltPrompt, account: ProviderAccount, policy: ModelPolicy,
                            key: Secret?, maxOutputTokens: Int) throws -> URLRequest {
        let body: JSONValue = [
            "model": .string(account.model),
            "messages": [
                ["role": "system", "content": .string(prompt.system)],
                ["role": "user", "content": .string(prompt.user)],
            ],
            policy.tokenLimitKey.rawValue: .int(maxOutputTokens),
            "stream": true,
        ]
        return try jsonRequest(
            url: account.baseURL.appending(path: "chat/completions"), body: body, policy: policy,
            auth: key.map { ["Authorization": "Bearer \($0.reveal())"] } ?? [:]
        )
    }

    public func makeDecoder() -> any StreamDecoder { Decoder() }

    public func mapError(status: Int, headers: [String: String], body: Data) -> LapidaryError {
        OpenAIStyleError.map(status: status, headers: headers, body: body)
    }

    private struct Decoder: StreamDecoder {
        var refusal = ""

        mutating func consume(_ event: SSEEvent) throws -> [WireDelta] {
            if event.data.trimmingCharacters(in: .whitespaces) == "[DONE]" { return [.done] }
            let json = try parseEvent(event)
            let choice = json["choices"]?[0]

            if json["error"] != nil, json["error"] != .null {
                throw OpenAIStyleError.streamed(json["error"])
            }

            var deltas: [WireDelta] = []
            if let usage = json["usage"], usage != .null {
                deltas.append(.usage(TokenUsage(
                    input: usage["prompt_tokens"]?.intValue,
                    output: usage["completion_tokens"]?.intValue,
                    reasoning: usage["completion_tokens_details"]?["reasoning_tokens"]?.intValue
                )))
            }
            if let text = choice?["delta"]?["content"]?.stringValue, !text.isEmpty {
                deltas.append(.text(text))
            }
            refusal += choice?["delta"]?["refusal"]?.stringValue ?? ""

            switch choice?["finish_reason"]?.stringValue {
            case nil:
                break
            case "length":
                deltas.append(.finish(refusal.isEmpty ? .truncated : .refused(refusal)))
            case "content_filter":
                throw LapidaryError.contentFiltered
            case "error":
                throw OpenAIStyleError.streamed(choice?["error"])
            default:
                deltas.append(.finish(refusal.isEmpty ? .complete : .refused(refusal)))
            }
            return deltas
        }
    }
}
