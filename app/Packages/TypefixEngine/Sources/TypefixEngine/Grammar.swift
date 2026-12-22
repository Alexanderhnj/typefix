import Foundation

/// A small grammar slip found by a fixed rule, not by the LM: a repeated word, "a" before a vowel sound,
/// or a contraction typed without its apostrophe. Shown as a yellow fix, like a missing capital.
public struct GrammarIssue: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case repeated    // "the the" -> "the"
        case article     // "a apple" -> "an apple", "an car" -> "a car"
        case apostrophe  // "dont" -> "don't", "im" -> "I'm"
        case agreement   // "I has" -> "I have", "she don't" -> "she doesn't", "there is many" -> "are"
        case spacing     // "test,without" -> "test, without"
        case mixup       // "its a" -> "it's", "your welcome" -> "you're", "should of" -> "have", "better then me" -> "than"
        case punctuation // "word ," -> "word,", "the  cat" -> "the cat", "yes,, but" -> "yes, but"
    }
    public let range: NSRange  // UTF-16, in the checked text; a repeated word covers both words
    public let word: String    // the text in `range` as typed
    public let fixed: String
    public let kind: Kind
    public let autoFixable: Bool
}

extension SpellEngine {
    /// Words that are fine twice in a row ("I had had enough", "that that", "bye bye").
    static let doubledOK: Set<String> = [
        "had", "that", "is", "do", "did", "bye", "very", "so", "really", "no", "yes", "ha", "haha", "blah",
        "knock", "ho", "la", "na", "ta", "tut", "chop", "cha", "yada", "boo", "go", "now", "well", "oh", "ah",
        "hey", "please", "more", "many", "far", "long", "again", "over", "round", "on", "off", "out", "up", "down",
        "by", "can", "wait", "hurry", "come", "bang", "pop", "tick", "tock", "ding", "dong", "hip", "ring",
        "boom", "never", "little", "too", "much", "fast", "slowly", "only", "what", "why", "who", "here", "there",
        "you", "baby", "check", "test", "one", "two", "ok", "okay", "yeah", "yay", "wow", "woo", "nom",
        "mm", "hmm", "uh", "um", "er", "huh", "lol", "meow", "woof", "quack", "toot", "beep", "honk",
        "for", "her", "in", "this", "him", "it", "me", "us", "them",  // "looking for for ages", "cost her her job"
    ]
    /// Doubled words that are always a slip, so they are fixed in auto mode.
    static let doubledAuto: Set<String> = [
        "the", "a", "an", "to", "of", "and", "i", "we", "they", "he", "she", "with", "be", "was", "are", "my",
        "your", "our", "their", "his", "from", "or", "but", "will", "would", "have", "has", "been", "am", "were",
        "into", "than", "its", "it's", "i'm", "don't",
    ]
    /// After these, "a" is a letter or a label, not the article ("plan a or b", "vitamin a and c").
    static let notAfterArticle: Set<String> = [
        "and", "or", "of", "in", "on", "at", "as", "is", "are", "was", "were", "if", "it", "its", "an", "a", "the",
        "to", "up", "out", "off", "until", "unless", "into", "onto", "upon", "over", "under", "after", "even",
        "also", "only", "nor", "i", "am", "any", "each", "every", "other", "our", "own", "else", "etc",
    ]
    /// "h" words where the h is silent: "an hour", "an honest".
    static let silentH = ["hour", "honest", "honor", "honour", "heir"]

    /// Contractions people type without the apostrophe. Words that are also English words ("cant",
    /// "wont", "ill", "were", "well", "lets", "its") are not here, or only after a pronoun (see below).
    static let apostrophes: [String: String] = [
        "dont": "don't", "doesnt": "doesn't", "didnt": "didn't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "hasnt": "hasn't", "havent": "haven't", "hadnt": "hadn't",
        "couldnt": "couldn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't", "mustnt": "mustn't",
        "neednt": "needn't", "mightnt": "mightn't", "aint": "ain't", "im": "I'm", "ive": "I've",
        "youre": "you're", "youve": "you've", "youll": "you'll", "youd": "you'd", "theyre": "they're",
        "theyve": "they've", "theyll": "they'll", "theyd": "they'd", "weve": "we've", "hes": "he's",
        "shes": "she's", "itll": "it'll", "thats": "that's", "whats": "what's", "wheres": "where's",
        "theres": "there's", "heres": "here's", "whos": "who's", "hows": "how's", "wouldve": "would've",
        "couldve": "could've", "shouldve": "should've", "mightve": "might've", "mustve": "must've",
        "yall": "y'all", "oclock": "o'clock", "whatre": "what're", "thatll": "that'll", "wholl": "who'll",
    ]
    /// Real words that are a contraction after a subject: "I cant go", "it wont work".
    static let apostrophesAfterSubject: [String: String] = ["cant": "can't", "wont": "won't"]
    static let subjects: Set<String> = [
        "i", "you", "we", "they", "he", "she", "it", "that", "this", "there", "who", "which", "people", "someone",
        "somebody", "nobody", "everyone", "everybody", "anyone", "anybody", "one", "what", "things", "thing",
    ]

    /// What can come before a contraction's apostrophe, for one typed with the key next to it: "don;t", "I,m".
    static let contractionBases: Set<String> = [
        "don", "doesn", "didn", "isn", "aren", "wasn", "weren", "hasn", "haven", "hadn", "can", "couldn", "wouldn",
        "shouldn", "won", "mustn", "i", "you", "we", "they", "he", "she", "it", "that", "there", "who", "what", "let",
    ]
    static let contractionEnds: Set<String> = ["t", "m", "s", "d", "re", "ve", "ll"]

