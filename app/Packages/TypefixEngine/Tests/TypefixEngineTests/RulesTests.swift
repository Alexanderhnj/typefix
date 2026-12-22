import XCTest
@testable import TypefixEngine

/// Grammar rules, the extra word list and the language plan (no AI model needed).
final class RulesTests: XCTestCase {
    static let engine = try! SpellEngine()

    private func fixed(_ text: String) -> String {
        let out = NSMutableString(string: text)
        for g in Self.engine.grammarIssues(in: text).sorted(by: { $0.range.location > $1.range.location }) {
            out.replaceCharacters(in: g.range, with: g.fixed)
        }
        return out as String
    }

    func testAShortWordAfterANumberCountsAsAUnit() {
        func afterNumber(_ text: String, _ word: String) -> Bool? {
            Self.engine.issues(in: text).first { $0.word == word }?.afterNumber
        }
        XCTAssertEqual(afterNumber("It costs 3,50 kr and more.", "kr"), true)
        XCTAssertEqual(afterNumber("It weighs 5 kgz in all.", "kgz"), true)
        XCTAssertEqual(afterNumber("It is a kr of some kind.", "kr"), false)
        XCTAssertEqual(afterNumber("There were 12 thngs left.", "thngs"), false)
    }

    /// The user's own typo log: the sentence around a word, counted in characters like the test sets.
    func testTypoLogKeepsTheSentence() throws {
        let text = "First one. Then I wnat to go – now! Last."
        let r = (text as NSString).range(of: "wnat")
        let s = try XCTUnwrap(TypoLog.sentence(around: r, in: text))
        XCTAssertEqual(s.text, "Then I wnat to go – now!")
        func cut(_ t: String, _ a: Int, _ b: Int) -> String { String(String.UnicodeScalarView(Array(t.unicodeScalars)[a..<b])) }
        XCTAssertEqual(cut(s.text, s.start, s.end), "wnat")
        // offsets count Unicode scalars, as Python does: an emoji made of several still lands on the word
        let emoji = "👩‍💻 I wnat to go."
        let e = try XCTUnwrap(TypoLog.sentence(around: (emoji as NSString).range(of: "wnat"), in: emoji))
        XCTAssertEqual(cut(e.text, e.start, e.end), "wnat")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("typos-\(UUID().uuidString).jsonl")
        defer { TypoLog.forget(at: file) }
        TypoLog.append(sentence: s.text, start: s.start, end: s.end, typo: "wnat", gold: "want", outcome: .picked, to: file)
        TypoLog.append(sentence: s.text, start: s.start, end: s.end, typo: "wnat", gold: "want", outcome: .picked, to: file)
        XCTAssertEqual(TypoLog.count(at: file), 2)
        // appends from many threads at once all land
        DispatchQueue.concurrentPerform(iterations: 30) { _ in
            TypoLog.append(sentence: s.text, start: s.start, end: s.end, typo: "wnat", gold: "want", outcome: .picked, to: file)
        }
        XCTAssertEqual(TypoLog.count(at: file), 32)
        let row = try JSONSerialization.jsonObject(with: Data(try String(contentsOf: file, encoding: .utf8).split(separator: "\n")[0].utf8)) as? [String: Any]
        XCTAssertEqual(row?["gold"] as? String, "want")
    }

    /// Code, links, addresses and handles are never checked; the prose around them still is.
    func testCodeLinksAndHandlesAreLeftAlone() {
        func words(_ t: String) -> [String] { WordTokenizer.tokens(in: t).filter { $0.kind == .word }.map(\.text) }
        XCTAssertEqual(words("Run `teh --fixx` and see teh result"), ["Run", "and", "see", "teh", "result"])
        XCTAssertEqual(words("Look:\n```\nlet recieve = mesage\n```\nThen teh rest"), ["Look", "Then", "teh", "rest"])
        XCTAssertEqual(words("Still typing ```\nlet recieve"), ["Still", "typing"])
        XCTAssertEqual(words("call getdata() or prnt(x) now"), ["call", "or", "now"])
        XCTAssertEqual(words("if (recieve == mesage) {\nThat was teh plan"), ["That", "was", "teh", "plan"])
        XCTAssertEqual(words("total = recieve + mesage;"), [])
        XCTAssertEqual(words("$ brew instal typefix"), [])
        XCTAssertEqual(words("Mail @jonnas or see github.com/teh/repo and #typfix"), ["Mail", "or", "see", "and"])
        // prose that only looks a little like code is still checked
        XCTAssertEqual(words("let me know if teh plan works"), ["let", "me", "know", "if", "teh", "plan", "works"])
        XCTAssertEqual(words("Import teh file, then return it"), ["Import", "teh", "file", "then", "return", "it"])
    }

