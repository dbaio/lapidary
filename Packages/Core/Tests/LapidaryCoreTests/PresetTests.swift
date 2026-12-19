import Foundation
import Testing
@testable import LapidaryCore

@Suite struct PresetDocumentTests {
    private func file(schemaVersion: Int = 1, kind: String = "lapidary.preset", instruction: String = "Fix it.",
                      examples: Int = 0, extra: String = "") -> Data {
        let list = (0..<examples).map { _ in #"{"input":"a","output":"b"}"# }.joined(separator: ",")
        return Data("""
            {"schemaVersion":\(schemaVersion),"kind":"\(kind)","presets":[{
              "id":"11111111-1111-4111-8111-111111111111","name":"Mine","instruction":"\(instruction)",
              "outputLanguage":"followRun","examples":[\(list)],"showsDiff":false,"runsByDefault":true,
              "seed":{"id":"fix-grammar","version":1,"installedHash":"abc"},
              "modifiedAt":"2026-01-01T00:00:00Z"\(extra)}]}
            """.utf8)
    }

    @Test func importAssignsANewIDAndClearsTheSeed() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let preset = try #require(try PresetDocument.importing(file(), now: now).first)
        #expect(preset.id.uuidString != "11111111-1111-4111-8111-111111111111")
        #expect(preset.seed == nil)
        #expect(preset.modifiedAt == now)
        #expect(preset.name == "Mine")
    }

    @Test func importRejectsANewerSchema() {
        #expect(throws: PresetImportError.unsupportedVersion(2)) { try PresetDocument.importing(file(schemaVersion: 2)) }
    }

    @Test func importRejectsTheWrongKind() {
        #expect(throws: PresetImportError.wrongKind) { try PresetDocument.importing(file(kind: "something.else")) }
    }

    @Test func importRejectsFilesOver64KB() {
        let padding = String(repeating: " ", count: 65 * 1024)
        #expect(throws: PresetImportError.fileTooLarge) { try PresetDocument.importing(file() + Data(padding.utf8)) }
    }