    /// The verb form a subject pronoun takes: "I has" -> "have". Only forms that are never right after the
    /// pronoun (in standard English); "were" stays out because "if he were" is right.
    static let agreeing: [String: [String: String]] = {
        let plural: [String: String] = [
            "is": "are", "has": "have", "was": "were", "does": "do", "doesn't": "don't", "isn't": "aren't",
            "wasn't": "weren't", "hasn't": "haven't", "goes": "go", "am": "are",
        ]
        var map: [String: [String: String]] = [:]
        for p in ["you", "we", "they"] { map[p] = plural }
        map["i"] = ["is": "am", "are": "am", "has": "have", "does": "do", "doesn't": "don't", "hasn't": "haven't",
                    "goes": "go"]
        let single: [String: String] = [
            "are": "is", "have": "has", "do": "does", "don't": "doesn't", "aren't": "isn't", "weren't": "wasn't",
            "haven't": "hasn't", "go": "goes", "am": "is",
        ]
        for p in ["he", "she", "it"] { map[p] = single }
        return map
    }()
    /// Common verbs whose -s form is easy to drop or add: "she want" -> "wants", "they wants" -> "want".
    /// Suggested, not fixed automatically.
    static let commonVerbs = [
        "want", "need", "like", "know", "think", "say", "make", "take", "get", "come", "look", "work", "seem", "feel",
        "try", "use", "live", "love", "mean", "keep", "give", "tell", "ask", "play", "call", "move", "help", "start",
        "show", "hear", "agree", "understand", "believe", "remember", "hope", "write", "eat", "drink", "speak",
        "send", "buy", "pay", "leave", "bring", "sound", "look", "happen", "matter", "cost", "become", "find",
    ]
    /// Before a pronoun these make the next verb a plain form: "does she have", "let it go", "made him go".
    static let beforeBareVerb: Set<String> = [
        "do", "does", "did", "will", "would", "can", "could", "shall", "should", "may", "might", "must", "let",
        "lets", "let's", "make", "makes", "made", "making", "help", "helps", "helped", "see", "saw", "watch",
        "watched", "hear", "heard", "have", "has", "had", "having", "why", "how", "where", "when", "what", "if",
        "wish", "that", "as", "to", "not", "doesn't", "don't", "didn't", "won't", "wouldn't", "can't", "couldn't",
        "shouldn't", "mustn't", "whether", "lest", "unless", "suppose", "rather", "felt", "feel", "notice",
        "noticed", "bid", "seeing", "watching", "hearing", "letting", "insist", "insists", "insisted", "demand",
        "demands", "demanded", "suggest", "suggests", "suggested", "recommend", "recommended", "require",
        "required", "request", "requested", "propose", "proposed", "meant", "mean", "means",
    ]
    /// "Part I is", "type I has": a Roman numeral or a label, not the pronoun.
    static let beforeNumeral: Set<String> = [
        "type", "part", "phase", "stage", "level", "class", "grade", "chapter", "act", "book", "volume", "section",
        "article", "war", "schedule", "appendix", "form", "model", "version", "world", "henry", "george", "edward",
        "james", "charles", "william", "richard", "elizabeth", "louis", "mary", "john", "peter", "paul", "leo",
        "pope", "king", "queen", "figure", "table", "item", "unit", "plan", "option", "case", "step", "round",
    ]
    /// Words after which a pronoun starts a clause: "and you was", "I think it have".
    static let clauseStart: Set<String> = [
        "but", "so", "because", "cause", "since", "when", "while", "then", "now", "maybe", "perhaps", "yes", "no",
        "well", "oh", "ok", "okay", "also", "still", "though", "although", "once", "until", "after", "before",
        "where", "think", "know", "guess", "hope", "believe", "said", "says", "sure", "bet", "thought",
        "knew", "hoped", "suppose", "probably", "really", "actually", "honestly", "basically",
    ]
    /// After "its" these are never what something owns: "its a nice day", "its not here", "its been a while".
    static let afterItIs: Set<String> = [
        "a", "an", "the", "not", "been", "going", "gonna", "just", "really", "always", "never", "probably", "actually",
        "called", "because", "about", "like", "all", "so", "too", "here", "there", "my", "your", "his", "her", "our", "their",
        "me", "you", "him", "us", "them", "that", "this", "what", "why", "how", "where", "when", "still", "already", "also",
    ]
    /// These can come before something it owns ("its hard shell"), so what follows has to rule that out: "its hard to".
    static let afterItIsAlone: Set<String> = [
        "okay", "ok", "fine", "raining", "snowing", "nice", "great", "hard", "easy", "possible", "impossible", "important",
        "obvious", "clear", "true", "amazing", "awesome", "crazy", "working", "getting", "coming", "done", "ready", "over",
    ]
    static let endsThePhrase: Set<String> = [
        "to", "that", "when", "if", "but", "and", "because", "for", "now", "today", "again", "how", "what", "right", "with",
        "isn't", "really", "too", "yet", "so", "from", "at", "in", "on",
    ]
    /// The ones that leave no doubt, so the fix is made unasked. The rest are suggested ("its hard shell").
    static let afterItIsAuto: Set<String> = ["a", "an", "the", "not", "been", "going", "gonna", "because", "my", "your"]
    /// After "your": "your not", "your going to". "your a" is a slip too, unless the letter is meant ("your A levels").
    static let afterYouAre: Set<String> = ["not", "a", "an", "the", "going", "gonna", "so", "too", "always", "never", "probably", "really", "doing", "getting", "being", "supposed", "allowed", "sure", "kidding", "joking"]
    static let afterYouAreAuto: Set<String> = ["not", "an", "the", "gonna", "supposed", "allowed", "kidding"]
    static let beforeHave: Set<String> = [
        "should", "could", "would", "must", "might", "shouldn't", "couldn't", "wouldn't", "mustn't", "shouldnt", "couldnt", "wouldnt",
    ]
    static let comparatives: Set<String> = [
        "better", "worse", "more", "less", "fewer", "rather", "bigger", "smaller", "larger", "greater", "higher", "lower",
        "faster", "slower", "quicker", "easier", "harder", "older", "younger", "newer", "longer", "shorter", "taller",
        "stronger", "weaker", "cheaper", "nicer", "earlier", "later", "sooner", "closer", "further", "smarter", "happier",
        "louder", "warmer", "colder", "hotter", "richer", "simpler", "safer", "cleaner", "heavier", "lighter", "wider",
    ]
    /// What follows "than" far more often than it opens a new clause after "then".
    static let afterThan: Set<String> = [
        "i", "me", "you", "he", "him", "she", "her", "we", "us", "they", "them", "it", "the", "a", "an", "my", "your", "his", "our",
        "their", "this", "that", "these", "those", "expected", "ever", "before", "any", "anyone", "anything", "usual", "last",
        "what", "most", "one", "two", "three", "ten", "just", "normal", "average", "others", "other", "nothing",
    ]

