import CoreGraphics
import XCTest
@testable import TypefixEngine

final class RetypePlanTests: XCTestCase {
    /// "I saw teh " with the caret after the space: delete "teh " and type "the ".
    func testWordAndSpaceBehindTheCaret() {
        let plan = RetypePlan.make(word: NSRange(location: 6, length: 3), expected: "teh", replacement: "the",
                                   caret: 10, typed: "teh ")
        XCTAssertEqual(plan, RetypePlan(deletes: 4, text: "the "))
    }

    func testWhatWasTypedAfterTheWordIsTypedAgain() {
        let plan = RetypePlan.make(word: NSRange(location: 0, length: 4), expected: "dont", replacement: "don't",
                                   caret: 8, typed: "dont kno")
        XCTAssertEqual(plan, RetypePlan(deletes: 8, text: "don't kno"))
    }

    func testCurlyApostropheCountsAsTheSame() {
        XCTAssertNotNil(RetypePlan.make(word: NSRange(location: 0, length: 5), expected: "im're", replacement: "I'm",
                                        caret: 6, typed: "im\u{2019}re "))
    }

    func testTooFarBehindTheCaret() {
        let typed = "teh " + String(repeating: "a", count: RetypePlan.maxTail)
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: (typed as NSString).length, typed: typed))
    }

    func testTheCaretBeforeTheWordEndsIsNotAPlan() {
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 2, typed: "te"))
    }

    func testTextThatChangedIsLeftAlone() {
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 4, typed: "ten "))
        // the read does not cover word and caret: the caret was read before a key arrived
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 5, typed: "teh "))
    }

    /// A new line would send a chat message, and "@" or ":" opens an app's picker.
    func testNothingRiskyIsTypedAgain() {
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 4, typed: "teh\n"))
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 5, typed: "teh @"))
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 5, typed: "teh :"))
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 4, typed: "teh\t"))
    }

    /// An emoji takes two UTF-16 units but one backspace.
    func testCharactersOfTwoUnitsAreNotCounted() {
        XCTAssertNil(RetypePlan.make(word: NSRange(location: 0, length: 3), expected: "teh", replacement: "the",
                                     caret: 6, typed: "teh \u{1F600}"))
    }

    func testDanishLettersAreFine() {
        XCTAssertEqual(RetypePlan.make(word: NSRange(location: 0, length: 4), expected: "ogsa", replacement: "også",
                                       caret: 5, typed: "ogsa "), RetypePlan(deletes: 5, text: "også "))
    }

    func testLanded() {
        let plan = RetypePlan(deletes: 4, text: "the i")
        XCTAssertTrue(plan.landed(as: "the i", replacement: "the"))
        XCTAssertTrue(plan.landed(as: "the I", replacement: "the"))  // the app put a capital on "i"
        XCTAssertFalse(plan.landed(as: "tthe ", replacement: "the"))
        XCTAssertFalse(plan.landed(as: "the", replacement: "the"))
        XCTAssertTrue(RetypePlan(deletes: 5, text: "don't ").landed(as: "don\u{2019}t ", replacement: "don't"))
    }
}

final class TextSpansTests: XCTestCase {
    private func spans(_ ranges: [NSRange]) -> TextSpans {
        var s = TextSpans()
        ranges.forEach { s.add($0) }
        return s
    }

    func testTypingBeforeMovesItAndAfterLeavesIt() {
        var s = spans([NSRange(location: 10, length: 5)])
        s.edit(at: 2, delta: 3)
        XCTAssertEqual(s.ranges, [NSRange(location: 13, length: 5)])
        s.edit(at: 18, delta: 4)  // right after the pasted text: typed on, not pasted
        XCTAssertEqual(s.ranges, [NSRange(location: 13, length: 5)])
        XCTAssertFalse(s.intersects(NSRange(location: 18, length: 4)))
    }

    func testTypingInsideSplitsIt() {
        var s = spans([NSRange(location: 0, length: 10)])
        s.edit(at: 4, delta: 2)
        XCTAssertEqual(s.ranges, [NSRange(location: 0, length: 4), NSRange(location: 6, length: 6)])
        XCTAssertFalse(s.intersects(NSRange(location: 4, length: 2)))
        XCTAssertTrue(s.intersects(NSRange(location: 3, length: 2)))
    }

    func testDeleting() {
        var s = spans([NSRange(location: 10, length: 10)])
        s.edit(at: 0, delta: -5)  // before it
        XCTAssertEqual(s.ranges, [NSRange(location: 5, length: 10)])
        s.edit(at: 3, delta: -4)  // over its start
        XCTAssertEqual(s.ranges, [NSRange(location: 3, length: 8)])
        s.edit(at: 5, delta: -2)  // inside it
        XCTAssertEqual(s.ranges, [NSRange(location: 3, length: 6)])
        s.edit(at: 2, delta: -10)  // all of it
        XCTAssertEqual(s.ranges, [])
    }

