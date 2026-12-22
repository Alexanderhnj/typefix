import XCTest
@testable import TypefixEngine

final class EngineTests: XCTestCase {
    /// Reference values from jellyfish.metaphone (the Phase 0 Python engine).
    func testMetaphoneMatchesJellyfish() {
        let expected = ["knight": "NT", "which": "WX", "thumb": "0M", "enough": "EN", "night": "NT", "ghost": "KHST",
                        "tough": "T", "phone": "FN", "school": "SXL", "science": "SSNS"]
        for (word, code) in expected { XCTAssertEqual(Metaphone.encode(word), code, word) }
    }

    func testEditCost() {
        XCTAssertEqual(EditCost.cost(typed: "teh", candidate: "the"), 0.55, accuracy: 1e-9)
        XCTAssertEqual(EditCost.cost(typed: "hafe", candidate: "have"), 0.5, accuracy: 1e-9)
    }

    static let engine = try! SpellEngine()

    func testAMixUpInAnotherFormOfTheWord() {
        let e = Self.engine
        XCTAssertTrue(e.confusedForms("righting").contains("writing"))
        XCTAssertTrue(e.confusedForms("writing").contains("righting"))
        XCTAssertTrue(e.confusedForms("brakes").contains("breaks"))
        XCTAssertTrue(e.confusedForms("things").contains("thinks"))
        XCTAssertTrue(e.confusedForms("right").isEmpty)
    }

    /// A wrong word is only found when the right one is offered in its place.
    func testTheRightWordIsOffered() {
        let expected: [(String, String, Alternative.Kind)] = [
            ("bare", "bear", .mixup), ("loose", "lose", .mixup), ("effect", "affect", .mixup), ("weather", "whether", .mixup),
            ("went", "gone", .form), ("ate", "eaten", .form), ("buy", "bought", .tense), ("slow", "slowly", .form),
            ("intend", "intended", .tense), ("tired", "tire", .tense), ("says", "said", .tense), ("walk", "walked", .tense), ("exciting", "excited", .form), ("has", "have", .form),
            ("of", "on", .usage), ("wan", "want", .slip), ("well", "we'll", .slip),
        ]
        for (typed, meant, kind) in expected {
            let found = Self.engine.alternatives(for: typed).first { $0.word == meant }
            XCTAssertNotNil(found, "\(typed) -> \(meant)")
            if let found, found.kind != kind { XCTFail("\(typed) -> \(meant) is \(found.kind)") }
        }
        XCTAssertTrue(Self.engine.alternatives(for: "wan").contains { $0.word == "want" }, "short words that are also names keep their slips")
        let again = Self.engine.alternatives(for: "bare")
        XCTAssertEqual(again, Self.engine.alternatives(for: "Bare"), "the same list from memory, whatever the case")
        XCTAssertFalse(again.contains { $0.word == "bare" })
    }

    /// British and American spellings are one word, not a slip for each other.
    func testTheOtherSpellingOfAWordIsNotOffered() {
        for (a, b) in [("yoghurt", "yogurt"), ("colour", "color"), ("centre", "center"), ("grey", "gray"), ("realise", "realize"),
                       ("travelled", "traveled"), ("licence", "license")] {
            XCTAssertFalse(Self.engine.alternatives(for: a).contains { $0.word == b }, a)
            XCTAssertFalse(Self.engine.alternatives(for: b).contains { $0.word == a }, b)
        }
    }

    /// "Tom says" and "Tom said" are both fine, but only one form can follow "was".
    func testWhereOnlyOneFormOfAVerbFits() {
        for (text, one) in [("The house was build", true), ("He didn't came", true), ("It works as intend", true), ("Tom says", false), ("build", false)] {
            let word = WordTokenizer.tokens(in: text).last!
            XCTAssertEqual(ContextChecker.leavesOneForm(before: word, in: text as NSString), one, text)
        }
    }

    func testEveryWordOnTheMixupListIsAWord() {
        let e = Self.engine
        for (word, others) in e.mixups.mixed.merging(e.mixups.used, uniquingKeysWith: +) {
            for w in [word] + others { XCTAssertNotNil(e.validSimple(w, pDa: 0), w) }
        }
    }

    /// An alternative that reads better is flagged, but only the sure kinds are ever fixed unasked.
    func testWhatIsFixedUnasked() {
        let checker = ContextTuning()
        func issue(_ typed: String, _ meant: String, _ kind: Alternative.Kind, gain: Double) -> ContextIssue? {
            let token = Token(range: NSRange(location: 0, length: typed.count), text: typed, kind: .word)
            let alternative = Alternative(word: meant, cost: 0.8, freq: 1e5, kind: kind)
            return checker.decide(WordScores(token: token, alternatives: [(alternative, gain)], ownFreq: 1e5))
        }
        XCTAssertEqual(issue("loose", "lose", .mixup, gain: 8)?.autoFixable, true)
        XCTAssertEqual(issue("of", "on", .usage, gain: 20)?.autoFixable, false, "a swap of small words is a suggestion")
        XCTAssertEqual(issue("walk", "walks", .form, gain: 5)?.autoFixable, false, "flagged with the help of its bonus, not fixed with it")
        XCTAssertEqual(issue("walk", "walks", .form, gain: 7)?.autoFixable, true)
        XCTAssertNil(issue("loose", "lose", .mixup, gain: 2))
    }

    func testWhatAWordIsThatWasPutBack() {
        let e = Self.engine
        XCTAssertEqual(e.kept("vantrixo", insteadOf: "vantage"), .own)
        XCTAssertEqual(e.kept("there", insteadOf: "their"), .real)
        XCTAssertEqual(e.kept("teh", insteadOf: "the"), .other, "a known misspelling is never learned")
        XCTAssertEqual(e.kept("vantrixo", insteadOf: "Vantrixo"), .other, "only the capital was put back")
        XCTAssertEqual(e.kept("two words", insteadOf: "twowords"), .other)
        XCTAssertEqual(e.kept("abc123", insteadOf: "abc"), .other)
    }
}
