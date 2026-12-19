import Foundation
import Testing
@testable import LapidaryCore

@Suite struct SSEParserTests {
    private func parse(_ text: String) -> [SSEEvent] {
        parse(Array(text.utf8))
    }

    private func parse(_ bytes: [UInt8], chunkSize: Int? = nil) -> [SSEEvent] {
        var parser = SSEParser()
        var events: [SSEEvent] = []
        var offset = 0
        let size = chunkSize ?? max(1, bytes.count)
        while offset < bytes.count {
            events += parser.feed(bytes[offset..<min(offset + size, bytes.count)])
            offset += size
        }
        return events + parser.finish()
    }

    @Test(arguments: try Fixture.allStreams())
    func chunkingInvariance(fixture: String) throws {
        let bytes = Array(try Fixture.data(fixture))
        let whole = parse(bytes)
        #expect(!whole.isEmpty)
        #expect(parse(bytes, chunkSize: 1) == whole)
        #expect(parse(bytes, chunkSize: 7) == whole)
    }

    @Test(arguments: try Fixture.allStreams())
    func chunkingInvarianceSurvivesCRLF(fixture: String) throws {
        let text = try Fixture.text(fixture).replacingOccurrences(of: "\n", with: "\r\n")
        let bytes = Array(text.utf8)
        let whole = parse(bytes)
        #expect(whole == parse(Array(try Fixture.data(fixture))))
        #expect(parse(bytes, chunkSize: 1) == whole)
        #expect(parse(bytes, chunkSize: 7) == whole)
    }

    @Test func multibyteCharacterSplitAcrossChunks() {
        var parser = SSEParser()
        let bytes = Array("data: ☕é\n\n".utf8)
        var events: [SSEEvent] = []
        for byte in bytes { events += parser.feed([byte]) }
        #expect(events == [SSEEvent(data: "☕é")])
    }

    @Test func lineEndings() {
        let expected = [SSEEvent(data: "a"), SSEEvent(data: "b")]
        #expect(parse("data: a\n\ndata: b\n\n") == expected)
        #expect(parse("data: a\r\n\r\ndata: b\r\n\r\n") == expected)
        #expect(parse("data: a\r\rdata: b\r\r") == expected)
    }

    @Test func crlfSplitBetweenChunksIsOneLineEnd() {
        var parser = SSEParser()
        var events = parser.feed(Array("data: a\r".utf8))
        events += parser.feed(Array("\n\r".utf8))
        events += parser.feed(Array("\ndata: b\n\n".utf8))
        #expect(events == [SSEEvent(data: "a"), SSEEvent(data: "b")])
    }

    @Test func commentsAreIgnored() {
        #expect(parse(": keep-alive\n\ndata: a\n: mid-event comment\n\n") == [SSEEvent(data: "a")])
        #expect(parse(":\n\n").isEmpty)
    }

    @Test func multilineDataJoinsWithNewlines() {
        #expect(parse("data: a\ndata: b\ndata:\ndata: c\n\n") == [SSEEvent(data: "a\nb\n\nc")])
    }

    @Test func onlyOneLeadingSpaceIsRemoved() {
        #expect(parse("data:  two\n\ndata:none\n\n") == [SSEEvent(data: " two"), SSEEvent(data: "none")])
    }

    @Test func eventNameAppliesToOneEvent() {
        #expect(parse("event: first\ndata: a\n\ndata: b\n\n") == [
            SSEEvent(event: "first", data: "a"),
            SSEEvent(event: nil, data: "b"),
        ])
    }

    @Test func eventWithoutDataIsNotDispatched() {
        #expect(parse("event: nothing\n\ndata: a\n\n") == [SSEEvent(data: "a")])
        #expect(parse("data:\n\n").isEmpty)
    }

    @Test func lastEventIDPersistsAndRejectsNUL() {
        #expect(parse("id: 1\ndata: a\n\ndata: b\n\nid: 2\u{0}\ndata: c\n\n") == [
            SSEEvent(data: "a", id: "1"),
            SSEEvent(data: "b", id: "1"),
            SSEEvent(data: "c", id: "1"),
        ])
    }

    @Test func unknownFieldsAndLinesWithoutColonAreIgnored() {
        #expect(parse("retry: 100\nfoo: bar\ndata\nbaz\ndata: a\n\n") == [SSEEvent(data: "\na")])
    }

    @Test func byteOrderMarkIsDroppedOnlyAtTheStart() {
        #expect(parse(Array([0xEF, 0xBB, 0xBF]) + Array("data: a\n\n".utf8)) == [SSEEvent(data: "a")])
        #expect(parse(Array([0xEF, 0xBB, 0xBF]) + Array("data: a\n\n".utf8), chunkSize: 1) == [SSEEvent(data: "a")])
        #expect(parse(Array("data: \u{FEFF}a\n\n".utf8)) == [SSEEvent(data: "\u{FEFF}a")])
    }

    @Test func finishFlushesAnUnterminatedEvent() {
        var parser = SSEParser()
        #expect(parser.feed(Array("data: a\n\ndata: [DONE]".utf8)) == [SSEEvent(data: "a")])
        #expect(parser.finish() == [SSEEvent(data: "[DONE]")])
    }

    @Test func invalidUTF8IsReplacedNotFatal() {
        let events = parse(Array("data: a".utf8) + [0xFF, 0xFE] + Array("\n\n".utf8))
        #expect(events == [SSEEvent(data: "a\u{FFFD}\u{FFFD}")])
    }

    @Test func overlongLineIsDroppedAndFlagged() {
        var parser = SSEParser()
        let long = [UInt8](repeating: 0x61, count: SSEParser.maxLineBytes + 10)
        var events = parser.feed(Array("data: ".utf8) + long + Array("\n".utf8))
        events += parser.feed(Array("data: after\n\n".utf8))
        #expect(events == [SSEEvent(data: "after")])
        #expect(parser.overflowed)
    }

    @Test func lineAtTheCapIsKept() {
        var parser = SSEParser()
        let value = [UInt8](repeating: 0x61, count: SSEParser.maxLineBytes - 6)
        let events = parser.feed(Array("data: ".utf8) + value + Array("\n\n".utf8))
        #expect(events.first?.data.utf8.count == value.count)
        #expect(!parser.overflowed)
    }

    @Test func randomBytesNeverCrash() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var parser = SSEParser()
            let length = Int.random(in: 0..<4096, using: &generator)
            let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &generator) }
            var offset = 0
            while offset < bytes.count {
                let size = Int.random(in: 1...64, using: &generator)
                _ = parser.feed(bytes[offset..<min(offset + size, bytes.count)])
                offset += size
            }
            _ = parser.finish()
        }
    }

    @Test func randomBytesBiasedTowardSyntaxNeverCrash() {
        let alphabet = Array("data: event:id:\r\n\n::\u{FEFF}☕\0".utf8) + [0xFF, 0xC0]
        for _ in 0..<200 {
            var parser = SSEParser()
            _ = parser.feed((0..<2048).map { _ in alphabet.randomElement() ?? 0 })
            _ = parser.finish()
        }
    }
}
