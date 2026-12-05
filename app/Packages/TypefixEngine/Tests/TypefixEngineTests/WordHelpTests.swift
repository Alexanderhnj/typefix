import XCTest
@testable import TypefixEngine

/// The word card: spellings for a word someone could not spell, and other words for one they could.
final class WordHelpTests: XCTestCase {
    static let engine = RulesTests.engine
    static let helper = WordHelper(engine: engine)

    private func thesaurus() throws -> Thesaurus { try XCTUnwrap(Thesaurus.bundled) }

    private func plan(_ text: String, _ word: String, atCaret: Bool = false) throws -> WordHelper.Plan {
        let range = (text as NSString).range(of: word)
        XCTAssertNotEqual(range.location, NSNotFound, word)
        return try XCTUnwrap(Self.helper.plan(text: text, range: range, atCaret: atCaret))
    }

    // MARK: forms

    func testAFormIsTracedBackToItsWord() throws {
        let t = try thesaurus()
        XCTAssertTrue(t.lemmas(of: "walked").contains { $0.lemma == "walk" && $0.pos == .verb && $0.form == .past })
        XCTAssertTrue(t.lemmas(of: "stopped").contains { $0.lemma == "stop" && $0.pos == .verb && $0.form == .past })
        XCTAssertTrue(t.lemmas(of: "ran").contains { $0.lemma == "run" && $0.pos == .verb && $0.form == .past })
        XCTAssertTrue(t.lemmas(of: "houses").contains { $0.lemma == "house" && $0.pos == .noun && $0.form == .plural })
        XCTAssertTrue(t.lemmas(of: "bigger").contains { $0.lemma == "big" && $0.pos == .adjective && $0.form == .comparative })
        XCTAssertTrue(t.lemmas(of: "quick").contains { $0.lemma == "quick" && $0.form == .base })
    }

    func testAnotherWordIsPutInTheSameForm() throws {
        let t = try thesaurus()
        let valid = { (w: String) in Self.engine.validEN(w) }
        XCTAssertEqual(t.inflect("stroll", .verb, .past, valid: valid), ["strolled"])
        XCTAssertEqual(t.inflect("stop", .verb, .past, valid: valid), ["stopped"])
        XCTAssertEqual(t.inflect("hurry", .verb, .thirdPerson, valid: valid), ["hurries"])
        XCTAssertEqual(t.inflect("make", .verb, .gerund, valid: valid), ["making"])
        XCTAssertTrue(t.inflect("go", .verb, .past, valid: valid).contains("went"))
        XCTAssertEqual(t.inflect("large", .adjective, .comparative, valid: valid), ["larger"])
        XCTAssertEqual(t.inflect("beautiful", .adjective, .comparative, valid: valid), ["more beautiful"])
    }

    // MARK: other words

    func testOtherWordsComeInTheWordsForm() throws {
        let p = try plan("I walked home after work.", "walked")
        XCTAssertEqual(p.kind, .synonyms)
        XCTAssertTrue(p.options.contains { $0.word == "marched" }, "\(p.options.map { $0.word })")
        XCTAssertFalse(p.options.contains { $0.word == "walk" || $0.word == "walked" })
    }

    func testEveryMeaningIsNearTheTop() throws {
        // "smart": clever, and also well dressed; both show up in the first few
        let p = try plan("She is very smart.", "smart")
        let top = p.options.prefix(10).map { $0.word }
        XCTAssertTrue(top.contains { ["sharp", "astute", "shrewd", "bright", "intelligent"].contains($0) }, "\(top)")
        XCTAssertTrue(top.contains { ["chic", "stylish", "fashionable"].contains($0) }, "\(top)")
    }

    func testOtherWordsKeepTheCapital() throws {
        let p = try plan("Quick, come here!", "Quick")
        XCTAssertEqual(p.kind, .synonyms)
        XCTAssertTrue(p.options.allSatisfy { $0.word.first?.isUppercase == true }, "\(p.options.map { $0.word })")
    }

    // MARK: spelling

