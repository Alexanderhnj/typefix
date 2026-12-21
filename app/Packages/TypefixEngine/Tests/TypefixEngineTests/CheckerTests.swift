import AppKit
import XCTest
@testable import TypefixEngine

/// The whole check pipeline, as the app calls it, without the model. Accuracy floors at the end catch a change
/// that makes correction worse; the numbers sit a little under what the pipeline scores today.
final class CheckerTests: XCTestCase {
    static let checker: Checker = {
        let checker = Checker()
        let ready = DispatchSemaphore(value: 0)
        checker.load(modelURL: nil, personal: []) { state in
            switch state {
            case .ready, .failed: ready.signal()
            default: break
            }
        }
        ready.wait()
        return checker
    }()
    nonisolated(unsafe) static var generation = 0

    /// `caret`: a location in `text`, by default its end.
    private func check(_ text: String, caret: Int? = nil, field: FieldKind = .text, ignored: Set<String> = [],
                       capitals: Bool = true, grammar: Bool = true) -> [Finding] {
        let checker = Self.checker
        let options = CheckOptions(capitals: capitals, grammar: grammar, languages: LanguageChoice(main: "en", others: ["da"]))
        if checker.optionsOn != options { checker.setOptions(options) }
        Self.generation += 1
        let input = CheckInput(generation: Self.generation, text: text,
                               selection: NSRange(location: caret ?? (text as NSString).length, length: 0), fieldKind: field)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: [Finding] = []
        checker.check(input, ignored: ignored, partial: { _ in }, done: { out = $0; done.signal() })
        done.wait()
        return out
    }

    private func finding(_ word: String, in text: String) -> Finding? { check(text).first { $0.word == word } }

    private func requireDanish() throws {
        try XCTSkipUnless(NSSpellChecker.shared.availableLanguages.contains { $0.hasPrefix("da") }, "no Danish dictionary on this Mac")
    }

    // MARK: what the pipeline does

    func testCorrectTextGetsNothing() {
        XCTAssertEqual(check("We will go to the store tomorrow and buy some coffee. ").map(\.word), [])
    }

    func testATypoIsFixedOnItsOwnAndAnUnknownWordIsNot() throws {
        let typo = try XCTUnwrap(finding("definatly", in: "I will definatly go there tomorrow. "))
        XCTAssertEqual(typo.suggestions.first, "definitely")
        XCTAssertTrue(typo.autoFixable)
        XCTAssertFalse(try XCTUnwrap(finding("Vantrix", in: "I opened Vantrix again today. ")).autoFixable)
    }

    func testTheWordAtTheCaretIsLeftAlone() {
        let text = "I will definatly go there tomorrow."
        XCTAssertEqual(check(text, caret: 12).map(\.word), [])
        XCTAssertEqual(check(text).map(\.word), ["definatly"])
    }

    func testIgnoredWords() {
        XCTAssertEqual(check("I will definatly go there tomorrow. ", ignored: ["definatly"]).map(\.word), [])
    }

    func testAMissingCapital() throws {
        let found = try XCTUnwrap(finding("i", in: "Yesterday i went to the store with Tom. "))
        XCTAssertTrue(found.capital)
        XCTAssertEqual(found.suggestions, ["I"])
    }

    func testNothingGetsACapitalInASearchField() {
        let text = "the best coffee in london near me "
        XCTAssertFalse(check(text).filter(\.capital).isEmpty)
        XCTAssertEqual(check(text, field: .search).filter(\.capital).map(\.word), [])
        XCTAssertEqual(check("definatly the best coffee ", field: .search).map(\.word), ["definatly"])
    }

    func testSettingsSwitchRulesOff() {
        XCTAssertEqual(check("I dont know that this is right. ").first?.suggestions, ["don't"])
        XCTAssertEqual(check("I dont know that this is right. ", grammar: false).first?.flag == .grammar, false)
        XCTAssertEqual(check("the house is big and we like it. ", capitals: false).filter(\.capital).map(\.word), [])
    }

    func testAMissingSpaceAfterAComma() throws {
        let found = try XCTUnwrap(finding("red,green", in: "I like the colours red,green and blue. "))
        XCTAssertEqual(found.title, "Missing space")
        XCTAssertEqual(found.suggestions, ["red, green"])
        XCTAssertTrue(found.autoFixable)
    }