    @Test func importRejectsInstructionsOver4000Characters() throws {
        _ = try PresetDocument.importing(file(instruction: String(repeating: "a", count: 4000)))
        #expect(throws: PresetImportError.instructionTooLong) {
            try PresetDocument.importing(file(instruction: String(repeating: "a", count: 4001)))
        }
    }

    @Test func importRejectsMoreThanFiveExamples() throws {
        _ = try PresetDocument.importing(file(examples: 5))
        #expect(throws: PresetImportError.tooManyExamples) { try PresetDocument.importing(file(examples: 6)) }
    }

    @Test func importRejectsGarbage() {
        #expect(throws: PresetImportError.malformed) { try PresetDocument.importing(Data("nope".utf8)) }
    }

    @Test func importStripsControlCharacters() throws {
        let preset = try #require(try PresetDocument.importing(file(instruction: #"a\u0007b\nc\td\u0000"#)).first)
        #expect(preset.instruction == "ab\nc\td")
    }

    @Test func importIgnoresProviderFields() throws {
        let extra = #","provider":"evil","baseURL":"https://evil.test","model":"x","apiKey":"k""#
        let preset = try #require(try PresetDocument.importing(file(extra: extra)).first)
        let encoded = String(decoding: try PresetDocument(presets: [preset]).encoded(), as: UTF8.self)
        for field in ["evil", "baseURL", "apiKey"] { #expect(!encoded.contains(field)) }
    }

    @Test func exportRoundTripsWithTheEnvelope() throws {
        let preset = Preset(name: "P", instruction: "I", outputLanguage: .fixed(LanguageTag("pt-BR")),
                            examples: [PromptExample(input: "a", output: "b")],
                            modifiedAt: Date(timeIntervalSince1970: 1_000_000))
        let data = try PresetDocument(presets: [preset]).encoded()
        let json = try JSONValue.parse(data)
        #expect(json["schemaVersion"] == 1)
        #expect(json["kind"] == "lapidary.preset")
        #expect(json["presets"]?[0]?["outputLanguage"] == "pt-BR")
        #expect(try PresetDocument.decoded(from: data).presets == [preset])
    }

    @Test func languageEncodingsAreBareStrings() throws {
        let encoder = JSONEncoder()
        func text(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        #expect(try text(PresetLanguage.followRun) == #""followRun""#)
        #expect(try text(LanguageTarget.keepInput) == #""keepInput""#)
        #expect(try text(LanguageTarget.target(LanguageTag("en"))) == #""en""#)
        #expect(try JSONDecoder().decode(LanguageTarget.self, from: Data(#""en""#.utf8)) == .target(LanguageTag("en")))
        #expect(try JSONDecoder().decode(PresetLanguage.self, from: Data(#""followRun""#.utf8)) == .followRun)
    }
}

@Suite struct SeedTests {
    @Test func theFiveSeedsInOrder() throws {
        let seeds = try PresetDocument.bundledSeeds()
        #expect(seeds.map(\.name) == ["Fix grammar", "Simplify", "Simplify for IRC", "Improve writing", "Make professional"])
        #expect(seeds.allSatisfy { $0.runsByDefault })
        #expect(seeds.map(\.showsDiff) == [true, false, false, false, false])
        #expect(Set(seeds.map(\.id)).count == 5)
        #expect(seeds.allSatisfy { $0.seed?.installedHash.isEmpty == false })
    }

    @Test func seedInstructionsKeepWhatMatters() throws {
        let seeds = try PresetDocument.bundledSeeds()
        #expect(seeds[0].instruction.contains("unchanged"))
        #expect(seeds[0].instruction.contains("do not rephrase"))
        #expect(seeds[1].instruction.contains("simpler words and shorter sentences"))
        #expect(seeds[2].instruction.contains("lowercase"))
        #expect(seeds[2].instruction.contains("like this... example"))
        #expect(seeds[3].instruction.contains("clarity, flow"))
        #expect(seeds[4].instruction.contains("professional context"))
    }

    @Test func installsMissingSeeds() throws {
        let seeds = try PresetDocument.bundledSeeds()
        #expect(SeedReconciler.reconcile(existing: [], seeds: seeds, tombstones: []).count == 5)
    }

    @Test func tombstonedSeedsStayGone() throws {
        let seeds = try PresetDocument.bundledSeeds()
        let installed = SeedReconciler.reconcile(existing: [], seeds: seeds, tombstones: ["simplify"])
        #expect(installed.count == 4)
        #expect(!installed.contains { $0.seed?.id == "simplify" })
    }

    @Test func unchangedSeedsNeedNoWrite() throws {
        let seeds = try PresetDocument.bundledSeeds()
        #expect(SeedReconciler.reconcile(existing: seeds, seeds: seeds, tombstones: []).isEmpty)
    }

    @Test func unmodifiedSeedIsOverwrittenByANewVersionAndKeepsItsID() throws {
        let installed = try PresetDocument.bundledSeeds()
        var upgraded = installed
        upgraded[0].instruction = "New wording."
        upgraded[0].id = UUID()
        upgraded[0].seed?.version = 2
        let newHash = SeedReconciler.hash(of: upgraded[0])
        upgraded[0].seed?.installedHash = newHash

        let changes = SeedReconciler.reconcile(existing: installed, seeds: upgraded, tombstones: [])
        #expect(changes.count == 1)
        #expect(changes.first?.instruction == "New wording.")
        #expect(changes.first?.id == installed[0].id)
    }

    @Test func modifiedSeedIsLeftAlone() throws {
        var installed = try PresetDocument.bundledSeeds()
        installed[0].instruction = "My own wording."
        var upgraded = try PresetDocument.bundledSeeds()
        upgraded[0].instruction = "New wording."
        upgraded[0].seed?.version = 2
        let newHash = SeedReconciler.hash(of: upgraded[0])
        upgraded[0].seed?.installedHash = newHash
        #expect(SeedReconciler.reconcile(existing: installed, seeds: upgraded, tombstones: []).isEmpty)
    }

    @Test func hashIgnoresIdentityButNotContent() throws {
        let seed = try #require(try PresetDocument.bundledSeeds().first)
        var moved = seed
        moved.id = UUID()
        moved.modifiedAt = .distantFuture
        #expect(SeedReconciler.hash(of: moved) == SeedReconciler.hash(of: seed))

        var edited = seed
        edited.runsByDefault.toggle()
        #expect(SeedReconciler.hash(of: edited) != SeedReconciler.hash(of: seed))
    }
}

@Suite struct PresetStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "lapidary-\(UUID().uuidString)")
    private var store: PresetStore { PresetStore(directory: directory) }

    private func withCleanup(_ body: () throws -> Void) rethrows {
        defer { try? FileManager.default.removeItem(at: directory) }
        try body()
    }

    @Test func emptyDirectoryLoadsNothing() throws {
        #expect(try store.load().isEmpty)
        #expect(try store.tombstones().isEmpty)
    }

    @Test func savesOneFilePerPreset() throws {
        try withCleanup {
            let first = Preset(name: "A", instruction: "1", modifiedAt: Date(timeIntervalSince1970: 1000))
            let second = Preset(name: "B", instruction: "2", modifiedAt: Date(timeIntervalSince1970: 1000))
            try store.save(first)
            try store.save(second)
            #expect(try store.load() == [first, second])
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(files.count == 2)
            #expect(files.allSatisfy { $0.hasSuffix(".lapidarypreset") })
        }
    }

    @Test func aBadFileDoesNotLoseTheRest() throws {
        try withCleanup {
            let preset = Preset(name: "A", instruction: "1", modifiedAt: Date(timeIntervalSince1970: 1000))
            try store.save(preset)
            try Data("nope".utf8).write(to: directory.appending(path: "broken.lapidarypreset"))
            #expect(try store.load() == [preset])
        }
    }

    @Test func reconcileThenDeleteLeavesATombstone() throws {
        try withCleanup {
            let seeds = try PresetDocument.bundledSeeds()
            let presets = try store.reconcile(seeds: seeds)
            #expect(presets.count == 5)

            let victim = try #require(presets.first { $0.seed?.id == "simplify" })
            try store.delete(victim)
            #expect(try store.tombstones() == ["simplify"])
            #expect(try store.reconcile(seeds: seeds).count == 4)
        }
    }

    @Test func deletingAUserPresetLeavesNoTombstone() throws {
        try withCleanup {
            let preset = Preset(name: "A", instruction: "1")
            try store.save(preset)
            try store.delete(preset)
            #expect(try store.tombstones().isEmpty)
        }
    }

    @Test func restoreDefaultCopiesTheSeedAndClearsTheTombstone() throws {
        try withCleanup {
            let seeds = try PresetDocument.bundledSeeds()
            var presets = try store.reconcile(seeds: seeds)

            var edited = try #require(presets.first { $0.seed?.id == "fix-grammar" })
            edited.instruction = "Mine"
            try store.save(edited)
            let restored = try #require(try store.restoreDefault(seedID: "fix-grammar", seeds: seeds))
            #expect(restored.id == edited.id)
            #expect(restored.instruction == seeds[0].instruction)

            presets = try store.load()
            let victim = try #require(presets.first { $0.seed?.id == "simplify" })
            try store.delete(victim)
            _ = try store.restoreDefault(seedID: "simplify", seeds: seeds)
            #expect(try store.tombstones().isEmpty)
            #expect(try store.load().count == 5)
            #expect(try store.restoreDefault(seedID: "unknown", seeds: seeds) == nil)
        }
    }
}