    /// A fix the user picked goes first; picked twice, it is made on its own, even over the table's.
    func testAFixTheUserPickedComesFirst() {
        let engine = Self.engine
        defer { engine.setLearnedFixes([:]) }
        let corrector = Corrector(engine: engine)
        func top(_ text: String, _ word: String) -> (String?, Bool)? {
            guard let issue = engine.issues(in: text).first(where: { $0.word == word }) else { return nil }
            let v = corrector.verdictWithoutLM(for: issue, in: text)
            return (v.suggestions.first, v.autoFixable)
        }
        let table = "That was a wierd day. ", plain = "I like this thnig a lot. "
        XCTAssertEqual(top(table, "wierd")?.0, "weird")
        engine.setLearnedFixes(["wierd": LearnedFix(fix: "wired", times: 1), "thnig": LearnedFix(fix: "thong", times: 1)])
        XCTAssertEqual(top(table, "wierd")?.0, "wired")
        XCTAssertEqual(top(table, "wierd")?.1, false)
        XCTAssertEqual(top(plain, "thnig")?.0, "thong")
        XCTAssertEqual(top(plain, "thnig")?.1, false)
        engine.setLearnedFixes(["wierd": LearnedFix(fix: "wired", times: 2), "thnig": LearnedFix(fix: "thong", times: 2)])
        XCTAssertEqual(top(table, "wierd")?.0, "wired")
        XCTAssertEqual(top(table, "wierd")?.1, true)
        XCTAssertEqual(top(plain, "thnig")?.0, "thong")
        XCTAssertEqual(top(plain, "thnig")?.1, true)
        XCTAssertEqual(top("This thnig is odd. ", "thnig")?.0, "thong")
    }

    /// A name the text uses more than once is offered for a typo of it, and is never changed on its own.
    func testWordsFromTheDocument() {
        let corrector = Corrector(engine: Self.engine)
        let text = "Quorvix fixes typos. I built Quorvix last year, and Qourvix runs on my Mac. "
        let typo = Self.engine.issues(in: text).first { $0.word == "Qourvix" }
        XCTAssertEqual(typo.map { corrector.verdictWithoutLM(for: $0, in: text).suggestions.first }, "Quorvix")
        let term = Self.engine.issues(in: text).first { $0.word == "Quorvix" }
        XCTAssertEqual(term?.documentTerm, true)
        XCTAssertEqual(term.map { corrector.verdictWithoutLM(for: $0, in: text).autoFixable }, false)
        // once is not enough, and a known misspelling never counts, however often it is typed
        XCTAssertNil(Self.engine.issues(in: "I built Quorvix. Qourvix runs well. ").first { $0.word == "Qourvix" }?
            .candidates.first { $0.source == .document })
        XCTAssertTrue(Self.engine.issues(in: "I recieve it. You recieve it. They recieve it. ")
            .allSatisfy { !$0.documentTerm && !$0.candidates.contains { $0.source == .document } })
    }

    /// A word only Danish knows, one slip from a common English word, is a typo in an English sentence, and a
    /// word in a Danish sentence stays as it is.
    func testDanishLookingSlipsInEnglish() {
        func flag(_ text: String, _ word: String) -> Flag? {
            Self.engine.issues(in: text).first { $0.word == word }?.flag
        }
        XCTAssertEqual(flag("It will eb fine, don't worry.", "eb"), .unknown)
        XCTAssertEqual(flag("This is my frist try at it.", "frist"), .unknown)
        XCTAssertEqual(flag("The bulid failed again today.", "bulid"), .unknown)
        XCTAssertNil(flag("Jeg har en frist på fredag.", "frist"))
        XCTAssertNil(flag("Vi skal lige have et møde om det.", "skal"))
    }

    /// "her" is as English as it is Danish, so it does not turn a short English sentence Danish.
    func testHerDoesNotMakeASentenceDanish() {
        XCTAssertEqual(Self.engine.issues(in: "Doesn't Mary realizethat Tom loves her?").map(\.word), ["realizethat"])
        XCTAssertEqual(Self.engine.issues(in: "Tom carried Mary's suitcsse for her.").map(\.word), ["suitcsse"])
    }