    func testStopsAndCapitalsTypedInAHurry() throws {
        func fixes(_ text: String) -> [String] {
            check(text).sorted { $0.range.location < $1.range.location }
                .map { "\($0.word)>\($0.suggestions.first ?? "")\($0.autoFixable && $0.ranked ? "!" : "")" }
        }
        XCTAssertEqual(fixes("thanks for the help.see you tomorrow "), ["thanks>Thanks!", "help.see>help. See!"])
        XCTAssertEqual(fixes("hello,how are you doing today?i am fine "), ["hello,how>Hello, how!", "today?i>today? I!"])
        XCTAssertEqual(fixes("Yes ,i can do that today "), ["Yes ,>Yes, !", "i>I!"])
        XCTAssertEqual(fixes("Hi Tom,\nthanks for the mail\nsee you on Friday "), ["thanks>Thanks!", "see>See!"])
    }

    func testANewerInputReplacesAnOlderOne() {
        let checker = Self.checker
        Self.generation += 2
        let older = CheckInput(generation: Self.generation - 1, text: "I wil go. ", selection: nil)
        let newer = CheckInput(generation: Self.generation, text: "I will definatly go. ", selection: nil)
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: [Finding] = []
        checker.markLatest(newer.generation)
        checker.check(older, ignored: [], partial: { _ in XCTFail("stale") }, done: { _ in XCTFail("stale") })
        checker.markLatest(newer.generation)
        checker.check(newer, ignored: [], partial: { _ in }, done: { out = $0; done.signal() })
        done.wait()
        XCTAssertEqual(out.map(\.word), ["definatly"])
    }

    func testADanishMisspellingFromTheTable() throws {
        try requireDanish()
        let found = try XCTUnwrap(finding("egenlig", in: "Det er egenlig ikke så svært at finde ud af. "))
        XCTAssertEqual(found.suggestions, ["egentlig"])
        XCTAssertTrue(found.autoFixable)
        XCTAssertTrue(found.danish)
        XCTAssertEqual(finding("idag", in: "Vi skal mødes idag klokken tre hos mig. ")?.suggestions, ["i dag"])
        // too short to change on its own, and a name with a capital
        XCTAssertEqual(finding("ike", in: "Jeg ved ike hvad du mener med det. ")?.autoFixable, false)
        XCTAssertNil(finding("Ike", in: "Jeg mødte Ike i byen for en uge siden. "))
    }

    func testDictionaryChecksKeepWorkingUnderMemoryPressure() {
        for pressure in [Checker.MemoryPressure.warning, .critical, .normal] {
            Self.checker.respond(to: pressure)
            XCTAssertEqual(check("I will definatly go there tomorrow. ").map(\.word), ["definatly"])
        }
    }

    // MARK: accuracy floors

    private static let testSets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("phase0/testsets")

    private func rows(_ name: String, part: String? = nil, every: Int = 1) throws -> [[String: Any]] {
        let text = try String(contentsOf: Self.testSets.appendingPathComponent(name + ".jsonl"), encoding: .utf8)
        let all = text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { part == nil || ($0["split"] as? String) == part }
        return stride(from: 0, to: all.count, by: every).map { all[$0] }
    }

    /// Top-1 and how precise the automatic fixes are, in percent.
    private func score(_ items: [[String: Any]]) -> (top1: Double, precision: Double) {
        var top1 = 0, auto = 0, autoRight = 0
        for r in items {
            guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
                  let s = r["start"] as? Int, let e = r["end"] as? Int else { continue }
            let scalars = Array(text.unicodeScalars)
            let target = NSRange(location: scalars[..<s].reduce(0) { $0 + $1.utf16.count },
                                 length: scalars[s..<e].reduce(0) { $0 + $1.utf16.count })
            guard let hit = check(text + " ").first(where: { NSIntersectionRange($0.range, target).length > 0 }) else { continue }
            let right = hit.suggestions.first?.lowercased() == gold
            if right { top1 += 1 }
            if hit.autoFixable && hit.ranked { auto += 1; if right { autoRight += 1 } }
        }
        return (100 * Double(top1) / Double(max(items.count, 1)), auto == 0 ? 100 : 100 * Double(autoRight) / Double(auto))
    }

