import AppKit
import XCTest
@testable import TypefixEngine

/// Web addresses, email addresses and address bars are never touched, also while they are being typed.
final class AddressTests: XCTestCase {
    private func words(_ t: String) -> [String] { WordTokenizer.tokens(in: t).filter { $0.kind == .word }.map(\.text) }

    func testWebAddressesAreNotWords() {
        for address in ["githb.com", "docs.google.com/document", "typefix.app", "www.goggle", "WWW.goggle.dk",
                        "https://githb", "http://exmaple.org/a?b=c", "localhost:3000", "localhost", "mail.yaho.co",
                        "sub.domian.io#top", "exmaple.dk", "facebok.com.", "(githb.com)", "naem@exmaple.dk", "fb.me/abc"] {
            XCTAssertEqual(words("go to \(address) now"), ["go", "to", "now"], address)
        }
    }

    func testProseWithStopsIsStillChecked() {
        XCTAssertEqual(words("end of sentence.And more"), ["end", "of", "sentence", "And", "more"])
        XCTAssertEqual(WordTokenizer.kind(of: "done.then"), .word)    // run-together sentences, fixed by the grammar rules
        XCTAssertEqual(WordTokenizer.kind(of: "e.g"), .word)
        XCTAssertEqual(words("We saw teh cat."), ["We", "saw", "teh", "cat"])
    }

    func testAWordBeforeAnAddressMarkWaitsForWhatFollows() {
        // "githb." may become "githb.com": the word counts as the one at the caret
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 6, length: 0), offset: 0, text: "githb."), NSRange(location: 5, length: 0))
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 10, length: 0), offset: 4, text: "githb."), NSRange(location: 9, length: 0))
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 5, length: 0), offset: 0, text: "naem@"), NSRange(location: 4, length: 0))
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 6, length: 0), offset: 0, text: "https:"), NSRange(location: 5, length: 0))
        // once a space follows, it is a sentence end and checked as usual
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 5, length: 0), offset: 0, text: "teh. "), NSRange(location: 5, length: 0))
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 3, length: 0), offset: 0, text: "teh"), NSRange(location: 3, length: 0))
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 2, length: 3), offset: 0, text: "githb."), NSRange(location: 2, length: 3))
        XCTAssertEqual(CheckInput.openWord(NSRange(location: 1, length: 0), offset: 0, text: "."), NSRange(location: 1, length: 0))
    }

    func testAddressFieldsAreKnownByTheirLabels() {
        for labels in [["Address and search bar"], ["WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"], ["Adresse- og søgelinje"],
                       ["Search or enter address"], ["Search or enter website name"], ["Søg eller angiv webstedsnavn"],
                       ["URL"], ["Enter URL"], ["Email address"], ["omnibox"]] {
            XCTAssertTrue(FieldKind.isAddress(labels: labels), "\(labels)")
        }
        for labels in [["Message"], ["Search"], ["Søg"], ["Ansøgning"], ["Write a comment"], ["Subject"], ["Curl options"]] {
            XCTAssertFalse(FieldKind.isAddress(labels: labels), "\(labels)")
        }
    }
}
