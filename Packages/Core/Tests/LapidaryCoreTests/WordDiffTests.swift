import Testing
@testable import LapidaryCore

@Suite struct WordDiffTests {
    @Test func tokensAreWordsWhitespaceAndSinglePunctuation() {
        #expect(WordDiff.tokenize("Hello,  wörld!\n") == ["Hello", ",", "  ", "wörld", "!", "\n"])
        #expect(WordDiff.tokenize("a...b") == ["a", ".", ".", ".", "b"])
        #expect(WordDiff.tokenize("") == [])
    }

    @Test func identicalTextHasNoChanges() throws {
        let diff = try #require(WordDiff.compute(old: "Same text.", new: "Same text."))
        #expect(diff.changeRatio == 0)
        #expect(diff.segments == [.same("Same text.")])
    }

    @Test func bothEmptyHasNoChanges() throws {
        let diff = try #require(WordDiff.compute(old: "", new: ""))
        #expect(diff.changeRatio == 0)
        #expect(diff.segments.isEmpty)
    }

    @Test func replacementMergesIntoSegments() throws {
        let diff = try #require(WordDiff.compute(old: "the quick fox", new: "the slow fox"))
        #expect(diff.segments == [.same("the "), .removed("quick"), .added("slow"), .same(" fox")])
        #expect(diff.changeRatio > 0)
    }

    @Test func insertionAndDeletionAtTheEdges() throws {
        #expect(try #require(WordDiff.compute(old: "", new: "new")).segments == [.added("new")])
        #expect(try #require(WordDiff.compute(old: "old", new: "")).segments == [.removed("old")])
        #expect(try #require(WordDiff.compute(old: "a", new: "a b")).segments == [.same("a"), .added(" b")])
    }

    @Test func adjacentChangesMerge() throws {
        let deletion = try #require(WordDiff.compute(old: "keep one two three end", new: "keep end"))
        #expect(deletion.segments == [.same("keep "), .removed("one two three "), .same("end")])

        let insertion = try #require(WordDiff.compute(old: "keep end", new: "keep one two three end"))
        #expect(insertion.segments == [.same("keep "), .added("one two three "), .same("end")])
    }

    @Test func nothingInCommonIsAFullChange() throws {
        #expect(try #require(WordDiff.compute(old: "one", new: "two")).changeRatio == 1)
    }

    @Test func whitespaceIsAToken() throws {
        let diff = try #require(WordDiff.compute(old: "one two", new: "three four"))
        #expect(diff.segments == [.removed("one"), .added("three"), .same(" "), .removed("two"), .added("four")])
    }

    @Test func segmentsRebuildBothSides() throws {
        let old = "Teh quick brown fox, jumped over.\nThe lazy dog!"
        let new = "The quick red fox jumped over\nthe lazy dog."
        let diff = try #require(WordDiff.compute(old: old, new: new))

        var rebuiltOld = "", rebuiltNew = ""
        for segment in diff.segments {
            switch segment {
            case .same(let text):
                rebuiltOld += text
                rebuiltNew += text
            case .removed(let text): rebuiltOld += text
            case .added(let text): rebuiltNew += text
            }
        }
        #expect(rebuiltOld == old)
        #expect(rebuiltNew == new)
    }

    @Test func nilAbove4000Tokens() {
        let atLimit = String(repeating: "a ", count: 2000)        // 4000 tokens
        let overLimit = atLimit + "a"
        #expect(WordDiff.compute(old: atLimit, new: atLimit + "") != nil)
        #expect(WordDiff.compute(old: overLimit, new: "short") == nil)
        #expect(WordDiff.compute(old: "short", new: overLimit) == nil)
    }
}
