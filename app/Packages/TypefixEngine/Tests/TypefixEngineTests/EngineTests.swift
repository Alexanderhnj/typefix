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

    func testAMixUpInAnotherFormOfTheWord() {
        XCTAssertTrue(SpellEngine.confusedForms("righting").contains("writing"))
        XCTAssertTrue(SpellEngine.confusedForms("writing").contains("righting"))
        XCTAssertTrue(SpellEngine.confusedForms("brakes").contains("breaks"))
        XCTAssertTrue(SpellEngine.confusedForms("things").contains("thinks"))
        XCTAssertTrue(SpellEngine.confusedForms("right").isEmpty)
    }
}
