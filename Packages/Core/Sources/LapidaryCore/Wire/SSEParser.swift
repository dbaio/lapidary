public struct SSEEvent: Hashable, Sendable {
    public var event: String?, data: String, id: String?

    public init(event: String? = nil, data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// A push parser over bytes. `AsyncBytes.lines` must not be used here: it drops the blank lines
/// that delimit events. Bytes are buffered per line and decoded as UTF-8 only once the line is
/// complete, so a multibyte character split across chunks is safe.
public struct SSEParser: Sendable {
    public static let maxLineBytes = 4 * 1024 * 1024

    /// True once a line went over the cap and was dropped.
    public private(set) var overflowed = false

    private var line: [UInt8] = []
    private var lineTooLong = false
    private var skipLineFeed = false      // a chunk may split \r\n between the two bytes
    private var atStreamStart = true
    private var eventName: String?
    private var dataLines: [String] = []
    private var lastID: String?

    public init() {}

    public mutating func feed(_ bytes: some Sequence<UInt8>) -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in bytes {
            if skipLineFeed {
                skipLineFeed = false
                if byte == Byte.lineFeed { continue }
            }
            switch byte {
            case Byte.lineFeed:
                endLine(into: &events)
            case Byte.carriageReturn:
                endLine(into: &events)
                skipLineFeed = true
            default:
                if line.count < Self.maxLineBytes {
                    line.append(byte)
                } else {
                    lineTooLong = true
                    overflowed = true
                }
            }
        }
        return events
    }

    /// Flushes an unterminated line and event. Servers do close without the final blank line.
    public mutating func finish() -> [SSEEvent] {
        var events: [SSEEvent] = []
        if !line.isEmpty || lineTooLong { endLine(into: &events) }
        dispatch(into: &events)
        return events
    }

    private mutating func endLine(into events: inout [SSEEvent]) {
        defer {
            line.removeAll(keepingCapacity: true)
            lineTooLong = false
        }
        if atStreamStart {
            atStreamStart = false
            if line.starts(with: Byte.orderMark) { line.removeFirst(Byte.orderMark.count) }
        }
        if lineTooLong { return }
        if line.isEmpty {
            dispatch(into: &events)
            return
        }
        if line[0] == Byte.colon { return }   // comment, e.g. `: keep-alive`

        let colon = line.firstIndex(of: Byte.colon)
        let field = String(decoding: line[..<(colon ?? line.endIndex)], as: UTF8.self)
        var valueStart = colon.map { $0 + 1 } ?? line.endIndex
        if valueStart < line.endIndex, line[valueStart] == Byte.space { valueStart += 1 }
        let value = String(decoding: line[valueStart...], as: UTF8.self)

        switch field {
        case "data": dataLines.append(value)
        case "event": eventName = value
        case "id": if !value.utf8.contains(0) { lastID = value }
        default: break
        }
    }

    private mutating func dispatch(into events: inout [SSEEvent]) {
        let data = dataLines.joined(separator: "\n")
        if !data.isEmpty {
            events.append(SSEEvent(event: eventName, data: data, id: lastID))
        }
        dataLines.removeAll(keepingCapacity: true)
        eventName = nil
    }

    private enum Byte {
        static let lineFeed: UInt8 = 0x0A
        static let carriageReturn: UInt8 = 0x0D
        static let colon: UInt8 = 0x3A
        static let space: UInt8 = 0x20
        static let orderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
    }
}
