import Foundation

public struct PromptExample: Codable, Hashable, Sendable {
    public var input: String, output: String

    public init(input: String, output: String) {
        self.input = input
        self.output = output
    }
}

/// Marks a preset as installed from a bundled seed.
public struct SeedStamp: Codable, Hashable, Sendable {
    public var id: String, version: Int, installedHash: String

    public init(id: String, version: Int, installedHash: String) {
        self.id = id
        self.version = version
        self.installedHash = installedHash
    }
}

/// Has no provider, model, URL or key field by design: a shared file cannot redirect text.
public struct Preset: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID, name: String, instruction: String
    public var outputLanguage: PresetLanguage, examples: [PromptExample]
    public var showsDiff: Bool, runsByDefault: Bool
    public var seed: SeedStamp?, modifiedAt: Date

    public init(
        id: UUID = UUID(), name: String, instruction: String,
        outputLanguage: PresetLanguage = .followRun, examples: [PromptExample] = [],
        showsDiff: Bool = false, runsByDefault: Bool = true,
        seed: SeedStamp? = nil, modifiedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.instruction = instruction
        self.outputLanguage = outputLanguage
        self.examples = examples
        self.showsDiff = showsDiff
        self.runsByDefault = runsByDefault
        self.seed = seed
        self.modifiedAt = modifiedAt
    }
}
