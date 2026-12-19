import Foundation

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = Self.makeSession()) {
        self.session = session
    }

    /// Ephemeral, so no request or response text reaches a disk cache. The engine owns the
    /// timeouts; this one only has to be longer than the engine's total.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<UInt8, any Error>) {
        // URLSession holds back the first 512 bytes of a response with no declared type to sniff
        // it. SSE responses declare `text/event-stream`, so they stream from the first byte.
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }

        let (stream, continuation) = AsyncThrowingStream.makeStream(of: UInt8.self)
        let pump = Task {
            do {
                for try await byte in bytes { continuation.yield(byte) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        // Reaches here when the consumer's task is cancelled, which cancels the URLSession task.
        continuation.onTermination = { _ in pump.cancel() }
        return (response, stream)
    }
}