    /// Two words that only go together when one of them was mixed up, whatever the rest of the sentence says. The
    /// model finds most of these too, but the rules are there at once and without it.
    func mixedUpPair(_ lw: String, _ next: String, after: String?, before: String?, sentence: String) -> (onNext: Bool, fix: String, sure: Bool)? {
        switch lw {
        case "its":
            // "its so-called", "its very own": something it owns after all
            let alone = Self.afterItIsAlone.contains(next) && after.map { Self.endsThePhrase.contains($0) } != false
            guard Self.afterItIs.contains(next) || alone, after != "own",
                  !(["all", "so", "like", "still"].contains(next) && after == nil) else { return nil }
            return (false, "it's", Self.afterItIsAuto.contains(next))
        case "your":
            if next == "welcome", after == nil || ["to", "and", "but", "in", "here", "anytime", "any", "mate", "buddy"].contains(after!) {
                return (false, "you're", true)
            }
            guard Self.afterYouAre.contains(next), after != "own", !(next == "a" && after == nil) else { return nil }
            return (false, "you're", Self.afterYouAreAuto.contains(next))
        case _ where next == "of" && Self.beforeHave.contains(lw):
            return after == "course" ? nil : (true, "have", after != nil)
        case _ where next == "then" && Self.comparatives.contains(lw):
            // "if you feel better then you should go" is right
            guard let after, Self.afterThan.contains(after), before != "even" || lw != "more",
                  !sentence.split(whereSeparator: { !$0.isLetter && $0 != "'" }).contains(where: { ["if", "when", "once", "until"].contains($0.lowercased()) })
            else { return nil }
            return (true, "than", false)
        case "borrow" where Self.people.contains(next) && (after == nil || ["a", "an", "the", "some", "your", "my", "his", "one", "that", "this", "money"].contains(after!)):
            return (false, "lend", false)
        case "this" where after.map({ ["are", "were", "have", "aren't", "weren't", "don't"].contains($0) }) == true && isPlural(next):
            return (false, "these", false)
        case "these" where after.map({ ["is", "was", "has", "isn't", "wasn't", "doesn't"].contains($0) }) == true
            && !next.hasSuffix("s") && validEN(next) && validEN(next + "s"):
            return (false, "this", false)
        case "everyone", "everybody", "someone", "somebody", "nobody", "anybody", "anyone":
            // "Neither Tom nor anyone are" and "Tom and everyone are" have more than one subject
            guard ["are", "were"].contains(next), before != "and", before != "nor", before != "or" else { return nil }
            return (true, next == "are" ? "is" : "was", false)
        case "to" where before == "forward":
            return Self.lookedForwardTo[next].map { (true, $0, false) }
        case "married" where next == "with":
            guard let after, ["my", "his", "her", "your", "a", "an", "the", "him", "me", "someone", "their", "our"].contains(after) else { return nil }
            return (true, "to", false)
        // "has went", "have already drove"
        case _ where Self.haves.contains(lw) || (Self.betweenHave.contains(lw) && before.map { Self.haves.contains($0) } == true):
            return mixups.participle(ofPast: next).map { (true, $0, false) }
        case "since" where after.map({ Self.spans.contains($0) }) == true && Self.counts.contains(next):
            return (false, "for", false)
        default: return nil
        }
    }

    /// "I look forward to hear from you"
    static let lookedForwardTo = ["hear": "hearing", "see": "seeing", "meet": "meeting", "get": "getting", "read": "reading",
                                  "receive": "receiving", "be": "being", "have": "having", "go": "going", "try": "trying",
                                  "speak": "speaking", "talk": "talking", "start": "starting", "join": "joining"]
    static let haves: Set<String> = ["have", "has", "had", "haven't", "hasn't", "hadn't", "i've", "we've", "you've", "they've"]
    static let betweenHave: Set<String> = ["already", "just", "never", "always", "also", "ever", "finally"]
    static let people: Set<String> = ["me", "us", "him", "them", "you"]
    static let counts: Set<String> = ["a", "an", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                                      "many", "several", "few", "couple"]
    static let spans: Set<String> = ["minute", "minutes", "hour", "hours", "day", "days", "week", "weeks", "month", "months",
                                     "year", "years", "decades", "ages"]

    private func isPlural(_ w: String) -> Bool {
        guard w.count >= 4, w.hasSuffix("s"), !w.hasSuffix("ss") else { return false }
        return validEN(w) && (validEN(String(w.dropLast())) || w.hasSuffix("es") && validEN(String(w.dropLast(2))))
    }

