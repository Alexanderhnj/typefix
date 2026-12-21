import XCTest
@testable import TypefixEngine

/// The personal dictionary and word learning, against a temporary folder, never the real dictionary.
@MainActor
final class LearningTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("typefix-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(["base"]).write(to: folder.appendingPathComponent("PersonalDictionary.json"))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func dictionary() -> PersonalDictionary {
        let d = PersonalDictionary(directory: folder)
        d.load()
        return d
    }

    private func finding(_ word: String, close: Bool) -> Finding {
        var f = Finding(id: word, range: NSRange(location: 0, length: word.count), word: word, flag: .unknown,
                        suggestions: ["x"], autoFixable: false, ranked: true)
        f.closeFix = close
        return f
    }

    private func message(_ learner: WordLearner, _ word: String, _ text: String, close: Bool = false) {
        learner.saw([finding(word, close: close)], text: text)
        learner.finish(after: 5)
    }

    func testReadsTheFileAnEarlierVersionWrote() throws {
        try Data(#"{"learned":["old"],"sightings":{"gamma":1},"corrections":["delta"]}"#.utf8)
            .write(to: folder.appendingPathComponent("Learning.json"))
        let d = dictionary()
        XCTAssertTrue(d.learned.contains("old"))
        XCTAssertEqual(d.words, ["base"])
    }

    func testAWordIsLearnedFromThreeDifferentMessages() {
        let d = dictionary()
        let learner = WordLearner(dictionary: d)
        for _ in 0..<3 { message(learner, "Zorblex", "We use Zorblex at work and it is fine.") }
        XCTAssertFalse(d.set.contains("zorblex"), "the same message three times teaches nothing")
        message(learner, "Zorblex", "Yesterday Zorblex shipped a new thing to everyone at all.")
        XCTAssertFalse(d.set.contains("zorblex"), "two different messages teach nothing")
        message(learner, "Zorblex", "Then the whole of Zorblex went out for dinner in the city.")
        XCTAssertTrue(d.set.contains("zorblex"))
        XCTAssertTrue(d.learned.contains("zorblex"))
    }

    func testATypoLeftInIsNotLearned() {
        let d = dictionary()
        let learner = WordLearner(dictionary: d)
        for text in ["We wil go.", "They wil stay here.", "She wil not come back."] { message(learner, "wil", text, close: true) }
        XCTAssertFalse(d.set.contains("wil"), "a lower-case word one slip from a real word")
        for text in ["We met Wil today.", "Then Wil came along.", "I told Wil about it."] { message(learner, "Wil", text, close: true) }
        XCTAssertTrue(d.set.contains("wil"), "the same word with a capital is a name")
    }

    func testACorrectedWordIsNotLearnedUnlessTheFixWasUndone() {
        let d = dictionary()
        let learner = WordLearner(dictionary: d)
        learner.corrected("flowbok")
        for text in ["See flowbok now.", "Open flowbok today.", "Ask flowbok again."] { message(learner, "flowbok", text) }
        XCTAssertFalse(d.set.contains("flowbok"))
        learner.corrected("typefixx")
        learner.restored("typefixx")
        for text in ["See typefixx now.", "Open typefixx today.", "Ask typefixx again."] { message(learner, "typefixx", text) }
        XCTAssertTrue(d.set.contains("typefixx"))
    }

    func testChangedBackWordsSurviveARestart() {
        dictionary().neverFixAutomatically("gamma")
        let again = dictionary()
        XCTAssertEqual(again.neverAuto, ["gamma"])
        again.allowAutoFix("gamma")
        XCTAssertTrue(dictionary().neverAuto.isEmpty)
    }

    /// Put back after a fix: a word of their own is learned at once, and stays learned.
    func testAWordPutBackIsLearnedAtOnce() {
        let d = dictionary()
        d.neverFixAutomatically("incensio")
        XCTAssertTrue(d.learnNow("Incensio"))
        XCTAssertFalse(d.learnNow("incensio"), "it was there already")
        XCTAssertTrue(d.neverAuto.isEmpty)
        let again = dictionary()
        XCTAssertTrue(again.set.contains("incensio"))
        XCTAssertTrue(again.learned.contains("incensio"), "marked as learned, so it can be taken out")
    }

    /// Put back after a fix: a real word keeps its other fixes.
    func testARealWordPutBackOnlyBlocksThatFix() {
        dictionary().neverFixAutomatically("There", to: "their")
        let d = dictionary()
        XCTAssertTrue(d.leavesAlone("there", fix: "Their"))
        XCTAssertFalse(d.leavesAlone("there", fix: "they're"))
        XCTAssertFalse(d.leavesAlone("there", fix: nil))
        d.allowAutoFix("there", fix: "their")
        XCTAssertFalse(d.leavesAlone("there", fix: "their"))
    }

    func testPickedFixesAreRememberedAndCanBeTakenBack() {
        let d = dictionary()
        d.picked("wierd", "wired")
        XCTAssertEqual(d.learnedFixes["wierd"], LearnedFix(fix: "wired", times: 1))
        XCTAssertEqual(d.learnedFixes["wierd"]?.sure, false)
        d.picked("Wierd", "wired")
        XCTAssertEqual(d.learnedFixes["wierd"]?.sure, true)
        XCTAssertEqual(dictionary().learnedFixes["wierd"]?.fix, "wired")  // survives a restart
        d.rejected("wierd", "wired")
        XCTAssertNil(d.learnedFixes["wierd"])
        d.picked("qwen", "Owen")
        d.add("Qwen")  // their own word now, not a typo
        XCTAssertNil(d.learnedFixes["qwen"])
        d.picked("teh", "the")
        d.forgetPicks()
        XCTAssertTrue(dictionary().learnedFixes.isEmpty)
    }

    func testPasswordFieldLabels() {
        for label in ["Password", "Enter your passcode", "login_password", "Adgangskode", "Kortnummer", "Card number"] {
            XCTAssertTrue(FieldKind.isPassword(labels: [label]), label)
        }
        XCTAssertFalse(FieldKind.isPassword(labels: ["Message", "Subject", "Kodeordsfrit login"]))
    }

    func testExcludedAppsDefaultsArriveOnceAndStayOffOnceTurnedOn() {
        let new = ExcludedApps.merged(stored: nil, offered: nil)
        XCTAssertTrue(new.excluded.isSuperset(of: ["com.apple.Passwords", "com.microsoft.VSCode", "com.apple.Terminal"]))

        // from an earlier version, Terminal turned back on and one app of their own added
        let updated = ExcludedApps.merged(stored: ["com.acme.app", "com.googlecode.iterm2"], offered: nil)
        XCTAssertFalse(updated.excluded.contains("com.apple.Terminal"))
        XCTAssertTrue(updated.excluded.isSuperset(of: ["com.acme.app", "com.googlecode.iterm2", "com.apple.Passwords", "com.microsoft.VSCode"]))

        // turning VS Code back on holds after the next launch
        let later = ExcludedApps.merged(stored: updated.excluded.filter { $0 != "com.microsoft.VSCode" }.sorted(), offered: updated.offered.sorted())
        XCTAssertFalse(later.excluded.contains("com.microsoft.VSCode"))
        XCTAssertTrue(later.offered.contains("com.microsoft.VSCode"))
    }

    func testSearchFieldLabels() {
        for label in ["Smart Search Field", "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", "Address and search bar", "S\u{00F8}g i mails"] {
            XCTAssertEqual(FieldKind.from(labels: [label]), .search, label)
        }
        XCTAssertEqual(FieldKind.from(labels: ["Din ans\u{00F8}gning", "Research notes", "Message"]), .text)
    }
}
