import Foundation
import LapidaryCore
import Observation

@Observable
final class PresetLibrary {
    private(set) var presets: [Preset] = []
    private let store: PresetStore
    private let seeds: [Preset]
    private let settings: AppSettings

    init(directory: URL, settings: AppSettings) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.store = PresetStore(directory: directory)
        self.settings = settings
        self.seeds = try PresetDocument.bundledSeeds()
        presets = sorted(try store.reconcile(seeds: seeds))
    }

    func save(_ preset: Preset) throws {
        var updated = preset
        updated.modifiedAt = .now
        try store.save(updated)
        if let index = presets.firstIndex(where: { $0.id == updated.id }) {
            presets[index] = updated
        } else {
            presets.append(updated)
            remember()
        }
    }

    func delete(_ preset: Preset) throws {
        try store.delete(preset)
        presets.removeAll { $0.id == preset.id }
        remember()
    }

    func move(from source: IndexSet, to destination: Int) {
        presets.move(fromOffsets: source, toOffset: destination)
        remember()
    }

    func restoreSeeds() throws {
        for seed in seeds {
            guard let id = seed.seed?.id else { continue }
            _ = try store.restoreDefault(seedID: id, seeds: seeds)
        }
        presets = sorted(try store.load())
        remember()
    }

    /// Returns how many presets the file added.
    func importPresets(from url: URL) throws -> Int {
        let imported = try PresetDocument.importing(try Data(contentsOf: url))
        for preset in imported { try save(preset) }
        return imported.count
    }

    func exportPresets(_ presets: [Preset], to url: URL) throws {
        try PresetDocument(presets: presets).encoded().write(to: url, options: .atomic)
    }

    private func remember() {
        settings.presetOrder = presets.map(\.id)
    }

    /// The user's order first, then seeds in their shipped order, then the rest by name.
    private func sorted(_ presets: [Preset]) -> [Preset] {
        let order = settings.presetOrder
        let seedOrder = seeds.compactMap(\.seed?.id)
        func rank(_ preset: Preset) -> (Int, Int, String) {
            let saved = order.firstIndex(of: preset.id) ?? Int.max
            let seed = preset.seed.flatMap { seedOrder.firstIndex(of: $0.id) } ?? Int.max
            return (saved, seed, preset.name)
        }
        return presets.sorted { rank($0) < rank($1) }
    }
}