    func testAWordSpelledByEarIsFound() throws {
        let cases = ["nesesary": "necessary", "fenomenon": "phenomenon", "nolege": "knowledge",
                     "sircumstanses": "circumstances", "entreprenur": "entrepreneur", "restarant": "restaurant",
                     "bizness": "business", "hyjeen": "hygiene", "skedule": "schedule", "kwestion": "question",
                     "arkeology": "archaeology", "enuf": "enough", "fotograf": "photograph", "mantainence": "maintenance"]
        for (typo, meant) in cases {
            let p = try plan("I wrote \(typo) on the list.", typo)
            XCTAssertEqual(p.kind, .spelling, typo)
            XCTAssertTrue(p.options.prefix(WordHelper.spellingReads).contains { $0.word == meant },
                          "\(typo): \(p.options.map { $0.word })")
        }
    }

    func testTheSoundSearchFindsWhatTheEverydaySearchMisses() {
        for (typo, meant) in ["fotograf": "photograph", "beurocracy": "bureaucracy"] {
            XCTAssertFalse(Self.engine.candidates(for: typo).contains { $0.word == meant }, typo)
            XCTAssertTrue(Self.engine.soundAlikes(for: typo).contains { $0.word == meant },
                          "\(typo): \(Self.engine.soundAlikes(for: typo).map { $0.word })")
        }
    }

    func testAHalfTypedWordIsCompleted() throws {
        let p = try plan("This is pure bureauc", "bureauc", atCaret: true)
        XCTAssertEqual(p.kind, .spelling)
        XCTAssertTrue(p.options.contains { $0.word.hasPrefix("bureaucra") }, "\(p.options.map { $0.word })")
        // a slip in the start is forgiven
        let q = try plan("We need to acomod", "acomod", atCaret: true)
        XCTAssertTrue(q.options.contains { $0.word.hasPrefix("accommodat") }, "\(q.options.map { $0.word })")
    }

    func testAHalfTypedWordGetsNoFarSpellings() throws {
        // "bureauc" starts real words, so words that only sound a bit like it stay out
        let p = try plan("There is so much bureauc", "bureauc", atCaret: true)
        XCTAssertFalse(p.options.contains { ["break", "basic", "bread"].contains($0.word) }, "\(p.options.map { $0.word })")
        let q = try plan("It was absolut", "absolut", atCaret: true)
        XCTAssertFalse(q.options.contains { ["about", "assault", "absent"].contains($0.word) }, "\(q.options.map { $0.word })")
    }

    func testAWholeWordSpelledByEarComesBeforeItsLongerForms() throws {
        // right after typing it, "kwestion" could be the start of "questionnaire", but "question" is likelier
        let p = try plan("I have a kwestion", "kwestion", atCaret: true)
        XCTAssertEqual(p.options.first?.word, "question", "\(p.options.map { $0.word })")
    }

    func testAWordAwayFromTheCaretIsNotCompleted() throws {
        let p = try plan("pure bureauc and more", "bureauc", atCaret: false)
        XCTAssertFalse(p.options.contains { $0.word == "bureaucracy" }, "\(p.options.map { $0.word })")
    }

    func testNothingToHelpWithIsNil() {
        XCTAssertNil(Self.helper.plan(text: "123 456", range: NSRange(location: 0, length: 3), atCaret: false))
    }

    /// With the model, the sentence picks the meaning ("bright" student: clever, not shining) and the spelling.
    func testTheModelPicksWhatFitsTheSentence() throws {
        let model = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Typefix/Models/qwen3-0.6b-base-4bit")
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TYPEFIX_MODEL_TESTS"] != nil, "set TYPEFIX_MODEL_TESTS to run")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: model.path), "no model installed")
        let scorer = try awaitScorer(model)
        // (a subject studied at a university could as well be sociology: "child ... and the mind" is not)
        let text = "He read a book on child sycology and the mind."
        let p = try plan(text, "sycology")
        XCTAssertEqual(Self.helper.ranked(p, text: text, scorer: scorer).first, "psychology")
        let car = "He drove his car to the office."
        let q = try plan(car, "car")
        let ranked = Self.helper.ranked(q, text: car, scorer: scorer)
        XCTAssertTrue(ranked.prefix(3).contains { ["automobile", "auto", "motorcar"].contains($0) }, "\(ranked)")
    }

    private func awaitScorer(_ url: URL) throws -> LMScorer {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: Result<LMScorer, Error>?
        Task.detached {
            do { out = .success(try await LMScorer.load(directory: url)) } catch { out = .failure(error) }
            done.signal()
        }
        done.wait()
        return try XCTUnwrap(out).get()
    }
}