    func testOverlappingPastesMerge() {
        let s = spans([NSRange(location: 0, length: 5), NSRange(location: 5, length: 5), NSRange(location: 20, length: 2)])
        XCTAssertEqual(s.ranges, [NSRange(location: 0, length: 10), NSRange(location: 20, length: 2)])
    }
}

final class WordRectsTests: XCTestCase {
    func testAWordIsAWord() {
        XCTAssertTrue(WordRects.plausible(CGRect(x: 100, y: 100, width: 22, height: 17), length: 3, lineHeight: 17))
        XCTAssertTrue(WordRects.plausible(CGRect(x: 100, y: 100, width: 15, height: 17), length: 1, lineHeight: 17))
        // a heading in a bigger font than the body text
        XCTAssertTrue(WordRects.plausible(CGRect(x: 100, y: 100, width: 70, height: 29), length: 5, lineHeight: 17))
    }

    func testAWholeLineOrParagraphIsNot() {
        // the box of the whole line for a three-letter word
        XCTAssertFalse(WordRects.plausible(CGRect(x: 0, y: 100, width: 620, height: 17), length: 3, lineHeight: 17))
        // a paragraph of four lines
        XCTAssertFalse(WordRects.plausible(CGRect(x: 0, y: 100, width: 620, height: 72), length: 12, lineHeight: 17))
        // two lines, when a fix of two words wraps
        XCTAssertFalse(WordRects.plausible(CGRect(x: 0, y: 100, width: 300, height: 36), length: 12, lineHeight: 17))
        XCTAssertFalse(WordRects.plausible(CGRect(x: 0, y: 100, width: 0, height: 17), length: 3, lineHeight: 17))
    }

    func testWithoutAKnownLineHeight() {
        XCTAssertTrue(WordRects.plausible(CGRect(x: 0, y: 0, width: 40, height: 18), length: 5, lineHeight: nil))
        XCTAssertFalse(WordRects.plausible(CGRect(x: 0, y: 0, width: 640, height: 18), length: 5, lineHeight: nil))
    }

    func testLineHeightIgnoresAFewTallBoxes() {
        let rects = [17, 17, 18, 17, 72, 36].map { CGRect(x: 0, y: 0, width: 20, height: $0) }
        XCTAssertEqual(WordRects.lineHeight(rects, known: nil), 17)
        XCTAssertEqual(WordRects.lineHeight([CGRect(x: 0, y: 0, width: 20, height: 40)], known: 17), 17)
        XCTAssertNil(WordRects.lineHeight([CGRect(x: 0, y: 0, width: 20, height: 40)], known: nil))
    }
}

final class EditShiftTests: XCTestCase {
    private let teh = NSRange(location: 6, length: 3)  // "I saw teh cat"

    func testTypingAfterTheWordMovesNothingBefore() {
        XCTAssertEqual(EditShift.follow(teh, start: 12, end: 13, delta: 1), teh)
    }

    func testTypingBeforeTheWordMovesIt() {
        XCTAssertEqual(EditShift.follow(teh, start: 2, end: 4, delta: 2), NSRange(location: 8, length: 3))
        XCTAssertEqual(EditShift.follow(teh, start: 0, end: 3, delta: -3), NSRange(location: 3, length: 3))
    }

    func testTouchingTheWordDropsIt() {
        XCTAssertNil(EditShift.follow(teh, start: 9, end: 10, delta: 1))   // "tehx": typed on
        XCTAssertNil(EditShift.follow(teh, start: 7, end: 8, delta: 1))    // inside
        XCTAssertNil(EditShift.follow(teh, start: 6, end: 7, delta: 1))    // right before: joined to it
        XCTAssertNil(EditShift.follow(teh, start: 5, end: 6, delta: -1))   // the space before it went
        XCTAssertNil(EditShift.follow(teh, start: 8, end: 9, delta: -1))   // its last letter went
    }
}

final class TextChangeTests: XCTestCase {
    private func first(_ a: (Int, String), _ b: (Int, String), lengthChanged: Bool = true) -> Int? {
        TextChange.first(old: (a.0, a.1 as NSString), new: (b.0, b.1 as NSString), lengthChanged: lengthChanged)
    }

    func testSameText() {
        XCTAssertNil(first((0, "hello there"), (0, "hello there"), lengthChanged: false))
    }

    func testTypedOnAtTheEnd() {
        XCTAssertEqual(first((0, "hello"), (0, "hello th")), 5)
    }

    func testChangedInTheMiddle() {
        XCTAssertEqual(first((0, "hello there"), (0, "hallo there")), 1)
    }

    func testReadingsOfDifferentStretches() {
        // the second reading starts later (the caret moved in a long text) and agrees where they overlap
        XCTAssertNil(first((0, "abcdefgh"), (4, "efghij"), lengthChanged: false))
        XCTAssertEqual(first((0, "abcdefgh"), (4, "efXhij"), lengthChanged: false), 6)
        // the field grew somewhere past what both readings share
        XCTAssertEqual(first((0, "abcdefgh"), (4, "efghij"), lengthChanged: true), 8)
    }
}
