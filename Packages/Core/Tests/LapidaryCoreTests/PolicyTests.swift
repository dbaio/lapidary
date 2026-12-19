import Foundation
import Testing
@testable import LapidaryCore

@Suite struct PolicyTests {
    private func policy(_ kind: ProviderKind, _ model: String) throws -> ModelPolicy {
        Make.catalog.policy(for: try #require(Make.catalog.makeAccount(kind: kind, model: model)))
    }

    @Test func globs() {
        #expect(PolicyResolver.matches(glob: "*", "anything"))
        #expect(PolicyResolver.matches(glob: "*", ""))
        #expect(PolicyResolver.matches(glob: "gpt-6-*", "gpt-6-luna"))
        #expect(!PolicyResolver.matches(glob: "gpt-6-*", "gpt-5-luna"))
        #expect(PolicyResolver.matches(glob: "claude-*-5-5", "claude-opus-5-5"))
        #expect(PolicyResolver.matches(glob: "a?c", "abc"))
        #expect(!PolicyResolver.matches(glob: "a?c", "ac"))
        #expect(!PolicyResolver.matches(glob: "exact", "exactly"))
        #expect(PolicyResolver.matches(glob: "exact", "exact"))
    }

    @Test func unknownModelUsesTheWireFamilyDefault() throws {
        #expect(try policy(.anthropic, "claude-unknown-9").bodyPatch == [:])
        #expect(try policy(.openai, "gpt-9").tokenLimitKey == .maxOutputTokens)
        #expect(try policy(.gemini, "gemini-99").bodyPatch == ["generation_config": ["thinking_level": "minimal"]])
    }

    @Test func mostSpecificRuleWins() {
        let rules = [
            PolicyRule(wire: .chatCompletions, model: "*", tokenLimitKey: .maxTokens, maxOutputTokensCap: 100),
            PolicyRule(wire: .chatCompletions, model: "a-*", maxOutputTokensCap: 200),
            PolicyRule(wire: .chatCompletions, model: "a-b-*", maxOutputTokensCap: 300),
            PolicyRule(wire: .chatCompletions, model: "a-b-c", maxOutputTokensCap: 400),
            PolicyRule(wire: .openAIResponses, model: "a-b-c", maxOutputTokensCap: 500),
        ]
        func cap(_ model: String) -> Int {
            PolicyResolver.resolve(wire: .chatCompletions, provider: .groq, model: model, rules: rules).maxOutputTokensCap
        }
        #expect(cap("z") == 100)
        #expect(cap("a-z") == 200)
        #expect(cap("a-b-z") == 300)
        #expect(cap("a-b-c") == 400)
    }

    @Test func providerRuleBeatsAGlobAndAppliesOnlyToThatProvider() {
        let rules = [
            PolicyRule(wire: .chatCompletions, model: "*", tokenLimitKey: .maxTokens, maxOutputTokensCap: 100),
            PolicyRule(wire: .chatCompletions, model: "gpt-*", maxOutputTokensCap: 200),
            PolicyRule(wire: .chatCompletions, provider: .ollama, model: "*", maxOutputTokensCap: 300),
        ]
        #expect(PolicyResolver.resolve(wire: .chatCompletions, provider: .ollama, model: "gpt-x", rules: rules).maxOutputTokensCap == 300)
        #expect(PolicyResolver.resolve(wire: .chatCompletions, provider: .groq, model: "gpt-x", rules: rules).maxOutputTokensCap == 200)
    }

    @Test func omittedFieldsInheritTheFamilyDefault() {
        let rules = [
            PolicyRule(wire: .chatCompletions, model: "*", tokenLimitKey: .maxTokens, maxOutputTokensCap: 100, bodyPatch: ["a": 1]),
            PolicyRule(wire: .chatCompletions, model: "m", tokenLimitKey: .maxCompletionTokens),
        ]
        let policy = PolicyResolver.resolve(wire: .chatCompletions, provider: .groq, model: "m", rules: rules)
        #expect(policy.tokenLimitKey == .maxCompletionTokens)
        #expect(policy.maxOutputTokensCap == 100)
        #expect(policy.bodyPatch == ["a": 1])
    }

    @Test func overrideFileBeatsBundledRules() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appending(path: "model-policies.override.json")
        try Data("""
            {"schemaVersion":1,"rules":[
              {"wire":"anthropicMessages","model":"claude-haiku-5-5*","bodyPatch":{"thinking":null},"maxOutputTokensCap":5},
              {"wire":"anthropicMessages","model":"my-model","bodyPatch":{"custom":true}}
            ]}
            """.utf8).write(to: url)

        let catalog = try ModelCatalog.bundled(overrideURL: url)
        let haiku = catalog.policy(for: try #require(catalog.makeAccount(kind: .anthropic)))
        #expect(haiku.maxOutputTokensCap == 5)
        #expect(haiku.bodyPatch == ["thinking": .null])

        let custom = catalog.policy(for: try #require(catalog.makeAccount(kind: .anthropic, model: "my-model")))
        #expect(custom.bodyPatch == ["custom": true])
        #expect(custom.headers["anthropic-version"] == "2026-10-21")
    }

    @Test func missingOverrideFileIsFine() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        #expect(try ModelCatalog.bundled(overrideURL: url).rules.count == Make.catalog.rules.count)
    }

    @Test func malformedOverrideFileThrows() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try Data("{".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: (any Error).self) { try ModelCatalog.bundled(overrideURL: url) }
    }

