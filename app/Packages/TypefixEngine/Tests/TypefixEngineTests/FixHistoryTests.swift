import XCTest
@testable import TypefixEngine

final class FixHistoryTests: XCTestCase {
    private func history(_ original: String, _ fixed: String, at location: Int, in field: String = "a") -> FixHistory<String> {
        var h = FixHistory<String>()
        h.add(id: "1", original: original, fixed: fixed, automatic: true, field: field, location: location)
        return h
    }

    func testNewestFirstAndCapped() {
        var h = FixHistory<String>()
        for i in 0..<(FixHistory<String>.limit + 5) {
            h.add(id: "\(i)", original: "x\(i)", fixed: "y\(i)", automatic: true, field: "a", location: i)
        }
        XCTAssertEqual(h.records.count, FixHistory<String>.limit)
        XCTAssertEqual(h.records.first?.id, "\(FixHistory<String>.limit + 4)")
    }

    func testLatestUndoableStaysInItsFieldAndSkipsUndone() {
        var h = FixHistory<String>()
        h.add(id: "old", original: "teh", fixed: "the", automatic: true, field: "a", location: 0)
        h.add(id: "new", original: "wich", fixed: "which", automatic: true, field: "a", location: 10)
        h.add(id: "other", original: "adn", fixed: "and", automatic: true, field: "b", location: 0)
        XCTAssertEqual(h.latestUndoable(in: "a")?.id, "new")
        h.setState(.undone, of: "new")
        XCTAssertEqual(h.latestUndoable(in: "a")?.id, "old")
        h.setState(.gone, of: "old")
        XCTAssertNil(h.latestUndoable(in: "a"))
        XCTAssertEqual(h.latestUndoable(in: "b")?.id, "other")
    }

    func testEditsMoveTheFixOnlyInItsOwnField() {
        var h = history("teh", "the", at: 10)
        h.textChanged(in: "a", caret: 5, delta: 3)          // typed three characters before it
        XCTAssertEqual(h.records[0].location, 13)
        h.textChanged(in: "a", caret: 2, delta: -2)         // deleted two before it
        XCTAssertEqual(h.records[0].location, 11)
        h.textChanged(in: "a", caret: 30, delta: 4)         // typed after it
        XCTAssertEqual(h.records[0].location, 11)
        h.textChanged(in: "b", caret: 1, delta: 5)          // some other field
        XCTAssertEqual(h.records[0].location, 11)
    }

    func testAnEditInsideTheWordLosesItsPlace() {
        var h = history("teh", "the", at: 10)
        h.textChanged(in: "a", caret: 12, delta: 1)
        XCTAssertNil(h.records[0].location)
    }

    func testTheFixArrivingAsAnEditKeepsItsPlace() {
        // "wich" -> "which" with the caret right after the word, the shortcut's usual case
        var h = history("wich", "which", at: 10)
        h.textChanged(in: "a", caret: 15, delta: 1)
        XCTAssertEqual(h.records[0].location, 10)
        // the next edit inside the word really is the user
        h.textChanged(in: "a", caret: 14, delta: 1)
        XCTAssertNil(h.records[0].location)
    }

    func testPlaceFindsTheWordAtItsLocation() {
        let h = history("teh", "the", at: 12)
        XCTAssertEqual(h.records[0].place(in: "the cat and the dog"), NSRange(location: 12, length: 3))
    }

    func testPlaceAllowsASmallDrift() {
        let h = history("teh", "the", at: 10)
        XCTAssertEqual(h.records[0].place(in: "the cat and the dog"), NSRange(location: 12, length: 3))
    }

    func testPlaceFallsBackToTheOnlyOccurrence() {
        // the text changed while Typefix was not watching this field
        let h = history("teh", "the", at: 100)
        XCTAssertEqual(h.records[0].place(in: "see the dog"), NSRange(location: 4, length: 3))
    }

    func testAWordTheUserDeletedIsNotFoundInAnotherOccurrence() {
        // "teh cat and the dog" fixed at the start, then "the " deleted: the other "the" must stay as it is
        var h = history("teh", "the", at: 0)
        h.textChanged(in: "a", caret: 0, delta: -4)
        XCTAssertNil(h.records[0].place(in: "cat and the dog"))
    }

    func testAWordTheUserEditedIsNotFoundInAnotherOccurrence() {
        var h = history("teh", "the", at: 0)
        h.textChanged(in: "a", caret: 2, delta: 1)
        XCTAssertNil(h.records[0].place(in: "thxe cat and the dog"))
    }

    func testPlaceRefusesWhenItCannotTell() {
        // far from where it was and more than one left: changing the wrong one would add a typo
        let h = history("teh", "the", at: 200)
        XCTAssertNil(h.records[0].place(in: "the cat and the dog"))
        XCTAssertNil(h.records[0].place(in: "no such word here"))
    }

    func testPlaceOnlyMatchesWholeWords() {
        let h = history("teh", "the", at: 0)
        XCTAssertNil(h.records[0].place(in: "there is another thing"))
        XCTAssertEqual(h.records[0].place(in: "there is the thing"), NSRange(location: 9, length: 3))
    }

    func testPlaceTreatsCurlyApostrophesAsStraight() {
        let h = history("dont", "don't", at: 2)
        XCTAssertEqual(h.records[0].place(in: "I don\u{2019}t know"), NSRange(location: 2, length: 5))
    }

    func testNearestFindingPrefersTheOneBehindTheCaret() {
        func finding(_ word: String, _ location: Int, suggestions: [String] = ["x"]) -> Finding {
            Finding(id: word, range: NSRange(location: location, length: (word as NSString).length), word: word,
                    flag: .unknown, suggestions: suggestions, autoFixable: false, ranked: true)
        }
        let list = [finding("aaa", 0), finding("bbb", 10), finding("ccc", 20), finding("ddd", 30, suggestions: [])]
        XCTAssertEqual(list.nearest(toCaret: 15)?.word, "bbb")
        XCTAssertEqual(list.nearest(toCaret: 13)?.word, "bbb")  // right after the word
        XCTAssertEqual(list.nearest(toCaret: 12)?.word, "aaa")  // still inside it
        XCTAssertEqual(list.nearest(toCaret: 100)?.word, "ccc") // no suggestion for "ddd"
        XCTAssertEqual([finding("bbb", 10), finding("ccc", 20)].nearest(toCaret: 2)?.word, "bbb")
        XCTAssertNil([finding("ddd", 30, suggestions: [])].nearest(toCaret: 40))
    }
}
