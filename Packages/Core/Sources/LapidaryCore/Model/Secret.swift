public struct SecretRef: Codable, Hashable, Sendable {
    public var id: String

    public init(id: String) { self.id = id }
}

/// Redacts itself everywhere, so interpolating one by accident leaks nothing.
public struct Secret: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    public init(_ value: String) { self.value = value }

    /// The only way to the key. Call it when building a request header and nowhere else.
    public func reveal() -> String { value }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The app implements this with the Keychain; the CLI reads the environment.
public protocol SecretStore: Sendable {
    func secret(_ ref: SecretRef) async throws -> Secret?
    func set(_ secret: Secret?, for ref: SecretRef) async throws
    var isPersistent: Bool { get }
}
