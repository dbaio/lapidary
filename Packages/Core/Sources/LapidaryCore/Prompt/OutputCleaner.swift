import Foundation

/// Strips echoed `<text_nonce>` tags and `<think>` blocks. It never strips a preamble.
public enum OutputCleaner {
    public static func clean(_ raw: String, nonce: Nonce) -> String {
        strip(raw, nonce: nonce)
    }

    /// For snapshots: also holds back a tag still arriving, so a card never flashes `<thi`.
    public static func cleanPartial(_ raw: String, nonce: Nonce) -> String {
        let text = strip(raw, nonce: nonce)
        let tags = ["<think>", "<text_\(nonce)>", "</text_\(nonce)>"]
        for length in stride(from: min(text.count, tags.map(\.count).max() ?? 0), to: 0, by: -1) {
            let tail = text.suffix(length)
            if tags.contains(where: { $0.hasPrefix(tail) }) { return String(text.dropLast(length)) }
        }
        return text
    }

    private static func strip(_ raw: String, nonce: Nonce) -> String {
        var text = raw
        var removed = false

        while let open = text.range(of: "<think>"),
              let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
            removed = true
        }

        // Only a block opening the output is reasoning. Later in the text it may be quoted prose.
        if text.drop(while: \.isWhitespace).hasPrefix("<think>") { return "" }

        for tag in ["<text_\(nonce)>", "</text_\(nonce)>"] where text.contains(tag) {
            text = text.replacingOccurrences(of: tag, with: "")
            removed = true
        }

        return removed ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
}
