import Foundation

/// Asks a provider which models this key can use. The picker offers them next to the bundled
/// suggestions, so a model released after this build can still be chosen.
public struct ModelLister: Sendable {
    private let transport: any HTTPTransport
    private let catalog: ModelCatalog

    public init(transport: any HTTPTransport, catalog: ModelCatalog) {
        self.transport = transport
        self.catalog = catalog
    }

    /// Model IDs usable for text, sorted. Throws `LapidaryError`.
    public func models(for account: ProviderAccount, key: Secret?) async throws -> [String] {
        let (response, bytes) = try await transport.send(try request(for: account, key: key))
        var body = Data()
        for try await byte in bytes { body.append(byte) }

        guard response.statusCode == 200 else {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, field in
                if let name = field.key as? String, let value = field.value as? String {
                    result[name.lowercased()] = value
                }
            }
            throw wireAdapter(for: account.wire).mapError(status: response.statusCode, headers: headers, body: body)
        }
        guard let json = try? JSONValue.parse(body) else {
            throw LapidaryError.malformedStream("invalid JSON in the model list")
        }
        return Self.modelIDs(in: json).filter(Self.isTextModel).sorted()
    }

    private func request(for account: ProviderAccount, key: Secret?) throws -> URLRequest {
        let defaults = catalog.provider(account.kind)
        var request: URLRequest
        switch account.wire {
        case .anthropicMessages:
            request = URLRequest(url: account.baseURL.appending(path: "v1/models").appending(queryItems: [
                URLQueryItem(name: "limit", value: "100"),
            ]))
        case .openAIResponses:
            request = URLRequest(url: account.baseURL.appending(path: "v1/models"))
        case .geminiInteractions:
            request = URLRequest(url: account.baseURL.appending(path: "v1beta/models").appending(queryItems: [
                URLQueryItem(name: "pageSize", value: "200"),
            ]))
        case .chatCompletions:
            request = URLRequest(url: account.baseURL.appending(path: "models"))
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in defaults?.headers ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
        if let workspaceID = account.workspaceID {
            request.setValue(workspaceID, forHTTPHeaderField: "anthropic-workspace-id")
        }

        switch defaults?.auth ?? .bearer {
        case .none:
            break
        case .googApiKey:
            guard let key else { throw LapidaryError.missingAPIKey }
            request.setValue(key.reveal(), forHTTPHeaderField: "x-goog-api-key")
        case .bearer:
            guard let key else { throw LapidaryError.missingAPIKey }
            request.setValue("Bearer \(key.reveal())", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// `data[].id` everywhere except Gemini, which has `models[].name` prefixed with `models/`.
    private static func modelIDs(in json: JSONValue) -> [String] {
        if case .array(let entries)? = json["data"] {
            return entries.compactMap { $0["id"]?.stringValue }
        }
        if case .array(let entries)? = json["models"] {
            return entries.compactMap { entry in
                entry["name"]?.stringValue.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            }
        }
        return []
    }

    /// OpenAI and Gemini list everything on one endpoint, and the rest cannot rewrite text.
    private static func isTextModel(_ id: String) -> Bool {
        let excluded = [
            "embedding", "whisper", "tts", "transcribe", "dall-e", "image", "imagen", "veo", "sora",
            "audio", "realtime", "moderation", "rerank", "ocr",
        ]
        let lowercased = id.lowercased()
        return !excluded.contains(where: lowercased.contains)
    }
}