    static let quantities: Set<String> = [
        "many", "several", "both", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "numerous", "countless", "various", "dozens", "hundreds", "thousands", "millions",
    ]

    /// Danish: after a modal verb or the infinitive "at", the verb takes no present-tense -r ("jeg vil spiser" ->
    /// "spise", "at køber" -> "købe"). Words ending in r that are not that verb form are left out.
    static let danishModals: Set<String> = [
        "vil", "skal", "kan", "må", "bør", "tør", "gider", "ville", "skulle", "kunne", "burde", "måtte", "turde",
    ]
    /// Small words that may stand between the modal and its verb ("vil gerne spise", "skal ikke købe").
    static let danishAdverbs: Set<String> = [
        "gerne", "ikke", "også", "lige", "bare", "nok", "altid", "aldrig", "godt", "jo", "da", "vel", "faktisk",
        "snart", "allerede", "heller", "selv", "først", "hellere", "nu", "så", "kun", "virkelig", "stadig",
    ]
    /// Verbs after which "at" starts a clause: "tror at", "sagde at".
    static let danishSayingVerbs: Set<String> = [
        "tror", "troede", "siger", "sagde", "ved", "vidste", "synes", "syntes", "mener", "mente", "håber", "håbede",
        "viser", "viste", "tænker", "tænkte", "fortæller", "fortalte", "skriver", "skrev", "hører", "hørte", "ser",
        "så", "betyder", "betød", "føler", "følte", "lover", "lovede", "glemmer", "glemte", "husker", "huskede",
        "opdager", "opdagede", "forstår", "forstod", "påstår", "påstod", "regner", "antager", "sikrer", "beder",
    ]
    static let danishIrregular: [String: String] = ["har": "have", "er": "være", "gør": "gøre"]
    /// Words ending in r that are not a present-tense verb in this place ("at der", "kan år").
    static let danishNotVerbR: Set<String> = [
        "der", "her", "hvor", "når", "eller", "for", "før", "efter", "over", "under", "mer", "hver", "år", "far",
        "mor", "bror", "ur", "dyr", "tur", "par", "spor", "kor", "smør", "sir", "hr", "nr", "or", "ar", "jer",
    ]

    /// The infinitive for a Danish present-tense verb typed after a modal or "at", or nil.
    func danishInfinitive(_ lw: String) -> String? {
        if let irregular = Self.danishIrregular[lw] { return irregular }
        guard lw.count >= 3, lw.hasSuffix("r"), !Self.danishNotVerbR.contains(lw), validDA(lw) else { return nil }
        let inf = String(lw.dropLast())
        // "spiser" -> "spise", "går" -> "gå": the form without r must be a word, and a verb-like one
        guard validDA(inf), inf.last.map({ "aeiouyæøå".contains($0) }) == true else { return nil }
        return inf
    }

    /// A pronoun followed by a verb form that does not agree with it: (fix, autoFixable).
    func agreementFix(prev: String?, prev2: String? = nil, pronoun: Token, verb: Token, after: String?) -> (String, Bool)? {
        let p = pronoun.text == "I" ? "i" : pronoun.text.lowercased()
        guard pronoun.text == "I" || pronoun.text == p || pronoun.text == p.prefix(1).uppercased() + p.dropFirst(),
              verb.text == verb.text.lowercased() else { return nil }
        let v = verb.text
        if let prev = prev?.lowercased() {
            if Self.beforeBareVerb.contains(prev) || prev.hasSuffix("'d") || prev.hasSuffix("'ll") { return nil }
            if p == "i" && Self.beforeNumeral.contains(prev) { return nil }
            // "Tom and I are", "he and she are"; but "I have a car and she don't care" is two clauses
            if ["and", "or", "nor", "&"].contains(prev) {
                let before = prev2 ?? ""
                let pronouns: Set<String> = ["i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them"]
                if prev2 == nil || pronouns.contains(before.lowercased()) || before.first?.isUppercase == true { return nil }
            }
            // "you" and "it" can be objects ("what Tom gave you was", "doubts about it have"): only at the
            // start of a clause
            if (p == "you" || p == "it") && !Self.clauseStart.contains(prev) { return nil }
        }
        if after == "not" { return nil }  // "he need not go"
        if p == "it", ["are", "have", "do", "go"].contains(v), let after, after == "you" || after == "we" || after == "they" {
            return nil  // "it do you good"? rare; "how it are you" is not English anyway
        }
        if let fix = Self.agreeing[p]?[v] { return (fix, true) }
        // common verbs: suggest only
        if ["he", "she", "it"].contains(p), Self.commonVerbs.contains(v), !["cost"].contains(v) {
            return (Self.thirdPerson(v), false)
        }
        if ["i", "you", "we", "they"].contains(p), v.hasSuffix("s"),
           let base = Self.commonVerbs.first(where: { Self.thirdPerson($0) == v }) {
            return (base, false)
        }
        return nil
    }

    static func thirdPerson(_ v: String) -> String {
        if ["say", "pay", "play", "buy", "stay", "pray"].contains(v) { return v + "s" }
        if v.hasSuffix("y") { return String(v.dropLast()) + "ies" }
        if v.hasSuffix("s") || v.hasSuffix("sh") || v.hasSuffix("ch") || v.hasSuffix("x") || v == "go" || v == "do" {
            return v + "es"
        }
        return v + "s"
    }

