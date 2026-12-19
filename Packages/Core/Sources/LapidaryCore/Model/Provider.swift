import Foundation

public enum WireFamily: String, Codable, Sendable {
    case anthropicMessages, openAIResponses, geminiInteractions, chatCompletions
}

public enum ProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    case anthropic, openai, gemini, xai, groq, mistral, deepseek, openrouter, ollama, custom
}

public struct ProviderAccount: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID, kind: ProviderKind, wire: WireFamily, baseURL: URL, model: String
    public var keyRef: SecretRef, maxConcurrent: Int
    public var workspaceID: String?   // Anthropic: required by keys not scoped to a workspace

    public init(
        id: UUID = UUID(), kind: ProviderKind, wire: WireFamily, baseURL: URL, model: String,
        keyRef: SecretRef, maxConcurrent: Int = 4, workspaceID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.wire = wire
        self.baseURL = baseURL
        self.model = model
        self.keyRef = keyRef
        self.maxConcurrent = maxConcurrent
        self.workspaceID = workspaceID
    }
}

/// Which account and model a preset uses. Lives in local settings and is NEVER exported, so a
/// shared preset file cannot redirect text anywhere.
public struct PresetBinding: Codable, Hashable, Sendable {
    public var presetID: UUID, accountID: UUID?, model: String?, maxOutputTokens: Int?

    public init(presetID: UUID, accountID: UUID? = nil, model: String? = nil, maxOutputTokens: Int? = nil) {
        self.presetID = presetID
        self.accountID = accountID
        self.model = model
        self.maxOutputTokens = maxOutputTokens
    }
}

/// One entry of `providers.json`.
public struct ProviderDefaults: Codable, Hashable, Sendable {
    public enum Auth: String, Codable, Hashable, Sendable { case bearer, googApiKey, none }

    public var kind: ProviderKind, wire: WireFamily, baseURL: URL, auth: Auth
    public var headers: [String: String]?, defaultModel: String?, maxConcurrent: Int?
    public var models: [ModelSuggestion]?
}

/// A model worth offering by name. The picker shows these first, and the provider's live list
/// covers everything else.
public struct ModelSuggestion: Codable, Hashable, Sendable, Identifiable {
    public var id: String, name: String, note: String
    public var inputPrice: Double?, outputPrice: Double?   // USD per million tokens
    public var suggested: Bool?

    public init(id: String, name: String, note: String, inputPrice: Double? = nil,
                outputPrice: Double? = nil, suggested: Bool? = nil) {
        self.id = id
        self.name = name
        self.note = note
        self.inputPrice = inputPrice
        self.outputPrice = outputPrice
        self.suggested = suggested
    }

    /// Five rewrites of a 200-word text: about 3,000 tokens in and 1,500 out, reasoning off.
    public var costOfTypicalRun: Double? {
        guard let inputPrice, let outputPrice else { return nil }
        return (inputPrice * 3_000 + outputPrice * 1_500) / 1_000_000
    }
}