    private func automaticFixes(_ items: [[String: Any]]) -> [String] {
        items.compactMap { $0["text"] as? String }.flatMap { text in
            check(text + " ").filter { $0.autoFixable && $0.ranked && $0.flag != .suspicious }.map { "\($0.word) in: \(text)" }
        }
    }

    func testEnglishAccuracy() throws {
        for (name, part, every, minTop1, minPrecision) in [
            ("en_user", nil, 1, 95.0, 100.0), ("mine", nil, 1, 88.0, 100.0), ("synth_en_holdout", nil, 5, 85.0, 95.0),
            ("wiki_en", "test", 5, 85.0, 95.0), ("missing_space_en", "test", 2, 88.0, 99.0),
        ] as [(String, String?, Int, Double, Double)] {
            let s = score(try rows(name, part: part, every: every))
            XCTAssertGreaterThanOrEqual(s.top1, minTop1, "\(name) top-1")
            XCTAssertGreaterThanOrEqual(s.precision, minPrecision, "\(name) automatic fixes")
        }
    }

    func testDanishAccuracy() throws {
        try requireDanish()
        for (name, minTop1) in [("da_common", 78.0), ("da_misspellings", 95.0)] {
            let s = score(try rows(name))
            XCTAssertGreaterThanOrEqual(s.top1, minTop1, "\(name) top-1")
            XCTAssertEqual(s.precision, 100, "\(name) automatic fixes")
        }
    }

    func testCorrectTextIsNeverChangedOnItsOwn() throws {
        XCTAssertEqual(automaticFixes(try rows("correct_en_holdout", every: 4)), [])
        XCTAssertEqual(automaticFixes(try rows("correct_mixed")), [])
    }

    func testCorrectDanishIsNeverChangedOnItsOwn() throws {
        try requireDanish()
        XCTAssertEqual(automaticFixes(try rows("correct_da_holdout", every: 6)), [])
    }

    // MARK: the model, only where it is installed and asked for

    /// What the pipeline finds with the model, for a few texts.
    private func withTheModel(_ texts: [String]) throws -> [[Finding]] {
        let model = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Typefix/Models/qwen3-0.6b-base-4bit")
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TYPEFIX_MODEL_TESTS"] != nil, "set TYPEFIX_MODEL_TESTS to run")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: model.path), "no model installed")
        let checker = Checker()
        let ready = DispatchSemaphore(value: 0)
        checker.load(modelURL: model, personal: []) { state in if state == .ready { ready.signal() } }
        ready.wait()
        return texts.enumerated().map { i, text in
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var out: [Finding] = []
            checker.check(CheckInput(generation: i + 1, text: text, selection: nil), ignored: [], partial: { _ in }, done: { out = $0; done.signal() })
            done.wait()
            return out
        }
    }

    func testTheModelFindsARealWordUsedWrongly() throws {
        let out = try withTheModel(["I will loose my job and this will effect the outcome. ", "I can't bare to watch another episode. ",
                                    "We must of course buy the hole cake. ", "It depends of the weather. "])
        XCTAssertEqual(out.map { $0.first { $0.context }?.suggestions.first }, ["lose", "bear", "whole", "on"])
        XCTAssertEqual(out[3].first { $0.context }?.autoFixable, false, "small words are only suggested")
    }

    func testTheModelLeavesRightWordsAlone() throws {
        let out = try withTheModel(["Even though I entered the room, they didn't stop talking. ", "Maybe you disagree with what I'm saying. ",
                                    "We walked with bare feet in the sand. "])
        XCTAssertEqual(out.flatMap { $0.map(\.word) }, [])
    }

    /// The end of a sentence still being typed can change meaning, so it is underlined at most.
    func testAnUnfinishedSentenceIsNeverChangedAtItsEnd() throws {
        let out = try withTheModel(["I will loose my ", "I will loose "])
        XCTAssertFalse(out.flatMap { $0 }.contains { $0.autoFixable })
    }
}