    func testGrammarRules() {
        XCTAssertEqual(fixed("I want a apple and an car."), "I want an apple and a car.")
        XCTAssertEqual(fixed("The the house is big."), "The house is big.")
        XCTAssertEqual(fixed("I dont know if youre right."), "I don't know if you're right.")
        XCTAssertEqual(fixed("I has a car and she don't care."), "I have a car and she doesn't care.")
        XCTAssertEqual(fixed("There is many people here."), "There are many people here.")
    }

    func testGrammarLeavesCorrectTextAlone() {
        for text in ["Tom and I are friends.", "He's been looking for for ages.", "It cost her her job.",
                     "Make a U-turn.", "She has a unique idea and an hour.", "Does she have a car?",
                     "What Tom gave you was bad advice.", "Plan A is fine.", "World War I is over.",
                     "Jeg har en hund og den er sød."] {
            XCTAssertEqual(Self.engine.grammarIssues(in: text).map(\.word), [], text)
        }
    }

    /// Two words that only go together when one was mixed up.
    func testMixedUpPairs() {
        XCTAssertEqual(fixed("Its a nice day and its not over."), "It's a nice day and it's not over.")
        XCTAssertEqual(fixed("Its hard to say, but its true."), "It's hard to say, but it's true.")
        XCTAssertEqual(fixed("Your welcome."), "You're welcome.")
        XCTAssertEqual(fixed("Your not serious."), "You're not serious.")
        XCTAssertEqual(fixed("You should of told me."), "You should have told me.")
        XCTAssertEqual(fixed("Can you borrow me a pen?"), "Can you lend me a pen?")
        XCTAssertEqual(fixed("This shoes are too small."), "These shoes are too small.")
        XCTAssertEqual(fixed("I have lived here since two years."), "I have lived here for two years.")
        XCTAssertEqual(fixed("She has already went home."), "She has already gone home.")
        XCTAssertEqual(fixed("The phone has rang twice."), "The phone has rung twice.")
        XCTAssertEqual(fixed("Everyone are happy."), "Everyone is happy.")
        XCTAssertEqual(fixed("I look forward to hear from you."), "I look forward to hearing from you.")
        XCTAssertEqual(fixed("He is married with my cousin."), "He is married to my cousin.")
        // may be meant: suggested, not fixed
        let than = Self.engine.grammarIssues(in: "She is better then me.")
        XCTAssertEqual(than.map(\.fixed), ["than"])
        XCTAssertEqual(than.map(\.autoFixable), [false])
    }

    func testMixedUpPairsLeaveCorrectTextAlone() {
        for text in ["The dog wagged its tail.", "The company has its own rules.", "I like your new car.", "It's better than nothing.",
                     "You could of course ask.", "If you feel better then you should go.", "I felt better, then I left.",
                     "Your so-called friend called.", "I feel better then.", "Its hard shell protects it.", "Its true meaning is lost.", "Your always-on phone rang.",
                     "He gave your A levels a look.", "Read your welcome letter.", "Can I borrow your pen?",
                     "I have lived here since two years ago.", "This is fine.", "These people are kind.", "This class has rules.",
                     "Tom and everyone are here.", "I have made a cake.", "They have saw blades.", "We had come home.", "He has proved it.", "I look forward to work.", "She is married with two kids.", "Did everyone have fun?"] {
            XCTAssertEqual(Self.engine.grammarIssues(in: text).filter { $0.kind == .mixup }.map(\.word), [], text)
        }
    }

    func testExtraWords() {
        let e = Self.engine
        for w in ["snuck", "barebones", "telenovelas", "config", "webhooks", "GitHub", "github", "macOS", "btw", "JSON"] {
            XCTAssertNotNil(e.validSimple(w, pDa: 0), w)
        }
        XCTAssertEqual(e.productCase("github"), "GitHub")
        XCTAssertEqual(e.productCase("Macos"), "macOS")
        XCTAssertNil(e.productCase("npm"))
        XCTAssertNil(e.productCase("GITHUB"))
        let caps = e.capitalIssues(in: "see github.com and @github or github", atTextStart: false)
        XCTAssertEqual(caps.map(\.fixed), ["GitHub"])
    }

