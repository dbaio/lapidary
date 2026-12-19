import Foundation

public enum LapidaryError: Error, Hashable, Sendable {
    case missingAPIKey, network(URLError.Code), timeout, cancelled
    case rateLimited(retryAfter: Duration?, quotaExhausted: Bool), overloaded(retryAfter: Duration?)
    case http(status: Int, code: String?, message: String?), modelNotFound(String)
    case unsupportedParameter(String?), refused(String?), contentFiltered, emptyOutput
    case malformedStream(String)

    public var isTransient: Bool {
        switch self {
        case .network, .timeout, .overloaded: true
        case .rateLimited(_, let quotaExhausted): !quotaExhausted
        case .http(let status, _, _): status == 408 || (500...599).contains(status)
        default: false
        }
    }

    /// The provider's own wait hint, if it gave one.
    public var retryAfter: Duration? {
        switch self {
        case .rateLimited(let retryAfter, _), .overloaded(let retryAfter): retryAfter
        default: nil
        }
    }

    /// Provider messages stay verbatim: the override file is the fix, so people must see them.
    public var userMessage: String {
        switch self {
        case .missingAPIKey: "No API key is set for this provider."
        case .network(let code): "Network error (\(code.rawValue))."
        case .timeout: "The provider stopped responding."
        case .cancelled: "Cancelled."
        case .rateLimited(_, quotaExhausted: true): "Quota or spend limit reached."
        case .rateLimited: "Rate limited by the provider."
        case .overloaded: "The provider is overloaded."
        case .http(let status, let code, let message):
            "HTTP \(status)" + (code.map { " \($0)" } ?? "") + (message.map { ": \($0)" } ?? "")
        case .modelNotFound(let message): "Model not found: \(message)"
        case .unsupportedParameter(let detail): "Unsupported parameter: \(detail ?? "unknown")"
        case .refused(let detail): "The model refused" + (detail.map { ": \($0)" } ?? ".")
        case .contentFiltered: "The provider's content filter blocked the output."
        case .emptyOutput: "The model returned no text."
        case .malformedStream(let detail): "Malformed stream: \(detail)"
        }
    }
}
