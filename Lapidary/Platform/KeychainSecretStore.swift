import Foundation
import LapidaryCore
import Security

/// The Keychain calls behind the store, so its rules can be checked without a Keychain.
nonisolated struct KeychainItem: Sendable {
    var read: @Sendable () -> (status: OSStatus, data: Data?)
    var write: @Sendable (Data) -> Bool

    static func genericPassword(service: String, account: String) -> KeychainItem {
        @Sendable func query() -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
        }
        return KeychainItem(
            read: {
                var lookup = query()
                lookup[kSecReturnData as String] = true
                lookup[kSecMatchLimit as String] = kSecMatchLimitOne

                var item: CFTypeRef?
                let status = SecItemCopyMatching(lookup as CFDictionary, &item)
                return (status, item as? Data)
            },
            write: { data in
                let status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
                if status != errSecItemNotFound { return status == errSecSuccess }

                var attributes = query()
                attributes[kSecValueData as String] = data
                attributes[kSecAttrLabel as String] = "Lapidary API keys"
                return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
            })
    }
}

/// Keeps every provider key in one generic-password item, as a JSON map.
///
/// One item matters because a self-signed build has no Team ID, so macOS asks once per rebuild for
/// each item it reads. One item means one question per `make install`, not one per provider.
///
/// Keys set in the environment win and are read-only. Finder launches do not inherit the shell
/// environment, so that path serves Xcode schemes.
actor KeychainSecretStore: SecretStore {
    private let item: KeychainItem

    private var cache: [String: String]?
    /// Changes made while the item could not be read. A nil value is a removal.
    private var unsaved: [String: String?] = [:]
    private(set) var persistenceFailed = false

    nonisolated var isPersistent: Bool { true }

    init(item: KeychainItem = .genericPassword(
        service: Bundle.main.bundleIdentifier ?? "io.github.dbaio.lapidary", account: "providers")) {
        self.item = item
    }

    func secret(_ ref: SecretRef) -> Secret? {
        if let value = environmentValue(for: ref) { return Secret(value) }
        if let change = unsaved[ref.id] { return change.map(Secret.init) }
        return load()?[ref.id].map(Secret.init)
    }

    func set(_ secret: Secret?, for ref: SecretRef) {
        guard var keys = load() else {
            // The item is there and could not be read. Writing now would replace the whole map
            // and drop every other provider's key, so this change waits in memory.
            unsaved.updateValue(secret?.reveal(), forKey: ref.id)
            persistenceFailed = true
            return
        }
        keys[ref.id] = secret?.reveal()
        cache = keys
        persistenceFailed = !write(keys)
    }

    func hasKey(_ ref: SecretRef) -> Bool {
        secret(ref) != nil
    }

    func isFromEnvironment(_ ref: SecretRef) -> Bool {
        environmentValue(for: ref) != nil
    }

    private func environmentValue(for ref: SecretRef) -> String? {
        let environment = ProcessInfo.processInfo.environment
        let names = ["LAPIDARY_\(ref.id.uppercased())_API_KEY", "\(ref.id.uppercased())_API_KEY"]
        return names.lazy.compactMap { environment[$0] }.first { !$0.isEmpty }
    }

    /// Nil when the item exists and could not be read.
    private func load() -> [String: String]? {
        if let cache { return cache }

        let (status, data) = item.read()
        var keys: [String: String]
        switch status {
        case errSecSuccess:
            // A value that no longer decodes holds nothing this app can use, so it reads as empty.
            keys = data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        case errSecItemNotFound:
            keys = [:]
        default:
            // Cancelling the system dialog lands here. Do not cache it, so the next run asks again.
            return nil
        }

        if !unsaved.isEmpty {
            for (id, value) in unsaved { keys[id] = value }
            unsaved = [:]
            persistenceFailed = !write(keys)
        }
        cache = keys
        return keys
    }

    private func write(_ keys: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(keys) else { return false }
        return item.write(data)
    }
}