    func testLanguagePlan() {
        let choice = LanguageChoice(main: "en", others: ["da"])
        let plan = SentenceLanguages.plan(
            "I have a meeting tomorrow at ten. Jeg har et møde i morgen med min kollega. Ich habe morgen ein Treffen mit meinem Kollegen.",
            choice: choice).map(\.language)
        XCTAssertEqual(plan, [.english, .danish, .skip])
        let withGerman = SentenceLanguages.plan("Ich habe morgen ein Treffen mit meinem Kollegen.",
                                                choice: LanguageChoice(main: "en", others: ["da", "de"])).map(\.language)
        XCTAssertEqual(withGerman, [.other("de")])
    }

    private func capitals(_ text: String) -> [String] {
        Self.engine.capitalIssues(in: text, atTextStart: true).map { "\($0.word)>\($0.fixed)" }
    }

    func testTyposAreNotCapitalised() {
        // a typo is the spell check's job, however much it looks like a name
        for text in ["We wil go there soon.", "It usd to be fine.", "A highly efficient methof of work.",
                     "This is the thrid time.", "We need a profesionel person.",
                     "It works. nessecary things first and more.", "It works. tahnks to you and more."] {
            XCTAssertEqual(capitals(text), [], text)
        }
        XCTAssertEqual(capitals("I went to london and berlin on monday."), ["london>London", "berlin>Berlin", "monday>Monday"])
        XCTAssertEqual(capitals("We went from the usa to nasa."), ["usa>USA", "nasa>NASA"])
        XCTAssertEqual(capitals("Jeg er ike glad."), [])
        XCTAssertEqual(capitals("Vi fik fat på mette i går."), [])
    }

    func testValidWordsStillGetTheirCapital() {
        XCTAssertEqual(capitals("it went well. then we left the house."), ["it>It", "then>Then"])
        XCTAssertEqual(capitals("i think i'm late."), ["i>I", "i'm>I'm"])
    }

    func testDanishTextKeepsItsSmallLetters() {
        for text in ["Tak for i dag, it was really nice to see everyone.",
                     "Prisen er 1.299 kr. inkl. moms, see the invoice.",
                     "I dag er det torsdag, den 5. september 2013.",
                     "Vi ses i morgen kl. otte hos Peter."] {
            XCTAssertEqual(capitals(text), [], text)
        }
    }

    func testPeriodsThatDoNotEndASentence() {
        let e = Self.engine
        let text = "Vi ses den 5. september kl. otte. Det er fint."
        let ns = text as NSString
        let september = ns.range(of: "september")
        XCTAssertEqual(ns.substring(with: SpellEngine.sentenceRange(around: september, in: ns)), "Vi ses den 5. september kl. otte.")
        XCTAssertFalse(e.sentenceStarts(in: text, atTextStart: true).contains(september.location))
        XCTAssertTrue(e.sentenceStarts(in: text, atTextStart: true).contains(ns.range(of: "Det").location))
        // a number or an abbreviation can end a sentence when a capital follows
        XCTAssertTrue(e.sentenceStarts(in: "It ended in 2013. Then we left.", atTextStart: true)
            .contains(("It ended in 2013. Then we left." as NSString).range(of: "Then").location))
    }

    func testCodeLinesGetNoCapitals() {
        for text in ["const user = await load(id)", "let x = 5;", "git commit -m fix", "kubectl get pods --all",
                     "open ./build/index.html please", "go to http://localhost:3000 and see"] {
            XCTAssertEqual(capitals(text), [], text)
            XCTAssertEqual(Self.engine.sentenceStarts(in: text, atTextStart: true), [], text)
        }
        XCTAssertEqual(capitals("npm install react now"), [])
        // one code line among prose leaves the prose checked
        XCTAssertEqual(capitals("it went well and we left.\nnpm install react now"), ["it>It"])
        // an address leaves the first word alone, but not a name or an "i"
        XCTAssertEqual(capitals("send it to example.dk and i will tell london"), ["i>I", "london>London"])
    }

    func testNamesAreOfferedForWordsThatMayBeTypos() {
        let e = Self.engine
        XCTAssertTrue(e.candidates(for: "luke").contains { $0.word == "Luke" && $0.source == .name })
        XCTAssertTrue(e.candidates(for: "usd").contains { $0.word == "USD" && $0.source == .name })
        XCTAssertTrue(e.candidates(for: "usd").contains { $0.word == "used" })
        // without the model nothing can tell them apart, so nothing is changed on its own
        let issue = e.issues(in: "We paid 500 usd for it.").first { $0.word == "usd" }
        XCTAssertEqual(issue.map { Ranker.verdict($0, tuning: Tuning(), lm: nil, lmOriginal: nil, capitalisedMidSentence: false).autoFixable }, false)
    }