    @Test func defaultModelsMatchTheDesign() {
        let defaults = Dictionary(uniqueKeysWithValues: Make.catalog.providers.map { ($0.kind, $0.defaultModel) })
        #expect(defaults[.anthropic] == "claude-haiku-5-5")
        #expect(defaults[.openai] == "gpt-6-luna")
        #expect(defaults[.gemini] == "gemini-3.5-flash-lite")
        #expect(defaults[.groq] == "openai/gpt-oss-20b")
        #expect(defaults[.mistral] == "mistral-small-2603")
        #expect(defaults[.deepseek] == "deepseek-flash")
        #expect(defaults[.xai] == "grok-4.20-0309-non-reasoning")
        #expect(defaults[.openrouter] ?? nil == nil)
        #expect(defaults[.ollama] ?? nil == nil)
        #expect(Make.catalog.makeAccount(kind: .openrouter) == nil)
    }

    @Test func everyProviderKindIsInTheCatalog() {
        for kind in ProviderKind.allCases { #expect(Make.catalog.provider(kind) != nil) }
    }

    @Test func wireFamiliesMatchTheDesign() {
        #expect(Make.catalog.provider(.xai)?.wire == .openAIResponses)
        #expect(Make.catalog.provider(.openrouter)?.wire == .chatCompletions)
    }

    @Test func noBundledRuleCarriesASamplingParameter() throws {
        let text = String(decoding: try JSONEncoder().encode(Make.catalog.rules), as: UTF8.self)
        for name in ["temperature", "top_p", "top_k"] { #expect(!text.contains(name)) }
    }
}

@Suite struct JSONValueTests {
    @Test func roundTripsAndKeepsIntegersIntegers() throws {
        let json = #"{"a":1,"b":1.5,"c":true,"d":null,"e":"x","f":[1,{"g":2}]}"#
        let value = try JSONValue.parse(Data(json.utf8))
        #expect(value["a"] == 1)
        #expect(value["b"] == .double(1.5))
        #expect(String(decoding: try value.encoded(), as: UTF8.self) == json)
    }

    @Test func mergeIsDeepAndNullDeletes() {
        let base: JSONValue = ["keep": 1, "gone": 2, "nested": ["a": 1, "b": 2], "replace": ["x": 1]]
        let patch: JSONValue = ["gone": .null, "nested": ["b": .null, "c": 3], "replace": 9, "new": ["d": .null, "e": 1]]
        #expect(base.merging(patch) == ["keep": 1, "nested": ["a": 1, "c": 3], "replace": 9, "new": ["e": 1]])
    }

    @Test func emptyPatchChangesNothing() {
        let base: JSONValue = ["a": 1]
        #expect(base.merging([:]) == base)
    }
}
