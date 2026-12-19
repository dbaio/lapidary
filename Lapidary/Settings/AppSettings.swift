import Foundation
import LapidaryCore
import Observation

/// Everything here is safe in UserDefaults. API keys live in the Keychain.
@Observable
final class AppSettings {
    /// Swapped by the state renderer, so rendering never touches real settings.
    static var defaults = UserDefaults.standard

    var accounts: [ProviderAccount] = load("accounts") ?? [] {
        didSet { Self.save(accounts, "accounts") }
    }
    var defaultAccountID: UUID? = load("defaultAccountID") {
        didSet { Self.save(defaultAccountID, "defaultAccountID") }
    }
    var bindings: [PresetBinding] = load("bindings") ?? [] {
        didSet { Self.save(bindings, "bindings") }
    }
    var myLanguages: [LanguageTag] = load("myLanguages") ?? [LanguageTag("en"), LanguageTag("pt-BR")] {
        didSet { Self.save(myLanguages, "myLanguages") }
    }
    var presetOrder: [UUID] = load("presetOrder") ?? [] {
        didSet { Self.save(presetOrder, "presetOrder") }
    }
    var autoRun: Bool = load("autoRun") ?? true {
        didSet { Self.save(autoRun, "autoRun") }
    }
    var autoRunLimit: Int = load("autoRunLimit") ?? 4000 {
        didSet { Self.save(autoRunLimit, "autoRunLimit") }
    }
    var copyFallback: Bool = load("copyFallback") ?? true {
        didSet { Self.save(copyFallback, "copyFallback") }
    }
    var permissionNoticeDismissed: Bool = load("permissionNoticeDismissed") ?? false {
        didSet { Self.save(permissionNoticeDismissed, "permissionNoticeDismissed") }
    }
    var hasLaunchedBefore: Bool = load("hasLaunchedBefore") ?? false {
        didSet { Self.save(hasLaunchedBefore, "hasLaunchedBefore") }
    }

    var defaultAccount: ProviderAccount? {
        accounts.first { $0.id == defaultAccountID } ?? accounts.first
    }

    func account(id: UUID) -> ProviderAccount? {
        accounts.first { $0.id == id }
    }

    func account(kind: ProviderKind) -> ProviderAccount? {
        accounts.first { $0.kind == kind }
    }

    /// One account per provider, which is all the panel needs.
    func upsert(_ account: ProviderAccount) {
        if let index = accounts.firstIndex(where: { $0.kind == account.kind }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        if defaultAccountID == nil { defaultAccountID = account.id }
    }

    func removeAccount(kind: ProviderKind) {
        guard let account = account(kind: kind) else { return }
        accounts.removeAll { $0.id == account.id }
        bindings.removeAll { $0.accountID == account.id }
        if defaultAccountID == account.id { defaultAccountID = accounts.first?.id }
    }

    func binding(for presetID: UUID) -> PresetBinding? {
        bindings.first { $0.presetID == presetID }
    }

    func setBinding(_ binding: PresetBinding) {
        bindings.removeAll { $0.presetID == binding.presetID }
        if binding.accountID != nil || !(binding.model ?? "").isEmpty || binding.maxOutputTokens != nil {
            bindings.append(binding)
        }
    }

    private static func load<Value: Decodable>(_ key: String) -> Value? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private static func save<Value: Encodable>(_ value: Value, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