    /// Fixed-rule grammar slips in English sentences.
    public func grammarIssues(in text: String) -> [GrammarIssue] {
        let normalized = text.replacingOccurrences(of: "\u{2019}", with: "'")
        let ns = normalized as NSString
        let tokens = WordTokenizer.tokens(in: normalized)
        let sentences = TextSentences(ns)
        var out: [GrammarIssue] = []
        /// The sentence reads as English, judged without the word in question. `loose`: for words that are
        /// not Danish ("dont"), not reading as Danish is enough, so short sentences ("Thats fine.") count.
        func isEnglish(_ r: NSRange, skipping word: String, loose: Bool = false) -> Bool {
            let (pEn, pDa) = sentences.probabilities(around: r, skipping: word, onlyIn: onlyIn)
            return loose ? pDa <= 0.5 : pDa <= 0.35 && pEn >= 0.5
        }
        func isDanish(_ r: NSRange, skipping word: String) -> Bool {
            sentences.probabilities(around: r, skipping: word, onlyIn: onlyIn).1 >= 0.65
        }
        func onlySpaces(_ a: Token, _ b: Token) -> Bool {
            let gap = NSRange(location: NSMaxRange(a.range), length: b.range.location - NSMaxRange(a.range))
            guard gap.length >= 1 else { return false }
            return ns.substring(with: gap).allSatisfy { $0 == " " || $0 == "\u{00A0}" }
        }
        let code = Self.lines(with: Self.codeSigns, in: ns)
        for (i, t) in tokens.enumerated() {
            if code.contains(where: { NSLocationInRange(t.range.location, $0) }) || isPersonal(t.text) { continue }
            if t.kind == .skip, let fix = wrongKeyContraction(t.text), !Self.inCode(t.range, ns),
               isEnglish(t.range, skipping: t.text, loose: true) {
                out.append(GrammarIssue(range: t.range, word: t.text, fixed: fix, kind: .apostrophe, autoFixable: true))
            }
            if i + 1 < tokens.count, let (fix, sure) = missingSpace(t, tokens[i + 1], ns) {
                let r = NSRange(location: t.range.location, length: NSMaxRange(tokens[i + 1].range) - t.range.location)
                out.append(GrammarIssue(range: r, word: ns.substring(with: r), fixed: fix, kind: .spacing, autoFixable: sure))
            }
            if t.kind == .word, let (fix, sure) = sentencesRunTogether(t, ns) {
                out.append(GrammarIssue(range: t.range, word: t.text, fixed: fix, kind: .spacing, autoFixable: sure))
            }
            if t.kind == .word, let p = punctuationSlip(t, next: i + 1 < tokens.count ? tokens[i + 1] : nil, ns) {
                out.append(p)
            }
        }
        var skipNext = false
        // "A" and "I" are skipped as acronyms by the tokenizer, but matter here
        func usable(_ t: Token) -> Bool { t.kind == .word || t.text == "A" || t.text == "I" }
        for (i, t) in tokens.enumerated() where usable(t) {
            if skipNext { skipNext = false; continue }
            if isPersonal(t.text) || Self.inCode(t.range, ns) { continue }
            let lw = t.text.lowercased()
            let next = i + 1 < tokens.count ? tokens[i + 1] : nil

            // a word typed twice: "the the"
            if let n = next, usable(n), n.text == t.text || n.text == lw, n.text.lowercased() == lw, onlySpaces(t, n),
               !Self.doubledOK.contains(lw), lw.count >= 1, isValid(t.text, pDa: 0) != nil, isEnglish(t.range, skipping: t.text) {
                let r = NSRange(location: t.range.location, length: NSMaxRange(n.range) - t.range.location)
                out.append(GrammarIssue(range: r, word: ns.substring(with: r), fixed: t.text, kind: .repeated,
                                        autoFixable: Self.doubledAuto.contains(lw)))
                skipNext = true
                continue
            }

            // "a" / "an" before the next word's sound
            if lw == "a" || lw == "an", let n = next, n.kind == .word, onlySpaces(t, n),
               let fix = article(lw, before: n.text), isEnglish(t.range, skipping: t.text) {
                out.append(GrammarIssue(range: t.range, word: t.text, fixed: matchCase(t.text, fix), kind: .article,
                                        autoFixable: true))
                continue
            }

            // "its a", "your welcome", "should of", "better then me"
            if let n = next, n.kind == .word, onlySpaces(t, n) {
                let after = i + 2 < tokens.count && onlySpaces(n, tokens[i + 2]) ? tokens[i + 2].text.lowercased() : nil
                let before = i > 0 && onlySpaces(tokens[i - 1], t) ? tokens[i - 1].text.lowercased() : nil
                let later = i + 3 < tokens.count ? tokens[i + 3].text.lowercased() : nil
                if !(lw == "since" && ["ago", "before", "back"].contains(later)),
                   let m = mixedUpPair(lw, n.text.lowercased(), after: after, before: before, sentence: sentences.text(around: t.range)) {
                    let wrong = m.onNext ? n : t
                    if !isAllUpper(wrong.text), n.text == n.text.lowercased(), isEnglish(wrong.range, skipping: wrong.text, loose: true) {
                        out.append(GrammarIssue(range: wrong.range, word: wrong.text, fixed: matchCase(wrong.text, m.fix), kind: .mixup,
                                                autoFixable: m.sure))
                        skipNext = m.onNext
                        continue
                    }
                }
            }

            // a verb that does not agree with its pronoun: "I has", "she don't"; "there is many people"
            if let n = next, n.kind == .word || n.text == "I", onlySpaces(t, n),
               ["i", "you", "we", "they", "he", "she", "it"].contains(lw) {
                let prev = i > 0 && onlySpaces(tokens[i - 1], t) ? tokens[i - 1].text : nil
                let prev2 = i > 1 && onlySpaces(tokens[i - 2], tokens[i - 1]) ? tokens[i - 2].text : nil
                let after = i + 2 < tokens.count ? tokens[i + 2].text.lowercased() : nil
                // a capitalised word before "I" that is not a sentence start: "World War I", "Henry I"
                let label = t.text == "I" && prev?.first?.isUppercase == true && !startsSentence(t.range.location, ns, true)
                if !label, let (fix, auto) = agreementFix(prev: prev, prev2: prev2, pronoun: t, verb: n, after: after),
                   isEnglish(n.range, skipping: n.text) {
                    out.append(GrammarIssue(range: n.range, word: n.text, fixed: fix, kind: .agreement, autoFixable: auto))
                    skipNext = true
                    continue
                }
            }
            if lw == "there", let n = next, ["is", "was", "'s"].contains(n.text) || n.text == "there's", onlySpaces(t, n),
               i + 2 < tokens.count, Self.quantities.contains(tokens[i + 2].text.lowercased()), onlySpaces(n, tokens[i + 2]),
               n.text == "is" || n.text == "was", isEnglish(n.range, skipping: n.text) {
                out.append(GrammarIssue(range: n.range, word: n.text, fixed: n.text == "is" ? "are" : "were",
                                        kind: .agreement, autoFixable: true))
                skipNext = true
                continue
            }

            // Danish: "vil spiser" -> "spise", "at køber" -> "købe"; a modal that starts the sentence asks a
            // question whose subject may follow ("Kan biler flyve?"), so it is left alone
            if Self.danishModals.contains(lw) || lw == "at", !startsSentence(t.range.location, ns, true) {
                var j = i + 1
                while j < tokens.count, j - i <= 3, Self.danishAdverbs.contains(tokens[j].text.lowercased()),
                      onlySpaces(tokens[j - 1], tokens[j]) { j += 1 }
                // "at" also means "that": "tror at kvinder altid fortæller", "at roser har torne" have a subject
                // there, told by the verb or small word after it, or by a verb of saying or thinking before "at"
                let after = j + 1 < tokens.count ? tokens[j + 1].text.lowercased() : ""
                let that = lw == "at" && (Self.danishAdverbs.contains(after) || danishInfinitive(after) != nil
                    || (i > 0 && Self.danishSayingVerbs.contains(tokens[i - 1].text.lowercased())))
                if !that, j < tokens.count, tokens[j].kind == .word, onlySpaces(tokens[j - 1], tokens[j]),
                   tokens[j].text == tokens[j].text.lowercased(), let inf = danishInfinitive(tokens[j].text),
                   isDanish(tokens[j].range, skipping: tokens[j].text) {
                    out.append(GrammarIssue(range: tokens[j].range, word: tokens[j].text, fixed: inf, kind: .agreement,
                                            autoFixable: false))
                    continue
                }
            }

            // a contraction without its apostrophe: "dont", "im"
            var fix = Self.apostrophes[lw]
            if fix == nil, let f = Self.apostrophesAfterSubject[lw], i > 0,
               Self.subjects.contains(tokens[i - 1].text.lowercased()), onlySpaces(tokens[i - 1], t) {
                fix = f
            }
            // capitalised mid-sentence it is a name ("Jony Ive")
            let capitalised = t.text != lw && t.text == lw.prefix(1).uppercased() + lw.dropFirst()
            if lw == "dont", i > 0, ["he", "she", "it"].contains(tokens[i - 1].text.lowercased()),
               !(Self.beforeBareVerb.contains(i > 1 ? tokens[i - 2].text.lowercased() : "")) {
                fix = "doesn't"  // "she dont" -> "she doesn't"
            }
            if let f = fix, t.text == lw || (capitalised && startsSentence(t.range.location, ns, true)),
               isEnglish(t.range, skipping: t.text, loose: true) {
                let shown = f.hasPrefix("I'") ? f : matchCase(t.text, f)
                out.append(GrammarIssue(range: t.range, word: t.text, fixed: shown, kind: .apostrophe, autoFixable: true))
            }
        }
        return out
    }

