import Testing
@testable import LapidaryCore

@Suite struct ResultGroupingTests {
    @Test func equalKeysShareTheFirstMembersPosition() {
        let keys: [String?] = ["a", "b", "a", "c", "a"]
        let groups = ResultGrouping.groups(keys)
        #expect(groups == [[0, 2, 4], [1], [3]])
    }

    @Test func nilNeverGroups() {
        let keys: [String?] = [nil, "a", nil, "a"]
        let groups = ResultGrouping.groups(keys)
        #expect(groups == [[0], [1, 3], [2]])
    }

    @Test func aLateEarlierMemberCollapsesUpward() {
        // The later card finished first, then the earlier one arrived with the same text: the row
        // moves up to the earlier position, and nothing above it moves.
        let before: [String?] = ["x", nil, "same", "same-later"]
        let after: [String?] = ["x", "same", "same", "same-later"]
        let groupsBefore = ResultGrouping.groups(before)
        let groupsAfter = ResultGrouping.groups(after)
        #expect(groupsBefore == [[0], [1], [2], [3]])
        #expect(groupsAfter == [[0], [1, 2], [3]])
    }

    @Test func keysIgnoreOuterWhitespaceButNotCase() {
        #expect(ResultGrouping.key(for: "  Hello there.\n") == "Hello there.")
        #expect(ResultGrouping.key(for: "hello") != ResultGrouping.key(for: "Hello"))
    }

    @Test func noKeysNoGroups() {
        let groups = ResultGrouping.groups([String?]())
        #expect(groups.isEmpty)
    }
}

@Suite struct ChangeCountTests {
    private func count(_ old: String, _ new: String) throws -> Int {
        try #require(WordDiff.compute(old: old, new: new)).changeCount
    }

    @Test func aReplacementIsOneChange() throws {
        #expect(try count("que vc pediu", "que você pediu") == 1)
    }

    @Test func separateEditsCountSeparately() throws {
        #expect(try count("oi vc pediu q", "Oi você pediu que") == 3)
    }

    @Test func identicalTextHasNone() throws {
        #expect(try count("Same text.", "Same text.") == 0)
    }

    @Test func aPureInsertionCounts() throws {
        #expect(try count("boiler", "boiler plate") == 1)
    }
}
