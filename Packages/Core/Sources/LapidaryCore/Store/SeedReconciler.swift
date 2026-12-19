import Foundation

public enum SeedReconciler {
    /// Returns the presets to write: missing seeds unless tombstoned, and unmodified ones that
    /// changed upstream. A preset the user edited no longer matches its hash, so it stays.
    public static func reconcile(existing: [Preset], seeds: [Preset], tombstones: Set<String>, now: Date = .now) -> [Preset] {
        seeds.compactMap { seed -> Preset? in
            guard let stamp = seed.seed else { return nil }
            guard let current = existing.first(where: { $0.seed?.id == stamp.id }) else {
                return tombstones.contains(stamp.id) ? nil : seed
            }
            guard let installed = current.seed,
                  hash(of: current) == installed.installedHash,
                  stamp.installedHash != installed.installedHash || stamp.version != installed.version
            else { return nil }

            var updated = seed
            updated.id = current.id
            updated.modifiedAt = now
            return updated
        }
    }

    /// FNV-1a over the user-editable fields. Only compares content, so it need not be cryptographic.
    public static func hash(of preset: Preset) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let content = try? encoder.encode(HashedContent(preset))
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in content ?? Data() {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    private struct HashedContent: Encodable {
        let name: String, instruction: String, outputLanguage: PresetLanguage
        let examples: [PromptExample], showsDiff: Bool, runsByDefault: Bool

        init(_ preset: Preset) {
            name = preset.name
            instruction = preset.instruction
            outputLanguage = preset.outputLanguage
            examples = preset.examples
            showsDiff = preset.showsDiff
            runsByDefault = preset.runsByDefault
        }
    }
}
