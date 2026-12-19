import Foundation
import LapidaryCore

/// Everything the windows share. One exists, created at launch.
final class AppEnvironment {
    let settings = AppSettings()
    let secrets = KeychainSecretStore()
    let target = TextTarget()
    let catalog: ModelCatalog
    let library: PresetLibrary
    let engine: RunEngine

    /// `supportDirectory` is for the state renderer, which must not touch real presets.
    init(supportDirectory: URL? = nil) throws {
        let support = try supportDirectory ?? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Lapidary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        let override = support.appending(path: "model-policies.override.json")
        let hasOverride = FileManager.default.fileExists(atPath: override.path(percentEncoded: false))
        catalog = try ModelCatalog.bundled(overrideURL: hasOverride ? override : nil)
        library = try PresetLibrary(directory: support.appending(path: "Presets"), settings: settings)
        engine = RunEngine(transport: URLSessionTransport(), secrets: secrets, catalog: catalog)
    }

    /// "Claude Haiku 5.5" for a model the catalog suggests, else the raw ID.
    func modelName(_ account: ProviderAccount) -> String {
        catalog.provider(account.kind)?.models?.first { $0.id == account.model }?.name ?? account.model
    }

    /// Nil when no provider is configured.
    func job(for preset: Preset) -> RunJob? {
        let binding = settings.binding(for: preset.id)
        let chosen = binding?.accountID.flatMap(settings.account(id:))
        guard var account = chosen ?? settings.defaultAccount else { return nil }
        if let model = binding?.model, !model.isEmpty { account.model = model }
        return RunJob(preset: preset, account: account, maxOutputTokens: binding?.maxOutputTokens)
    }
}

extension ProviderKind {
    var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .xai: "xAI"
        case .groq: "Groq"
        case .mistral: "Mistral"
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        case .ollama: "Ollama"
        case .custom: "Custom"
        }
    }

    var needsKey: Bool {
        switch self {
        case .ollama, .custom: false
        default: true
        }
    }

    var hasEditableURL: Bool {
        switch self {
        case .ollama, .custom: true
        default: false
        }
    }

    /// Checked on 2026-11-07. Terms change, so this names the behaviour rather than promising it.
    var privacyNote: String {
        switch self {
        case .gemini:
            "Free-tier content may be used to improve Google products. Lapidary cannot tell which tier your key is on."
        case .openai, .xai:
            "Lapidary asks this provider not to store the request (store: false)."
        case .ollama:
            "Stays on this Mac."
        case .custom:
            "Goes to the address above."
        default:
            "Sent to this provider under the terms of your API account."
        }
    }
}
