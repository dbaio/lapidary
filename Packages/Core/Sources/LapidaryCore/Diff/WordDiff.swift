public struct WordDiff: Hashable, Sendable {
    public enum Segment: Hashable, Sendable {
        case same(String), removed(String), added(String)
    }

    public static let maxTokens = 4000

    public var segments: [Segment], changeRatio: Double

    /// Each stretch of removals and additions between unchanged text counts once, so "vc" becoming
    /// "você" is one change, not two.
    public var changeCount: Int {
        var count = 0
        var inChange = false
        for segment in segments {
            if case .same = segment {
                inChange = false
            } else if !inChange {
                count += 1
                inChange = true
            }
        }
        return count
    }

    /// Nil above 4000 tokens. A `changeRatio` of 0 means no changes.
    public static func compute(old: String, new: String) -> WordDiff? {
        let oldTokens = tokenize(old), newTokens = tokenize(new)
        guard oldTokens.count <= maxTokens, newTokens.count <= maxTokens else { return nil }

        var removed = Set<Int>(), inserted = Set<Int>()
        for change in newTokens.difference(from: oldTokens) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }

        var segments: [Segment] = []
        var oldIndex = 0, newIndex = 0
        while oldIndex < oldTokens.count || newIndex < newTokens.count {
            if removed.contains(oldIndex) {
                append(.removed(oldTokens[oldIndex]), to: &segments)
                oldIndex += 1
            } else if inserted.contains(newIndex) {
                append(.added(newTokens[newIndex]), to: &segments)
                newIndex += 1
            } else {
                append(.same(oldTokens[oldIndex]), to: &segments)
                oldIndex += 1
                newIndex += 1
            }
        }

        let total = oldTokens.count + newTokens.count
        let ratio = total == 0 ? 0 : Double(removed.count + inserted.count) / Double(total)
        return WordDiff(segments: segments, changeRatio: ratio)
    }

    /// Word runs, whitespace runs and single punctuation.
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var run = ""
        var runKind: Kind?

        for character in text {
            let kind = Kind(character)
            if kind != runKind || kind == .other {
                if !run.isEmpty { tokens.append(run) }
                run = ""
            }
            run.append(character)
            runKind = kind
        }
        if !run.isEmpty { tokens.append(run) }
        return tokens
    }

    private enum Kind {
        case word, space, other

        init(_ character: Character) {
            if character.isWhitespace { self = .space }
            else if character.isLetter || character.isNumber || character == "_" { self = .word }
            else { self = .other }
        }
    }

    private static func append(_ segment: Segment, to segments: inout [Segment]) {
        switch (segments.last, segment) {
        case (.same(let last), .same(let next)): segments[segments.count - 1] = .same(last + next)
        case (.removed(let last), .removed(let next)): segments[segments.count - 1] = .removed(last + next)
        case (.added(let last), .added(let next)): segments[segments.count - 1] = .added(last + next)
        default: segments.append(segment)
        }
    }
}
