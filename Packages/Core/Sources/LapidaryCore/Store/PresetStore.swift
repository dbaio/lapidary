import Foundation

/// One `.lapidarypreset` file per preset. Deleting a seed leaves a tombstone so it stays gone.
public struct PresetStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Lapidary/Presets")
    }

    /// A file that no longer parses is skipped, so one bad file cannot lose the rest.
    public func load() throws -> [Preset] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lapidarypreset" }
            .compactMap { try? PresetDocument.decoded(from: Data(contentsOf: $0)).presets.first }
            .sorted { $0.name < $1.name }
    }

    public func save(_ preset: Preset) throws {
        try prepareDirectory()
        try PresetDocument(presets: [preset]).encoded().write(to: url(for: preset.id), options: .atomic)
    }

    public func delete(_ preset: Preset) throws {
        if let seed = preset.seed {
            try saveTombstones(tombstones().union([seed.id]))
        }
        try FileManager.default.removeItem(at: url(for: preset.id))
    }

    public func tombstones() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: tombstonesURL.path) else { return [] }
        return try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: tombstonesURL))
    }

    /// Runs on launch. Returns the presets after reconciling.
    public func reconcile(seeds: [Preset], now: Date = .now) throws -> [Preset] {
        let changes = SeedReconciler.reconcile(existing: try load(), seeds: seeds, tombstones: try tombstones(), now: now)
        for preset in changes { try save(preset) }
        return try load()
    }

    /// Copies the bundled seed back over the preset and clears any tombstone.
    public func restoreDefault(seedID: String, seeds: [Preset], now: Date = .now) throws -> Preset? {
        guard var restored = seeds.first(where: { $0.seed?.id == seedID }) else { return nil }
        if let current = try load().first(where: { $0.seed?.id == seedID }) { restored.id = current.id }
        restored.modifiedAt = now
        try saveTombstones(tombstones().subtracting([seedID]))
        try save(restored)
        return restored
    }

    private var tombstonesURL: URL { directory.appending(path: "tombstones.json") }

    private func url(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).lapidarypreset")
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func saveTombstones(_ tombstones: Set<String>) throws {
        try prepareDirectory()
        try JSONEncoder().encode(tombstones.sorted()).write(to: tombstonesURL, options: .atomic)
    }
}
