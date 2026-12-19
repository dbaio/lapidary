public enum TokenLimitKey: String, Codable, Hashable, Sendable {
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
    case maxOutputTokens = "max_output_tokens"
}

public struct ModelPolicy: Codable, Hashable, Sendable {
    public var tokenLimitKey: TokenLimitKey, maxOutputTokensCap: Int
    public var bodyPatch: JSONValue             // deep-merged into the request; null deletes a key
    public var headers: [String: String]        // e.g. anthropic-beta for server-side fallbacks

    public init(
        tokenLimitKey: TokenLimitKey, maxOutputTokensCap: Int,
        bodyPatch: JSONValue = [:], headers: [String: String] = [:]
    ) {
        self.tokenLimitKey = tokenLimitKey
        self.maxOutputTokensCap = maxOutputTokensCap
        self.bodyPatch = bodyPatch
        self.headers = headers
    }
}

/// One entry of `model-policies.json`. Fields left out inherit the wire-family default rule.
/// `provider` narrows a rule for servers whose model names no glob can catch, such as Ollama.
public struct PolicyRule: Codable, Hashable, Sendable {
    public var wire: WireFamily, provider: ProviderKind?, model: String
    public var tokenLimitKey: TokenLimitKey?, maxOutputTokensCap: Int?
    public var bodyPatch: JSONValue?, headers: [String: String]?

    public init(
        wire: WireFamily, provider: ProviderKind? = nil, model: String,
        tokenLimitKey: TokenLimitKey? = nil, maxOutputTokensCap: Int? = nil,
        bodyPatch: JSONValue? = nil, headers: [String: String]? = nil
    ) {
        self.wire = wire
        self.provider = provider
        self.model = model
        self.tokenLimitKey = tokenLimitKey
        self.maxOutputTokensCap = maxOutputTokensCap
        self.bodyPatch = bodyPatch
        self.headers = headers
    }
}