    func testMisspellingTable() {
        let e = Self.engine
        XCTAssertGreaterThan(e.misspellings.count, 300)
        for (typo, fix) in e.misspellings {
            XCTAssertFalse(e.validEN(typo), "\(typo) is a word")
            XCTAssertEqual(e.classify(typo, sentence: "I think it is \(typo) and we can all see that.", followedByPeriod: false).0, .unknown, typo)
            for part in fix.split(separator: " ") {
                XCTAssertNotNil(e.validSimple(String(part), pDa: 0), "\(fix) is not a word")
            }
        }
        XCTAssertEqual(e.issues(in: "I will definatly go.").first?.candidates.first { $0.source == .known }?.word, "definitely")
    }

    func testMisspellingTableDecidesTheRanking() {
        let e = Self.engine
        let c = Corrector(engine: e)
        for (text, word, fix) in [("I will definatly go.", "definatly", "definitely"), ("We have alot of time.", "alot", "a lot")] {
            let issue = e.issues(in: text).first { $0.word == word }!
            let v = c.verdictWithoutLM(for: issue, in: text)
            XCTAssertEqual(v.suggestions.first, fix)
            XCTAssertTrue(v.autoFixable)
        }
    }

    func testMidSentenceCapitalIsANameWithoutTheModel() {
        let e = Self.engine
        let c = Corrector(engine: e)
        let text = "I opened Vantrix again today."
        let issue = e.issues(in: text).first { $0.word == "Vantrix" }!
        XCTAssertFalse(c.verdictWithoutLM(for: issue, in: text).autoFixable)
    }

    // MARK: words the tokenizer and the validity check used to miss

    func testWordsJoinedByAStopAreCheckedOneByOne() {
        func words(_ t: String) -> [String] { WordTokenizer.tokens(in: t).filter { $0.kind == .word }.map(\.text) }
        XCTAssertEqual(words("test,without delay"), ["test", "without", "delay"])
        XCTAssertEqual(words("a sentence.And more"), ["a", "sentence", "And", "more"])
        XCTAssertEqual(words("3,50 a,b don;t we;re example.com/a,b README.md node.js"), [])
        XCTAssertEqual(Self.engine.issues(in: "Please read the test,withuot delay.").map(\.word), ["withuot"])
    }

    /// Danish: no present-tense -r after a modal verb or the infinitive "at".
    func testDanishWordsRunTogether() {
        let c = Corrector(engine: Self.engine)
        func fixes(_ word: String) -> DanishVerdict {
            let text = "Det var en lang \(word) dag."
            let r = (text as NSString).range(of: word)
            return c.danishVerdict(word: word, range: r, in: text, guesses: [], useLM: false)
        }
        XCTAssertTrue(Self.engine.danishSplits("gangi").contains("gang i"))
        XCTAssertTrue(Self.engine.danishSplits("sagdeat").contains("sagde at"))
        XCTAssertTrue(fixes("sagdeat").suggestions.contains("sagde at"))
        XCTAssertFalse(fixes("gangi").autoFixable)
        // compounds are one word in Danish: no split without a short, common word
        XCTAssertFalse(Self.engine.danishSplits("hjemmeopgave").contains("hjemme opgave"))
    }

    func testDanishVerbAfterModalOrAt() {
        func fixes(_ text: String) -> [String] {
            Self.engine.grammarIssues(in: text).filter { $0.kind == .agreement }.map { "\($0.word)>\($0.fixed)" }
        }
        XCTAssertEqual(fixes("Jeg vil gerne spiser med dig i aften."), ["spiser>spise"])
        XCTAssertEqual(fixes("Det er svært at køber en bolig i dag."), ["køber>købe"])
        XCTAssertEqual(fixes("Vi skal ikke går hjem endnu, synes jeg."), ["går>gå"])
        XCTAssertEqual(fixes("Hun kan har ret i det hun siger."), ["har>have"])
        for text in ["Jeg vil gerne spise med dig i aften.", "Tom tror at kvinder altid fortæller alt til deres venner.",
                     "Klag ikke over at roser har torne.", "Kan biler flyve i fremtiden?", "Jeg håber at der er plads.",
                     "Han sagde at lærer Hansen var syg."] {
            XCTAssertEqual(fixes(text), [], text)
        }
    }

