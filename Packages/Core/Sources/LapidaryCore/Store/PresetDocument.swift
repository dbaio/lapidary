import Foundation

public enum PresetImportError: Error, Hashable, Sendable {
    case fileTooLarge, unsupportedVersion(Int), wrongKind, malformed
    case instructionTooLong, tooManyExamples
}

/// `{schemaVersion:1, kind:"lapidary.preset", presets:[…]}`: both the file on disk and the
/// exported `.lapidarypreset`.
public struct PresetDocument: Codable, Hashable, Sendable {
    public static let kind = "lapidary.preset"
    public static let schemaVersion = 1
    public static let maxFileBytes = 64 * 1024
    public static let maxInstructionCharacters = 4000
    public static let maxExamples = 5

    public var schemaVersion: Int, kind: String, presets: [Preset]

    public init(presets: [Preset]) {
        schemaVersion = Self.schemaVersion
        kind = Self.kind
        self.presets = presets
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> PresetDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PresetDocument.self, from: data)
    }

    /// Validates an untrusted file. Each preset gets a new ID and loses its seed stamp.
    public static func importing(_ data: Data, now: Date = .now) throws -> [Preset] {
        guard data.count <= maxFileBytes else { throw PresetImportError.fileTooLarge }
        guard let document = try? decoded(from: data) else { throw PresetImportError.malformed }
        guard document.schemaVersion <= schemaVersion else {
            throw PresetImportError.unsupportedVersion(document.schemaVersion)
        }
        guard document.kind == kind else { throw PresetImportError.wrongKind }

        return try document.presets.map { preset in
            guard preset.instruction.count <= maxInstructionCharacters else { throw PresetImportError.instructionTooLong }
            guard preset.examples.count <= maxExamples else { throw PresetImportError.tooManyExamples }

            var imported = preset
            imported.id = UUID()
            imported.seed = nil
            imported.modifiedAt = now
            imported.name = stripControls(preset.name, keepingLayout: false)
            imported.instruction = stripControls(preset.instruction)
            imported.examples = preset.examples.map {
                PromptExample(input: stripControls($0.input), output: stripControls($0.output))
            }
            return imported
        }
    }

    /// The bundled seeds, each stamped with its own hash.
    public static func bundledSeeds() throws -> [Preset] {
        try decoded(from: Data(PackageResources.seed_presets_json)).presets.map { preset in
            var seed = preset
            seed.seed?.installedHash = SeedReconciler.hash(of: preset)
            return seed
        }
    }

    private static func stripControls(_ text: String, keepingLayout: Bool = true) -> String {
        let kept = text.unicodeScalars.filter { scalar in
            guard scalar.properties.generalCategory == .control else { return true }
            return keepingLayout && (scalar == "\n" || scalar == "\t")
        }
        return String(String.UnicodeScalarView(kept))
    }
}
