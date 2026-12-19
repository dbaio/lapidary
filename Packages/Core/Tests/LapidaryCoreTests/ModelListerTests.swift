import Foundation
import Testing
@testable import LapidaryCore

@Suite struct ModelListerTests {
    private func lister(_ reply: FakeReply) throws -> (ModelLister, FakeTransport) {
        let transport = FakeTransport([reply])
        return (ModelLister(transport: transport, catalog: try .bundled()), transport)
    }

    private func account(_ kind: ProviderKind) throws -> ProviderAccount {
        try #require(ModelCatalog.bundled().makeAccount(kind: kind, model: "any"))
    }

    @Test func anthropicListsDataIDsWithVersionAndBearer() async throws {
        let (lister, transport) = try lister(.sse(#"{"data":[{"id":"claude-b"},{"id":"claude-a"}],"has_more":false}"#))
        let models = try await lister.models(for: account(.anthropic), key: Secret("k"))

        #expect(models == ["claude-a", "claude-b"])
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    }

    @Test func geminiStripsThePrefixAndUsesItsHeader() async throws {
        let (lister, transport) = try lister(.sse(#"{"models":[{"name":"models/gemini-x"}]}"#))
        let models = try await lister.models(for: account(.gemini), key: Secret("k"))

        #expect(models == ["gemini-x"])
        #expect(transport.requests.first?.value(forHTTPHeaderField: "x-goog-api-key") == "k")
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func nonTextModelsAreDropped() async throws {
        let (lister, _) = try lister(.sse(#"{"data":[{"id":"gpt-x"},{"id":"text-embedding-3"},{"id":"whisper-1"}]}"#))
        let models = try await lister.models(for: account(.openai), key: Secret("k"))
        #expect(models == ["gpt-x"])
    }

    @Test func chatCompletionsListsUnderTheBaseURL() async throws {
        let (lister, transport) = try lister(.sse(#"{"data":[{"id":"m"}]}"#))
        _ = try await lister.models(for: account(.groq), key: Secret("k"))
        #expect(transport.requests.first?.url?.absoluteString == "https://api.groq.com/openai/v1/models")
    }

    @Test func localServersNeedNoKey() async throws {
        let (lister, transport) = try lister(.sse(#"{"data":[{"id":"llama"}]}"#))
        let models = try await lister.models(for: account(.ollama), key: nil)
        #expect(models == ["llama"])
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aMissingKeyFailsBeforeAnyRequest() async throws {
        let (lister, transport) = try lister(.sse("{}"))
        await #expect(throws: LapidaryError.missingAPIKey) {
            _ = try await lister.models(for: account(.anthropic), key: nil)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func providerErrorsComeThroughMapped() async throws {
        let body = #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
        let (lister, _) = try lister(.status(401, body: body))
        await #expect(throws: LapidaryError.http(status: 401, code: "authentication_error", message: "invalid x-api-key")) {
            _ = try await lister.models(for: account(.anthropic), key: Secret("k"))
        }
    }

    @Test func everyProviderWithModelsSuggestsExactlyOne() throws {
        for provider in try ModelCatalog.bundled().providers {
            guard let models = provider.models else { continue }
            #expect(models.filter { $0.suggested == true }.count == 1, "\(provider.kind)")
            #expect(models.contains { $0.id == provider.defaultModel }, "\(provider.kind)")
        }
    }

    @Test func typicalRunCostMatchesThePriceSheet() {
        let haiku = ModelSuggestion(id: "m", name: "m", note: "", inputPrice: 0.10, outputPrice: 0.50)
        #expect(abs((haiku.costOfTypicalRun ?? 0) - 0.00105) < 0.000001)
        #expect(ModelSuggestion(id: "m", name: "m", note: "").costOfTypicalRun == nil)
    }
}