    func testSpacesAndStopsTypedWrong() {
        func slips(_ text: String) -> [String] {
            Self.engine.grammarIssues(in: text).filter { $0.kind == .punctuation }.map { "\($0.word)>\($0.fixed)\($0.autoFixable ? "!" : "")" }
        }
        XCTAssertEqual(slips("I like it , but not much."), ["it ,>it,!"])
        XCTAssertEqual(slips("Is that so ? Yes ."), ["so ?>so?!"])
        XCTAssertEqual(slips("We bought milk and bread . Then we left."), ["bread .>bread.!"])
        // the stop typed after the space instead of before it
        XCTAssertEqual(slips("We went to the store ,and bought milk."), ["store ,>store, !"])
        XCTAssertEqual(slips("I am not sure .maybe it is."), ["sure .>sure. !"])
        XCTAssertEqual(slips("What do you think ?is it good"), ["think ?>think? !"])
        XCTAssertEqual(slips("Yes,, but later."), ["Yes,,>Yes,!"])
        XCTAssertEqual(slips("Put the  cat out."), ["the  cat>the cat"])
        XCTAssertEqual(slips("Jeg kommer , men senere."), ["kommer ,>kommer,!"])
        // style, smileys, ellipses, code and words typed twice are left alone
        for text in ["It ended.  Then more.", "Great :) see you", "Well ... maybe", "Wait... what?", "x = a ,b;",
                     "the  the end", "Done .", "open the .env file", "it lives in .gitignore now",
                     "make it red !important please"] {
            XCTAssertEqual(slips(text), [], text)
        }
        // a lone period ends a command too: found, never fixed unasked
        XCTAssertEqual(slips("git add . and then commit"), ["add .>add."])
        XCTAssertEqual(slips("then run cp file . again"), ["file .>file."])
    }

    func testMissingSpaceAfterAStop() {
        func fixes(_ text: String) -> [String] {
            Self.engine.grammarIssues(in: text).filter { $0.kind == .spacing }.map { "\($0.word)>\($0.fixed)\($0.autoFixable ? "!" : "")" }
        }
        // fixed unasked once the second word is finished and it reads as prose
        XCTAssertEqual(fixes("I saw it,and it was good."), ["it,and>it, and!"])
        XCTAssertEqual(fixes("What do you think?is it good"), ["think?is>think? Is!"])
        XCTAssertEqual(fixes("How are you today?i am fine"), ["today?i>today? I!"])
        XCTAssertEqual(fixes("I was there yesterday.It was nice."), ["yesterday.It>yesterday. It!"])
        XCTAssertEqual(fixes("This is a sentence.And so is this."), ["sentence.And>sentence. And!"])
        XCTAssertEqual(fixes("Thanks for the help.see you tomorrow"), ["help.see>help. See!"])
        XCTAssertEqual(fixes("She said it was fine.then she left"), ["fine.then>fine. Then!"])
        XCTAssertEqual(fixes("It works well.not all the time"), ["well.not>well. Not!"])
        // still being typed, or values rather than prose: suggested only
        XCTAssertEqual(fixes("I like red,green"), ["red,green>red, green"])
        XCTAssertEqual(fixes("Pick Red,Green here."), ["Red,Green>Red, Green"])
        XCTAssertEqual(fixes("thanks for the help.see"), ["help.see>help. See"])
        for text in ["red,green,blue here", "See e.g. this and node.js too.", "It costs 3,50 today.", "let a,b = pair;",
                     "Set user.name and user.email first.", "Go to notion.so or about.me today.",
                     "Call promise.then(done) here.", "Check data.all and list.some first.", "etc.and so on"] {
            XCTAssertEqual(fixes(text), [], text)
        }
    }

    func testANewLineStartsASentence() {
        XCTAssertEqual(capitals("Hi Tom,\nthanks for the mail today.\nsee you on Friday"), ["thanks>Thanks", "see>See"])
        // a list of single words, a command and a line of code are not sentences
        XCTAssertEqual(capitals("Shopping:\nmilk\neggs\nbrown bread\nnpm install react now\nlet x = 5;"), [])
        // a typo that starts a line that reads as a sentence gets its capital with the fix
        let starts = Self.engine.sentenceStarts(in: "Hi Tom,\nthakns for the mail\nmilk", atTextStart: true)
        XCTAssertEqual(starts.sorted(), [0, 8])
    }

