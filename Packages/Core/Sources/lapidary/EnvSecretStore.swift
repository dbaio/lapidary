import Foundation
import LapidaryCore

/// Keys come from the environment only, and only for this process.
struct EnvSecretStore: SecretStore {
    let environment: [String: String]

    var isPersistent: Bool { false }

    func secret(_ ref: SecretRef) async throws -> Secret? {
        value(for: ref.id).map(Secret.init)
    }

    func set(_ secret: Secret?, for ref: SecretRef) async throws {}

    func hasKey(for kind: ProviderKind) -> Bool {
        value(for: kind.rawValue) != nil
    }

    static func variableNames(for provider: String) -> [String] {
        let upper = provider.uppercased()
        let standard = ["anthropic", "openai", "gemini"].contains(provider) ? ["\(upper)_API_KEY"] : []
        return ["LAPIDARY_\(upper)_API_KEY"] + standard
    }

    private func value(for provider: String) -> String? {
        Self.variableNames(for: provider).lazy
            .compactMap { environment[$0] }
            .first { !$0.isEmpty }
    }
}
