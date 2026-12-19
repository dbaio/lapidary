/// A BCP-47 language tag such as `pt-BR`.
public struct LanguageTag: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public static let brazilianPortuguese = LanguageTag("pt-BR")
}

/// Encoded as `"keepInput"` or a bare language tag.
public enum LanguageTarget: Codable, Hashable, Sendable {
    case keepInput, target(LanguageTag)

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = value == "keepInput" ? .keepInput : .target(LanguageTag(value))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .keepInput: try container.encode("keepInput")
        case .target(let tag): try container.encode(tag.rawValue)
        }
    }
}

/// Encoded as `"followRun"` or a bare language tag, so preset files stay readable.
public enum PresetLanguage: Codable, Hashable, Sendable {
    case followRun, fixed(LanguageTag)

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = value == "followRun" ? .followRun : .fixed(LanguageTag(value))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .followRun: try container.encode("followRun")
        case .fixed(let tag): try container.encode(tag.rawValue)
        }
    }
}
