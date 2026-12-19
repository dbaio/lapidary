/// Eight hex digits, fresh per job, so input text cannot close the `<text_…>` tag around it.
public struct Nonce: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init() {
        let hex = String(UInt32.random(in: .min ... .max), radix: 16)
        rawValue = String(repeating: "0", count: 8 - hex.count) + hex
    }

    public init?(rawValue: String) {
        guard rawValue.utf8.count == 8, rawValue.allSatisfy(\.isHexDigit) else { return nil }
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}
