import Foundation
import Testing
@testable import LapidaryCore

/// Expected request JSON, compared in canonical form.
@Suite struct WireRequestTests {
    private let prompt = BuiltPrompt(system: "SYSTEM", user: "USER", nonce: Nonce(rawValue: "0a1b2c3d")!)
    private let key = Secret("sk-test")

    private func request(_ kind: ProviderKind, model: String? = nil, maxOutputTokens: Int = 1024,
                         edit: (inout ProviderAccount) -> Void = { _ in }) throws -> (URLRequest, String) {
        var account = try #require(Make.catalog.makeAccount(kind: kind, model: model))
        edit(&account)
        let policy = Make.catalog.policy(for: account)
        let request = try wireAdapter(for: account.wire).makeRequest(
            prompt, account: account, policy: policy, key: key, maxOutputTokens: maxOutputTokens
        )
        return (request, try canonical(try #require(request.httpBody)))
    }

    private func canonical(_ data: Data) throws -> String {
        String(decoding: try JSONValue.parse(data).encoded(), as: UTF8.self)
    }

    private func expected(_ json: String) throws -> String {
        try canonical(Data(json.utf8))
    }

    // MARK: Anthropic

    @Test func anthropicHaiku55() throws {
        let (request, body) = try request(.anthropic)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-workspace-id") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        #expect(body == (try expected("""
            {"model":"claude-haiku-5-5","system":"SYSTEM","max_tokens":1024,"stream":true,
             "messages":[{"role":"user","content":"USER"}],
             "thinking":{"type":"disabled"},"output_config":{"effort":"low"}}
            """)))
    }

    @Test func anthropicSonnet55() throws {
        let (request, body) = try request(.anthropic, model: "claude-sonnet-5-5")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(body == (try expected("""
            {"model":"claude-sonnet-5-5","system":"SYSTEM","max_tokens":1024,"stream":true,
             "messages":[{"role":"user","content":"USER"}],
             "thinking":{"type":"between_tools"},"output_config":{"effort":"low"},"fallbacks":"default"}
            """)))
    }

    @Test(arguments: ["claude-opus-5-5", "claude-fable-5-1"])
    func anthropicNoThinkingKey(model: String) throws {
        let (request, body) = try request(.anthropic, model: model)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(body == (try expected("""
            {"model":"\(model)","system":"SYSTEM","max_tokens":1024,"stream":true,
             "messages":[{"role":"user","content":"USER"}],
             "output_config":{"effort":"low"},"fallbacks":"default"}
            """)))
    }

    @Test func anthropicHaiku45HasNoThinkingAndNoEffort() throws {
        let (request, body) = try request(.anthropic, model: "claude-haiku-4-5-20251001")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        #expect(body == (try expected("""
            {"model":"claude-haiku-4-5-20251001","system":"SYSTEM","max_tokens":1024,"stream":true,
             "messages":[{"role":"user","content":"USER"}]}
            """)))
    }

    @Test func anthropicWorkspaceHeader() throws {
        let (request, _) = try request(.anthropic) { $0.workspaceID = "wrkspc_1" }
        #expect(request.value(forHTTPHeaderField: "anthropic-workspace-id") == "wrkspc_1")
    }

    // MARK: OpenAI Responses

    @Test func openAI() throws {
        let (request, body) = try request(.openai)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(body == (try expected("""
            {"model":"gpt-6-luna","instructions":"SYSTEM","input":"USER","max_output_tokens":1024,
             "reasoning":{"effort":"none"},"store":false,"stream":true}
            """)))
    }

    @Test func xAIUsesTheNonReasoningModelWithNoPatch() throws {
        let (request, body) = try request(.xai)
        #expect(request.url?.absoluteString == "https://api.x.ai/v1/responses")
        #expect(body == (try expected("""
            {"model":"grok-4.20-0309-non-reasoning","instructions":"SYSTEM","input":"USER",
             "max_output_tokens":1024,"store":false,"stream":true}
            """)))
    }

    // MARK: Gemini

    @Test func gemini() throws {
        let (request, body) = try request(.gemini)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(body == (try expected("""
            {"model":"gemini-3.5-flash-lite","system_instruction":"SYSTEM","input":"USER",
             "generation_config":{"max_output_tokens":1024,"thinking_level":"minimal"},
             "stream":true,"store":false}
            """)))
    }

    @Test(arguments: ["gemini-4-argon", "gemini-3.8-flash", "gemini-3.1-pro-preview", "gemini-3-pro-preview", "gemini-2.5-flash"])
    func geminiModelsWithoutMinimalUseLow(model: String) throws {
        let (_, body) = try request(.gemini, model: model)
        #expect(body.contains(#""thinking_level":"low""#))
    }

    // MARK: Chat Completions

    @Test func groq() throws {
        let (request, body) = try request(.groq)
        #expect(request.url?.absoluteString == "https://api.groq.com/openai/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(body == (try expected("""
            {"model":"openai/gpt-oss-20b","stream":true,"max_tokens":1024,"include_reasoning":false,
             "messages":[{"role":"system","content":"SYSTEM"},{"role":"user","content":"USER"}]}
            """)))
    }

    @Test func mistralUsesMaxTokens() throws {
        let (_, body) = try request(.mistral)
        #expect(body == (try expected("""
            {"model":"mistral-small-2603","stream":true,"max_tokens":1024,"reasoning_effort":"none",
             "messages":[{"role":"system","content":"SYSTEM"},{"role":"user","content":"USER"}]}
            """)))
    }

    @Test func deepSeekDisablesThinking() throws {
        let (request, body) = try request(.deepseek)
        #expect(request.url?.absoluteString == "https://api.deepseek.com/chat/completions")
        #expect(body == (try expected("""
            {"model":"deepseek-flash","stream":true,"max_tokens":1024,"thinking":{"type":"disabled"},
             "messages":[{"role":"system","content":"SYSTEM"},{"role":"user","content":"USER"}]}
            """)))
    }

    @Test func ollamaMatchesAnyModelName() throws {
        let (_, body) = try request(.ollama, model: "llama9:latest")
        #expect(body.contains(#""reasoning_effort":"none""#))
    }

    @Test func openRouterHasNoPatch() throws {
        let (_, body) = try request(.openrouter, model: "acme/m1")
        #expect(body == (try expected("""
            {"model":"acme/m1","stream":true,"max_tokens":1024,
             "messages":[{"role":"system","content":"SYSTEM"},{"role":"user","content":"USER"}]}
            """)))
    }

    @Test func chatOnOpenAIUsesMaxCompletionTokens() throws {
        let (_, body) = try request(.custom, model: "gpt-6-luna")
        #expect(body.contains(#""max_completion_tokens":1024"#))
        #expect(!body.contains(#""max_tokens""#))
    }

    @Test func noKeyMeansNoAuthorizationHeaderOnChat() throws {
        let account = try #require(Make.catalog.makeAccount(kind: .ollama, model: "llama9"))
        let request = try ChatCompletions().makeRequest(
            prompt, account: account, policy: Make.catalog.policy(for: account), key: nil, maxOutputTokens: 1024
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test(arguments: [WireFamily.anthropicMessages, .openAIResponses, .geminiInteractions])
    func hostedWiresRequireAKey(family: WireFamily) throws {
        let account = try #require(Make.catalog.providers.first { $0.wire == family }).kind
        let resolved = try #require(Make.catalog.makeAccount(kind: account))
        #expect(throws: LapidaryError.missingAPIKey) {
            try wireAdapter(for: family).makeRequest(
                prompt, account: resolved, policy: Make.catalog.policy(for: resolved), key: nil, maxOutputTokens: 1024
            )
        }
    }

    @Test func patchNullDeletesKeys() throws {
        let account = Make.account()
        let policy = ModelPolicy(tokenLimitKey: .maxTokens, maxOutputTokensCap: 1024, bodyPatch: ["system": .null, "extra": ["a": 1]])
        let request = try AnthropicMessages().makeRequest(prompt, account: account, policy: policy, key: key, maxOutputTokens: 10)
        let body = try JSONValue.parse(try #require(request.httpBody))
        #expect(body["system"] == nil)
        #expect(body["extra"]?["a"] == 1)
    }

    @Test func policyHeaderCannotReplaceAuthentication() throws {
        let account = Make.account()
        let policy = ModelPolicy(tokenLimitKey: .maxTokens, maxOutputTokensCap: 1024, headers: ["Authorization": "Bearer stolen"])
        let request = try AnthropicMessages().makeRequest(prompt, account: account, policy: policy, key: key, maxOutputTokens: 10)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    }

    /// Sampling parameters are a 400 or ignored on every current model, so none may go out.
    @Test(arguments: ProviderKind.allCases)
    func noSamplingParameterEverLeaves(kind: ProviderKind) throws {
        let models = ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-1", "gpt-6-luna",
                      "gemini-3.5-flash-lite", "grok-4", "deepseek-flash", "mistral-small-2603", "openai/gpt-oss-20b"]
        for model in models {
            let (_, body) = try request(kind, model: model)
            for name in ["temperature", "top_p", "top_k"] { #expect(!body.contains(name)) }
        }
    }
}