    func testContractionTypedWithTheWrongKey() {
        XCTAssertEqual(fixed("I don;t know what to do."), "I don't know what to do.")
        XCTAssertEqual(fixed("I;m here and we;re fine."), "I'm here and we're fine.")
        XCTAssertEqual(fixed("I can,t do it today."), "I can't do it today.")
    }

    func testApostropheInTheWrongPlace() {
        let e = Self.engine
        XCTAssertEqual(e.issues(in: "I did'nt see it.").first?.candidates.first?.word, "didn't")
        XCTAssertEqual(e.issues(in: "She does'nt care.").first?.candidates.first?.word, "doesn't")
        XCTAssertEqual(e.issues(in: "Peter's car, the USA's plan and O'Brien at five o'clock.").map(\.word), [])
    }

    private func verdict(_ word: String, in text: String) -> Verdict? {
        let e = Self.engine
        guard let issue = e.issues(in: text).first(where: { $0.word == word }) else { return nil }
        return Corrector(engine: e).verdictWithoutLM(for: issue, in: text)
    }

    func testShiftHeldTooLong() {
        XCTAssertEqual(verdict("HEllo", in: "HEllo there my friend.")?.suggestions.first, "Hello")
        XCTAssertEqual(verdict("HEllo", in: "HEllo there my friend.")?.autoFixable, true)
        XCTAssertEqual(verdict("THe", in: "I went to THe store.")?.suggestions.first, "The")
        XCTAssertEqual(verdict("THe", in: "I went to THe store.")?.autoFixable, false)
        XCTAssertEqual(Self.engine.issues(in: "We have IDs and PCs here.").map(\.word), [])
    }

    func testWordsInCapitals() {
        XCTAssertEqual(verdict("TEH", in: "TEH BEST DAY EVER.")?.suggestions.first, "THE")
        XCTAssertEqual(verdict("MEETNG", in: "The MEETNG is at noon.")?.suggestions.first, "MEETING")
        XCTAssertEqual(verdict("MEETNG", in: "The MEETNG is at noon.")?.autoFixable, false)
        XCTAssertEqual(Self.engine.issues(in: "We need NASA and IBM and the FBI here.").map(\.word), [])
    }

    func testOnePartOfAHyphenatedWord() {
        XCTAssertEqual(verdict("well-knwon", in: "It is well-knwon that this is fine.")?.suggestions.first, "well-known")
        XCTAssertEqual(verdict("state-of-teh-art", in: "This is state-of-teh-art work.")?.suggestions.first, "state-of-the-art")
    }

    func testWordBrokenByAStraySpace() {
        let e = Self.engine
        XCTAssertEqual(e.issues(in: "I was at wo rk today.").map(\.word), ["wo rk"])
        XCTAssertEqual(verdict("wo rk", in: "I was at wo rk today.")?.suggestions, ["work"])
        XCTAssertEqual(verdict("wo rk", in: "I was at wo rk today.")?.autoFixable, false)
        XCTAssertEqual(e.issues(in: "We went in to the house to get an other one.").map(\.word), [])
    }

    func testMissingSpaceStaysTheTopChoice() {
        for (typo, gold) in [("wantto", "want to"), ("inthe", "in the"), ("fromthe", "from the"), ("prettysure", "pretty sure")] {
            XCTAssertEqual(verdict(typo, in: "I think \(typo) this is fine.")?.suggestions.first, gold)
        }
        // as likely a missing space as a typo: never changed by itself
        XCTAssertEqual(verdict("adebatable", in: "This is adebatable point.")?.autoFixable, false)
    }

    func testTextSentencesFindsTheSameSentencesAsTheScan() {
        let text = "One sentence here. Dr. Smith went home! What now?\nA new line, and e.g. this. The end"
        let ns = text as NSString
        let sentences = TextSentences(ns)
        for t in WordTokenizer.tokens(in: text) {
            XCTAssertEqual(sentences.range(around: t.range), SpellEngine.sentenceRange(around: t.range, in: ns), t.text)
        }
    }