    /// Spaces and stops typed wrong after a word, in any language: a space before a stop ("word ,"), two spaces
    /// between words ("the  cat"), a doubled comma ("yes,, but"). Two spaces after a full stop are a style, and
    /// "..." is an ellipsis, so both are left alone. Only the comma slips are fixed on their own.
    func punctuationSlip(_ a: Token, next b: Token?, _ ns: NSString) -> GrammarIssue? {
        let end = NSMaxRange(a.range)
        // "@name ,", "path/to ," are not prose; "yes,," looks like "red,green" to that test, so it is let through
        let code = Self.inCode(a.range, ns)
        var i = end
        while i < ns.length, ns.character(at: i) == 0x20 { i += 1 }
        let spaces = i - end
        func isSpaceOrEnd(_ at: Int) -> Bool {
            at >= ns.length || (Unicode.Scalar(ns.character(at: at)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false)
        }
        func issue(to stop: Int, _ fixed: String, auto: Bool) -> GrammarIssue {
            let r = NSRange(location: a.range.location, length: stop - a.range.location)
            return GrammarIssue(range: r, word: ns.substring(with: r), fixed: fixed, kind: .punctuation, autoFixable: auto)
        }
        if i < ns.length, let mark = Unicode.Scalar(ns.character(at: i)), ",;:!?.".unicodeScalars.contains(mark) {
            let doubled = i + 1 < ns.length && ns.character(at: i + 1) == ns.character(at: i)
            let ends = mark == "." || mark == "!" || mark == "?"
            if !code, spaces >= 1, spaces <= 2, !doubled {
                // "word ," / "word ." : the space goes
                if isSpaceOrEnd(i + 1), i + 1 < ns.length {
                    return issue(to: i + 1, a.text + String(Character(mark)),
                                 auto: mark == "," || (ends && endsProse(a, ns, after: i + 1)))
                }
                // "word ,next" / "sure .maybe": the space belongs after the stop. The next word is left as it
                // is: a missing capital or a typo in it is found once the stop is in place.
                if let b, b.kind == .word, b.range.location == i + 1, mark == "," || ends,
                   stopBelongsToWordBefore(mark, a, b, ns) {
                    return issue(to: i + 1, a.text + String(Character(mark)) + " ", auto: true)
                }
                return nil
            }
            // "yes,, but": one comma or semicolon too many
            if spaces == 0, doubled, mark == "," || mark == ";", isSpaceOrEnd(i + 2) {
                return issue(to: i + 2, a.text + String(Character(mark)), auto: true)
            }
            return nil
        }
        // "the  cat": two or more spaces between two words on one line
        if !code, spaces >= 2, let b, b.kind == .word, b.range.location == i, b.text.lowercased() != a.text.lowercased() {
            return issue(to: NSMaxRange(b.range), a.text + " " + b.text, auto: false)
        }
        return nil
    }

    /// "don;t" -> "don't", "I,m" -> "I'm": the key next to the apostrophe.
    func wrongKeyContraction(_ w: String) -> String? {
        let lw = w.lowercased()
        guard let stop = lw.firstIndex(where: { $0 == ";" || $0 == "," }) else { return nil }
        let base = String(lw[..<stop]), end = String(lw[lw.index(after: stop)...])
        guard Self.contractionBases.contains(base), Self.contractionEnds.contains(end) else { return nil }
        if base == "i" { return "I'" + end }
        let form = base + "'" + end
        return validEN(form) ? matchCase(w, form) : nil
    }

    /// Words that open a sentence far more often than they are the second half of a name with a period in it
    /// ("user.name", "notion.so"): what tells "help.see you tomorrow" from a file, an address or code. Short
    /// words are left out, since most of them end addresses ("google.it", "about.me").
    static let sentenceOpeners: Set<String> = [
        "the", "this", "that", "these", "those", "its", "it's", "they", "there", "then", "and", "but", "not", "yes",
        "also", "maybe", "however", "because", "when", "what", "why", "how", "who", "where", "which", "are", "was",
        "does", "did", "could", "would", "should", "have", "please", "thanks", "thank", "see", "you", "she", "our",
        "your", "his", "her", "their", "sorry", "hello", "hey", "okay", "anyway", "i'm", "i'll", "i've", "i'd",
    ]
    /// The short ones, which only count before a capital ("yesterday.It was nice").
    static let shortOpeners: Set<String> = [
        "it", "is", "we", "he", "if", "so", "in", "on", "at", "to", "my", "no", "do", "as", "or", "an", "by", "ok",
    ]
    /// Programs whose lines end in a lone period on purpose ("git add .", "cp file .").
    static let shellCommands: Set<String> = commands.union([
        "cp", "mv", "rm", "cat", "open", "code", "python", "python3", "node", "swift", "make", "cargo", "go", "touch",
        "echo", "find", "du", "ln", "tar", "rsync", "scp", "zip", "ruff", "eslint", "prettier", "pytest", "xcodebuild",
    ])

    /// "bread ." in a sentence, where the space is a slip: after a plain word, on a line that is not a command,
    /// with nothing but the end of the line or more words after it.
    func endsProse(_ a: Token, _ ns: NSString, after: Int) -> Bool {
        guard isValid(a.text, pDa: 0) != nil, a.text.allSatisfy({ $0.isLetter || $0 == "'" }) else { return false }
        let line = ns.substring(with: ns.lineRange(for: a.range))
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map { $0.lowercased() }
        if words.contains(where: { Self.shellCommands.contains($0) || $0.hasPrefix("$") || $0.hasPrefix("--") }) { return false }
        var i = after
        while i < ns.length, ns.character(at: i) == 0x20 { i += 1 }
        guard i < ns.length, let next = Unicode.Scalar(ns.character(at: i)) else { return true }
        return CharacterSet.newlines.contains(next) || CharacterSet.letters.contains(next) || "\"'(".unicodeScalars.contains(next)
    }

    /// "store ,and" / "sure .maybe" / "what ?is": the stop was typed after the space instead of before it.
    /// A period only counts before a word that opens sentences, since " .env" and " .gitignore" are names.
    func stopBelongsToWordBefore(_ mark: Unicode.Scalar, _ a: Token, _ b: Token, _ ns: NSString) -> Bool {
        guard a.text.allSatisfy({ $0.isLetter || $0 == "'" }), b.text.allSatisfy({ $0.isLetter || $0 == "'" }),
              isValid(a.text, pDa: 0) != nil, !isPersonal(a.text), !isPersonal(b.text) else { return false }
        let end = NSMaxRange(b.range)
        if end < ns.length, Self.codeAfterWord.contains(ns.character(at: end)) { return false }
        let lb = b.text.lowercased()
        switch mark {
        case ",": return true
        case ".": return Self.sentenceOpeners.contains(lb)
        default: return lb != "important" && isValid(b.text, pDa: 0) != nil  // "color: red !important"
        }
    }

    private static let codeAfterWord = Set("/\\@=<>`_(.:".utf16)

    /// Two sentences with no space between them and no capital to tell: "help.see you", "fine.then she left".
    /// Returns the fix and whether it is sure enough to make unasked (once a space follows the word).
    func sentencesRunTogether(_ t: Token, _ ns: NSString) -> (String, Bool)? {
        let parts = t.text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts[0].count >= 2, parts[1].count >= 3,
              parts[0].allSatisfy(\.isLetter), parts[1].allSatisfy({ $0.isLetter || $0 == "'" }),
              parts[1] == parts[1].lowercased(), Self.sentenceOpeners.contains(parts[1]),
              parts[0].dropFirst() == parts[0].dropFirst().lowercased(),
              !Self.abbreviations.contains(parts[0].lowercased()), !Self.danishAbbreviations.contains(parts[0].lowercased()),
              !Self.abbreviations.contains(t.text.lowercased()),
              isValid(parts[0], pDa: 0) != nil, !isPersonal(parts[0]), !isPersonal(t.text), !Self.inCode(t.range, ns) else { return nil }
        let end = NSMaxRange(t.range)
        let spaceFollows = end < ns.length && ns.character(at: end) == 0x20
        return ("\(parts[0]). \(parts[1].prefix(1).uppercased() + parts[1].dropFirst())", spaceFollows)
    }

    /// Two words with only a stop between them, the whole chunk holding no other: "test,without", "red.And".
    /// A list ("red,green,blue") is left alone: it is more likely data than a slip. Returns the fix and whether
    /// it is sure enough to make unasked: the second word is finished (a space follows) and it reads as prose,
    /// not as two values ("Red,Green") or a name with a period in it ("user.Name").
    func missingSpace(_ a: Token, _ b: Token, _ ns: NSString) -> (String, Bool)? {
        let stop = NSMaxRange(a.range)
        guard a.kind == .word, b.kind == .word, b.range.location == stop + 1,
              let word = Optional(ns.substring(with: NSRange(location: stop, length: 1))), ",;.!?".contains(word),
              isValid(a.text, pDa: 0) != nil, isValid(b.text, pDa: 0) != nil, !isPersonal(a.text), !isPersonal(b.text) else { return nil }
        func stops(_ r: NSRange) -> Bool { r.location >= 0 && NSMaxRange(r) <= ns.length && ",;.!?".contains(ns.substring(with: r)) }
        let before = NSRange(location: a.range.location - 1, length: 1), after = NSRange(location: NSMaxRange(b.range), length: 1)
        if stops(before) || (stops(after) && NSMaxRange(after) < ns.length
                             && !CharacterSet.whitespacesAndNewlines.contains(Unicode.Scalar(ns.character(at: NSMaxRange(after))) ?? " ")) {
            return nil
        }
        let lb = b.text.lowercased()
        let endsSentence = word == "." || word == "!" || word == "?"
        // a new sentence starts with a capital, and "i" is "I" wherever it stands
        var second = b.text
        if lb == "i" { second = "I" } else if endsSentence, !Self.abbreviations.contains(a.text.lowercased()) {
            second = b.text.prefix(1).uppercased() + b.text.dropFirst()
        }
        let spaceFollows = NSMaxRange(b.range) < ns.length && ns.character(at: NSMaxRange(b.range)) == 0x20
        let plain = a.text.allSatisfy(\.isLetter) && b.text.allSatisfy({ $0.isLetter || $0 == "'" })
        var sure = spaceFollows && plain
        switch word {
        case ",": sure = sure && (b.text == lb || b.text == "I")
        // only before a capital here ("yesterday.It was"), which says more than the word does
        case ".": sure = sure && (Self.sentenceOpeners.contains(lb) || Self.shortOpeners.contains(lb))
        case "!", "?": break
        default: sure = false
        }
        return ("\(a.text)\(word) \(second)", sure)
    }

    /// The article the next word wants, when it is not the one typed; nil when typed right or unsure.
    func article(_ typed: String, before next: String) -> String? {
        let lw = next.lowercased()
        guard lw.count >= 2, next.allSatisfy({ $0.isLetter || $0 == "-" }), !isAllUpper(next.split(separator: "-").first.map(String.init) ?? next) || next.dropFirst().first == "-",
              !Self.notAfterArticle.contains(lw), isValid(next, pDa: 0) != nil else { return nil }
        guard let vowel = Self.vowelSound(lw) else { return nil }
        if typed == "a" && vowel { return "an" }
        if typed == "an" && !vowel && !lw.hasPrefix("h") { return "a" }  // "an historic" is old style, not wrong
        return nil
    }

    /// Whether a word starts with a vowel sound; nil when unsure.
    static func vowelSound(_ lw: String) -> Bool? {
        let c = Array(lw)
        guard let f = c.first else { return nil }
        // a letter said by its name: "a U-turn", "an X-ray", "a T-shirt", "an SMS-based"
        if c.count >= 2 && c[1] == "-" { return "aefhilmnorsx".contains(f) }
        if f == "h" { return silentH.contains(where: { lw.hasPrefix($0) }) ? true : (lw.hasPrefix("herb") ? nil : false) }
        if f == "x" || f == "y" { return f == "y" ? false : nil }
        guard "aeiou".contains(f) else { return false }
        // vowels that sound like "you" or "w": a unit, a user, a European, a one-off, a once-great
        if lw == "one" || lw == "ones" || lw == "once" || lw.hasPrefix("one-") || lw.hasPrefix("once-")
            || lw.hasPrefix("oneself") { return false }
        if lw.hasPrefix("eu") || lw.hasPrefix("ewe") || lw.hasPrefix("oui") { return false }
        if f == "u" {
            if lw.hasPrefix("uni") { return ["unin", "unim", "unid"].contains(where: { lw.hasPrefix($0) }) }
            if lw.hasPrefix("una") { return lw.hasPrefix("unanim") ? false : true }
            if c.count >= 3 {
                let second = c[1], third = c[2]
                let vowels = Set("aeiou")
                if second == "s" && (third == "e" || third == "u") { return false }        // use, usual
                if second == "t" && (third == "i" || third == "e" || third == "o") { return false }  // utility, utensil
                if second == "r" && vowels.contains(third) { return false }                // urine, uranium
                if second == "b" && third == "i" { return false }                          // ubiquitous
                if second == "k" { return false }                                          // ukulele
                if second == "f" && third == "o" { return false }                          // ufo
            }
        }
        return true
    }
}
