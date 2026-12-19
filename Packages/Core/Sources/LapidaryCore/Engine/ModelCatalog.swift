import Foundation

/// Provider defaults and model quirks, as data. A new model is one line of JSON.
public struct ModelCatalog: Sendable {
    public var providers: [ProviderDefaults]
    public var rules: [PolicyRule]

    public init(providers: [ProviderDefaults], rules: [PolicyRule]) {
        self.providers = providers
        self.rules = rules
    }

    /// The bundled data, plus the user's override file when it exists.
    public static func bundled(overrideURL: URL? = nil) throws -> ModelCatalog {
        let decoder = JSONDecoder()
        let providers = try decoder.decode(ProvidersFile.self, from: Data(PackageResources.providers_json))
        var rules = try decoder.decode(PoliciesFile.self, from: Data(PackageResources.model_policies_json)).rules
        if let overrideURL, FileManager.default.fileExists(atPath: overrideURL.path) {
            rules += try decoder.decode(PoliciesFile.self, from: Data(contentsOf: overrideURL)).rules
        }
        return ModelCatalog(providers: providers.providers, rules: rules)
    }

    public static var defaultOverrideURL: URL {
        URL.applicationSupportDirectory.appending(path: "Lapidary/model-policies.override.json")
    }

    public func provider(_ kind: ProviderKind) -> ProviderDefaults? {
        providers.first { $0.kind == kind }
    }

    /// The provider's fixed headers underneath the rule's, so a rule can never lose the version.
    public func policy(for account: ProviderAccount) -> ModelPolicy {
        var policy = PolicyResolver.resolve(wire: account.wire, provider: account.kind, model: account.model, rules: rules)
        policy.headers.merge(provider(account.kind)?.headers ?? [:]) { rule, _ in rule }
        return policy
    }

    /// An account on the provider's defaults. Nil when no model is given and it has no default.
    public func makeAccount(kind: ProviderKind, model: String? = nil) -> ProviderAccount? {
        guard let defaults = provider(kind), let model = model ?? defaults.defaultModel else { return nil }
        return ProviderAccount(
            kind: kind, wire: defaults.wire, baseURL: defaults.baseURL, model: model,
            keyRef: SecretRef(id: kind.rawValue), maxConcurrent: defaults.maxConcurrent ?? 4
        )
    }

    private struct ProvidersFile: Decodable { var providers: [ProviderDefaults] }
    private struct PoliciesFile: Decodable { var rules: [PolicyRule] }
}