    func testDanishMisspellingTableIsSound() {
        let e = Self.engine
        XCTAssertGreaterThan(e.danishMisspellings.count, 400)
        for (typo, fix) in e.danishMisspellings {
            XCTAssertEqual(typo, typo.lowercased())
            XCTAssertFalse(e.validEN(typo), "\(typo) is an English word")
            for part in fix.split(separator: " ") {
                XCTAssertTrue(e.validDA(String(part)), "\(fix) is not a word")
            }
        }
        XCTAssertEqual(e.knownDanishMisspelling("egenlig", atSentenceStart: false), "egentlig")
        XCTAssertEqual(e.knownDanishMisspelling("Idag", atSentenceStart: true), "I dag")
        XCTAssertNil(e.knownDanishMisspelling("Ike", atSentenceStart: false))  // a name
        XCTAssertNil(e.knownDanishMisspelling("IKE", atSentenceStart: true))
    }

    func testNoCapitalAfterADanishAbbreviation() {
        let e = Self.engine
        XCTAssertEqual(e.capitalIssues(in: "Opløs bagepulveret i 1 spsk. vand og rør rundt.", atTextStart: true).map(\.word), [])
        XCTAssertEqual(e.capitalIssues(in: "Det kostede 5 kr. inkl. moms i butikken.", atTextStart: true).map(\.word), [])
        XCTAssertEqual(e.capitalIssues(in: "It is ok. then we can go home.", atTextStart: true).map(\.word), ["then"])
    }

    // MARK: the index kept between launches

    private func candidates(_ e: SpellEngine) -> [[String]] {
        ["recieve", "tomorow", "wantto", "hte", "definately", "quesiton", "nite", "fone"].map { w in e.candidates(for: w).map(\.word) }
    }

    func testTheIndexFromTheFileMatchesAFreshOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("typefix-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let inMemory = try SpellEngine(cacheDirectory: nil)
        let built = try SpellEngine(cacheDirectory: folder)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let date = try files[0].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let mapped = try SpellEngine(cacheDirectory: folder)
        XCTAssertEqual(try files[0].resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date, "read, not written again")
        for e in [built, mapped] {
            XCTAssertEqual(candidates(e), candidates(inMemory))
            XCTAssertTrue(e.names.contains("tom"))
            XCTAssertTrue(e.daNames.contains("søren"))
            XCTAssertTrue(e.acronyms.contains("nasa"))
            XCTAssertFalse(e.names.contains("definately"))
        }
    }

    func testADamagedIndexFileIsReplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("typefix-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try SpellEngine(cacheDirectory: folder)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let size = try Data(contentsOf: file).count
        try Data("not an index".utf8).write(to: file)
        let e = try SpellEngine(cacheDirectory: folder)
        XCTAssertEqual(try Data(contentsOf: file).count, size)
        XCTAssertEqual(e.candidates(for: "recieve").first?.word, "receive")
    }

    func testAnIndexFileWithImpossibleCountsIsReplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("typefix-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("words.txt")
        try Data("word".utf8).write(to: source)
        let contents = EngineIndex.Contents(symspell: [(1, 2)], phonetic: [(3, 4)], names: [5], danishNames: [6], acronyms: [7])
        var builds = 0
        let open = { EngineIndex.open(directory: folder, sources: [source]) { builds += 1; return contents } }
        _ = open()
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "bin" })
        let good = try Data(contentsOf: file)
        // too large for an Int, large enough to overflow the sums, more than the file holds, and not adding up
        for (n, count) in [UInt64.max, UInt64(Int.max), UInt64(1) << 61, 1000, 3].enumerated() {
            var bad = good
            withUnsafeBytes(of: count) { bad.replaceSubrange(16..<24, with: $0) }  // the first count in the header
            try bad.write(to: file)
            let index = open()
            XCTAssertEqual(withExtendedLifetime(index) { index.names.hashes.first }, 5, "count \(count)")
            XCTAssertEqual(builds, n + 2, "count \(count)")
            XCTAssertEqual(try Data(contentsOf: file), good, "count \(count)")
        }
    }

    func testAFileNameWithACapitalExtensionIsLeftAlone() {
        func tokens(_ text: String) -> [String] { WordTokenizer.tokens(in: text).map(\.text) }
        XCTAssertEqual(tokens("open recieve.TXT now"), ["open", "recieve.TXT", "now"])
        XCTAssertEqual(WordTokenizer.kind(of: "recieve.TXT"), .skip)
        XCTAssertEqual(Self.engine.issues(in: "Please open recieve.TXT before continuing.").map(\.word), [])
        XCTAssertEqual(tokens("end of sentence.And more"), ["end", "of", "sentence", "And", "more"])
    }
}
