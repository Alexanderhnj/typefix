import Foundation

/// A word that needs a capital letter. Shown as a small grammar fix, not as a spelling mistake.
public struct CapitalIssue: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case sentenceStart  // "it went well. then we left"
        case pronoun        // "i think", "i'm" (English only: Danish "i" means "in")
        case name           // "london", "monday", "april": the dictionaries only know them with a capital
    }
    public let range: NSRange  // UTF-16, in the checked text
    public let word: String
    public let fixed: String
    public let kind: Kind
}

extension SpellEngine {
    /// Words with a trailing period that do not end a sentence (lower case, without the final period).
    static let abbreviations: Set<String> = [
        "e.g", "i.e", "etc", "vs", "approx", "incl", "excl", "dept", "mr", "mrs", "ms", "dr", "prof", "jr", "sr",
        "inc", "ltd", "corp", "a.m", "p.m", "u.s", "cf", "ca", "fx", "bl.a", "f.eks", "osv", "mht", "nr", "tlf",
        "inkl", "ekskl", "evt", "dvs", "jf", "kl", "pga", "vedr", "mvh", "stk", "jan", "feb", "apr", "aug", "sept",
        "okt", "nov", "dec", "tir", "ons", "tor", "fre", "lør", "søn", "kr", "hr", "fr", "pr", "ang", "hhv", "ift",
        "iflg", "vha", "mfl", "mv", "gl", "mdr", "afd", "årh",
    ]
    private static let initials = try! NSRegularExpression(pattern: "^[a-zæøå]{1,3}(\\.[a-zæøå]{1,4})+$")
    static let weekdaysMonths: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "june", "july", "august", "september", "october",
        "november", "december",
    ]
    static let pronounForms: Set<String> = ["i", "i'm", "i'll", "i've", "i'd"]
    /// Danish phrases with "i" ("in") whose next word English also knows, so the dictionaries cannot tell.
    static let danishAfterI: Set<String> = [
        "dag", "alt", "gang", "orden", "stedet", "hvert", "forhold", "tide", "mandags", "tirsdags", "onsdags",
        "torsdags", "fredags", "lørdags", "søndags",
    ]
    /// Commands written in lower case even when they start a sentence.
    static let commands: Set<String> = [
        "npm", "npx", "pnpm", "yarn", "git", "kubectl", "brew", "sudo", "curl", "wget", "ssh", "grep", "sed", "awk",
        "docker", "pip", "tsc", "mkdir", "chmod", "cd", "ls",
    ]
    /// A line with one of these is code or a command: no capitals at all.
    static let codeSigns = try! NSRegularExpression(pattern: [
        "[{}`]", "=>", "->", "[!=]=", "\\s=\\s", "\\w=[\\w\"']", ";\\s*$", "\\w\\(", "(^|\\s)--?[a-zA-Z]",
    ].joined(separator: "|"))
    /// A line with one of these is a note about a file or a place on the web: it keeps its small letters at
    /// the start ("open README.md"), though a name or an "i" in it still gets its capital.
    private static let addressSigns = try! NSRegularExpression(pattern: [
        "(^|\\s)(\\.{1,2}/|~/|/[a-zA-Z])", "://", "\\blocalhost\\b", "\\bwww\\.",
        "\\b[\\w-]+\\.(json|md|txt|ts|tsx|js|jsx|py|swift|yml|yaml|sh|css|html|toml|lock|env|plist|xml|csv|com|dk|org|net|io|ai|app|dev)\\b",
    ].joined(separator: "|"), options: [.caseInsensitive])

    /// Below this frequency (per billion words) a word listed as a name is too rare to tell from a typo
    /// ("wil", "usd"), unless it is a Danish name: Danish words have no frequencies.
    static let nameMinFrequency = 5_000.0
    /// A name one slip from a word this many times commoner, and at least this common, may be that word
    /// typed wrong ("luke" for "like", "donne" for "done").
    static let nameTypoRatio = 20.0, nameTypoMinFrequency = 100_000.0

    /// The lines of `ns` with one of these signs.
    static func lines(with signs: NSRegularExpression, in ns: NSString) -> [NSRange] {
        var out: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines]) { line, range, _, _ in
            guard let line else { return }
            if signs.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
                out.append(range)
            }
        }
        return out
    }

    /// Where sentences start in `text`: after . ! or ? and a space, after a blank line, and at the very start
    /// when `atTextStart`. Abbreviations ("e.g.", "fx."), initials, numbers ("3. maj") and "..." are not ends.
    public func sentenceStarts(in text: String, atTextStart: Bool) -> Set<Int> {
        let ns = text.replacingOccurrences(of: "\u{2019}", with: "'") as NSString
        let plain = Self.lines(with: Self.codeSigns, in: ns) + Self.lines(with: Self.addressSigns, in: ns)
        let tokens = WordTokenizer.tokens(in: ns as String)
        var out: Set<Int> = []
        for (n, t) in tokens.enumerated() {
            guard let start = sentenceStart(t.range.location, ns, atTextStart),
                  !plain.contains(where: { NSLocationInRange(t.range.location, $0) }) else { continue }
            // a new line is only a new sentence when it reads like one: a list of single words is left alone
            if start == .line, !Self.wordsFollow(n, tokens, ns) { continue }
            out.insert(t.range.location)
        }
        return out
    }

    /// Two more words follow token `n` on its line.
    static func wordsFollow(_ n: Int, _ tokens: [Token], _ ns: NSString) -> Bool {
        let lineEnd = NSMaxRange(ns.lineRange(for: tokens[n].range))
        return tokens[(n + 1)...].prefix(2).filter { $0.range.location < lineEnd }.count == 2
    }

    private static let openers = Set("\"'“‘«([*-•".utf16)
    private static let closers = Set("\"'”’)]".utf16)

    /// What makes a place the start of a sentence: the start of the text, a new paragraph, a new line, or an
    /// end mark and a space before it.
    enum SentenceStart { case text, paragraph, line, mark }

    func startsSentence(_ at: Int, _ ns: NSString, _ atTextStart: Bool) -> Bool {
        sentenceStart(at, ns, atTextStart) != nil
    }

    func sentenceStart(_ at: Int, _ ns: NSString, _ atTextStart: Bool) -> SentenceStart? {
        var i = at - 1
        // quotes or a bullet just before the word, then spaces
        while i >= 0, Self.openers.contains(ns.character(at: i)) { i -= 1 }
        var sawSpace = false, newlines = 0
        while i >= 0, let u = Unicode.Scalar(ns.character(at: i)), CharacterSet.whitespacesAndNewlines.contains(u) {
            sawSpace = true
            if u == "\n" || u == "\r" || u == "\u{2028}" || u == "\u{2029}" { newlines += 1 }
            i -= 1
        }
        if i < 0 { return atTextStart ? .text : nil }
        guard sawSpace else { return nil }
        // closing quotes or brackets after the end mark: "Done." Then
        var m = i
        while m >= 0, Self.closers.contains(ns.character(at: m)) { m -= 1 }
        if m >= 0 {
            let mark = ns.character(at: m)
            if mark == 0x21 || mark == 0x3F { return .mark }  // ! ?
            if mark == 0x2E && Self.periodEndsSentence(at: m, ns) { return .mark }
        }
        if newlines >= 2 { return .paragraph }
        // "Hi Tom,\nthanks for the mail": people start a line the way they start a sentence
        return newlines == 1 ? .line : nil
    }

    /// True when the period at `i` ends a sentence. After a number, an abbreviation, an initial or "..." it
    /// only does when a capital follows: "den 5. september", "1.299 kr. inkl. moms", but "in 2013. Then we left".
    static func periodEndsSentence(at i: Int, _ ns: NSString) -> Bool {
        var s = i
        while s > 0, let u = Unicode.Scalar(ns.character(at: s - 1)), !CharacterSet.whitespacesAndNewlines.contains(u) { s -= 1 }
        var before = ns.substring(with: NSRange(location: s, length: i - s)).lowercased()
        while let f = before.unicodeScalars.first, "\"'“‘«([".unicodeScalars.contains(f) { before.removeFirst() }
        let plainEnd = !before.isEmpty && before.last != "." && before.last?.isNumber != true && before.count != 1
            && !abbreviations.contains(before) && (before == "ok" || !danishAbbreviations.contains(before))
            && initials.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) == nil
        if plainEnd { return true }
        var next = i + 1
        while next < ns.length, let u = Unicode.Scalar(ns.character(at: next)), CharacterSet.whitespacesAndNewlines.contains(u) {
            next += 1
        }
        guard next < ns.length, let u = Unicode.Scalar(ns.character(at: next)) else { return false }
        return CharacterSet.uppercaseLetters.contains(u)
    }

    /// Capital letters that are missing. `atTextStart`: the text begins where the field begins. A sentence
    /// start with no period before it (the start of the field or of a paragraph) is only flagged once two
    /// more words follow, so a one-word search or name field is left alone. Lines that read as code are skipped.
    public func capitalIssues(in text: String, atTextStart: Bool) -> [CapitalIssue] {
        let normalized = text.replacingOccurrences(of: "\u{2019}", with: "'")
        let ns = normalized as NSString
        let tokens = WordTokenizer.tokens(in: normalized)
        let sentences = TextSentences(ns)
        let code = Self.lines(with: Self.codeSigns, in: ns), addresses = Self.lines(with: Self.addressSigns, in: ns)
        var out: [CapitalIssue] = []
        for (n, t) in tokens.enumerated() where t.kind == .word {
            let w = t.text
            if Self.inCode(t.range, ns) || isPersonal(w) { continue }  // "github.com/x", "@london", a word of their own
            if code.contains(where: { NSLocationInRange(t.range.location, $0) }) { continue }
            // a product written its own way: "github" -> "GitHub", "Macos" -> "macOS"
            if let fixed = productCase(w) {
                out.append(CapitalIssue(range: t.range, word: w, fixed: fixed, kind: .name))
                continue
            }
            guard let first = w.first, first.isLowercase else { continue }
            let lw = w.lowercased()
            guard w == lw else { continue }  // mixed case is on purpose ("iPhone", "eBay")
            let lang = { sentences.probabilities(around: t.range, skipping: w, onlyIn: self.onlyIn) }

            // "i" on its own is English "I"; in Danish it means "in"
            if Self.pronounForms.contains(lw) {
                let danishPhrase = lw == "i" && n + 1 < tokens.count && isDanishAfterI(tokens[n + 1].text.lowercased())
                if !danishPhrase && (lw != "i" || lang().da <= 0.35) {
                    out.append(CapitalIssue(range: t.range, word: w, fixed: "I" + w.dropFirst(), kind: .pronoun))
                }
                continue
            }
            if let fixed = properCase(w, pDa: { lang().da }) {
                out.append(CapitalIssue(range: t.range, word: w, fixed: fixed, kind: .name))
                continue
            }
            guard startsSentence(t.range.location, ns, atTextStart), !Self.commands.contains(lw),
                  !addresses.contains(where: { NSLocationInRange(t.range.location, $0) }) else { continue }
            if !afterEndMark(t.range.location, ns) {
                let sentenceEnd = NSMaxRange(sentences.range(around: t.range))
                if tokens[(n + 1)...].prefix(2).filter({ $0.range.location < sentenceEnd }).count < 2 { continue }
            }
            guard w.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) else { continue }
            // a word the spell check would flag is its job: "nessecary" needs more than a capital
            let end = NSMaxRange(t.range)
            let period = end < ns.length && ns.character(at: end) == 0x2E
            guard classify(w, around: t.range, in: sentences, followedByPeriod: period).0 == nil else { continue }
            out.append(CapitalIssue(range: t.range, word: w, fixed: w.prefix(1).uppercased() + w.dropFirst(), kind: .sentenceStart))
        }
        return out
    }

    /// "i dag", "i morgen", "i går": a Danish phrase, however English the rest of the sentence reads.
    private func isDanishAfterI(_ next: String) -> Bool {
        Self.danishAfterI.contains(next) || (validDA(next) && !validEN(next))
    }

    /// The way a product from the extra word list is written, when typed otherwise. Words in capitals
    /// ("GITHUB") and plain English words are left alone.
    func productCase(_ w: String) -> String? {
        var base = w, tail = ""
        if let apo = w.firstIndex(of: "'") { base = String(w[..<apo]); tail = String(w[apo...]) }
        guard base.count >= 2, !isAllUpper(base), let c = extraForm(base), c != c.lowercased(), c != base,
              !validEN(base) else { return nil }
        return c + tail
    }

    private static let codeBefore = Set("./\\@#$~=<>`_:".utf16)
    private static let codeAfter = Set("/\\@=<>`_(".utf16)

    /// The word is part of a path, an address, a handle or code ("github.com", "@london", "~/ios").
    static func inCode(_ r: NSRange, _ ns: NSString) -> Bool {
        if r.location > 0, codeBefore.contains(ns.character(at: r.location - 1)) { return true }
        let e = NSMaxRange(r)
        guard e < ns.length else { return false }
        let c = ns.character(at: e)
        if codeAfter.contains(c) { return true }
        if c == 0x2E || c == 0x3A || c == 0x2C || c == 0x3B, e + 1 < ns.length, let u = Unicode.Scalar(ns.character(at: e + 1)),
           !CharacterSet.whitespacesAndNewlines.contains(u) { return true }  // "github.io", "ios:17", "red,green"
        return false
    }

    /// True when the sentence start comes right after . ! or ? (not the start of the field or a paragraph).
    private func afterEndMark(_ at: Int, _ ns: NSString) -> Bool {
        var i = at - 1
        while i >= 0, let u = Unicode.Scalar(ns.character(at: i)),
              CharacterSet.whitespacesAndNewlines.contains(u) || "\"'“‘«([*-•”’)]".unicodeScalars.contains(u) { i -= 1 }
        return i >= 0 && ".!?".utf16.contains(ns.character(at: i))
    }

    /// How the dictionaries write a word they only list with capitals: "tom" -> "Tom", "nasa" -> "NASA".
    /// Two-letter forms other than acronyms ("Kr", "Th") are symbols rather than names.
    func nameForm(_ lw: String) -> String? {
        let cap = lw.prefix(1).uppercased() + lw.dropFirst()
        if lw.count >= 3, names.contains(lw) || daNames.contains(lw) { return cap }  // "sam" is Sam before SAM
        if acronyms.contains(lw) { return lw.uppercased() }
        return lw.count >= 3 && validEN(cap) ? cap : nil
    }

    /// True when a word listed as a name may just as well be a typo: one slip from a much commoner English
    /// word ("luke" for "like"), too rare to be sure of ("usd"), or one slip from a Danish word ("ike" for
    /// "ikke"). A Danish name with nothing close stays a name ("kastrup").
    func mayBeTypo(_ lw: String) -> Bool {
        let own = freq(lw)
        let enough = max(Self.nameTypoRatio * own, Self.nameTypoMinFrequency)
        if symspell.lookup(lw, maxEdit: 1, limit: 12).contains(where: {
            freq($0) >= enough && validEN($0) && EditCost.cost(typed: lw, candidate: $0) <= 1
        }) { return true }
        if own >= Self.nameMinFrequency { return false }
        return !daNames.contains(lw) || !danishEdits(lw).isEmpty
    }

    /// The capitalised form of a name the dictionaries only list with a capital ("london" -> "London",
    /// "usa" -> "USA"). Danish words stay as they are, so "april" and "mandag" in Danish text keep their small
    /// letter; in English text weekdays and months get theirs. A name that may be a typo is left to the spell
    /// check, which also offers the name.
    func properCase(_ w: String, pDa: () -> Double) -> String? {
        guard w.count >= 2, w.allSatisfy({ $0.isLetter }) else { return nil }
        if validEN(w) { return nil }
        if let e = extraForm(w), e == e.lowercased() { return nil }  // "btw", "uber", "npm": fine as typed
        if validDA(w), !acronyms.contains(w) {
            // a Danish word: only an English weekday or month in English text ("april" -> "April")
            let cap = w.prefix(1).uppercased() + w.dropFirst()
            guard Self.weekdaysMonths.contains(w), pDa() <= Self.danishSkip, validEN(cap) else { return nil }
            return cap
        }
        if validDA(w) { return nil }
        guard let form = nameForm(w), !mayBeTypo(w) else { return nil }
        return form
    }
}
