/// Closed on purpose: there is no case that could carry user text or a key.
public enum LogField: Hashable, Sendable {
    case provider(ProviderKind)
    case model(String)
    case status(Int)
    case attempt(Int)
    case tokens(Int)
}

public protocol LogSink: Sendable {
    func write(_ message: StaticString, _ fields: [LogField])
}

/// Accepts only a `StaticString` plus `LogField`s, so user text cannot be interpolated in.
public struct Log: Sendable {
    private let sink: (any LogSink)?

    public init(sink: (any LogSink)?) { self.sink = sink }

    public static let off = Log(sink: nil)

    public func callAsFunction(_ message: StaticString, _ fields: LogField...) {
        sink?.write(message, fields)
    }
}
