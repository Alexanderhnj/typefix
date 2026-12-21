import Foundation

/// One possible correction of a flagged word, with the features the ranker uses.
public struct Candidate: Sendable, Equatable {
    /// known: a common misspelling from the table, whose fix is not in doubt. name: the word as a name or acronym.
    /// merge: two pieces of one word with a stray space between them. document: a word the dictionaries miss
    /// that the text itself uses more than once ("Typefix", "Qwen"), so "Tyepfix" can be fixed to it.
    public enum Source: String, Sendable { case symspell, phonetic, apostrophe, split, known, name, merge, document }
    public let word: String
    public let cost: Double     // weighted keyboard edit cost from what was typed
    public let fe: Double       // English frequency per billion words
    public let ve: Bool         // valid English
    public let vd: Bool         // valid Danish
    public let source: Source
    public let phon: Bool       // sounds like what was typed
    public var commonPartFreq: Double = 0  // split candidates: frequency of the more common half
}

/// unknown: a spelling mistake (red). suspicious: a real word that may be the wrong one (amber dots).
/// grammar: a small grammar fix, such as a missing capital letter (yellow).
public enum Flag: String, Sendable { case unknown, suspicious, grammar }

/// A word the engine would underline.
public struct Issue: Sendable {
    public let range: NSRange   // UTF-16, in the text that was checked
    public let word: String
    public let flag: Flag
    public let candidates: [Candidate]
    public let pEn: Double
    public let pDa: Double
    /// A short word right after a number: more likely a unit ("3,50 kr", "5 km") than a typo.
    public var afterNumber = false
    /// The text uses this exact word more than once and it looks like a name or a term ("Typefix", "Qwen3"):
    /// the writer means it, so it is never changed without asking.
    public var documentTerm = false
    /// A fix the user picked once for this word: shown first, not yet made on its own.
    public var learnedFix: String?

    public init(range: NSRange, word: String, flag: Flag, candidates: [Candidate], pEn: Double, pDa: Double) {
        self.range = range; self.word = word; self.flag = flag; self.candidates = candidates
        self.pEn = pEn; self.pDa = pDa
    }
}

/// Dictionary check, candidate generation and features: a Swift port of the Phase 0 engine,
/// English first. Danish words are recognised (never underlined); Danish typos are not corrected yet.
public final class SpellEngine: @unchecked Sendable {
    // Phase 0 constants
    static let apostropheCost = 0.3, contractionFreq = 100_000.0
    static let splitBaseCost = 0.45, splitRarityCost = 1.0, splitCommonFreq = 30_000.0
    /// A broken word's join and a word in capitals' fix must be this common to be worth a suggestion.
    static let mergeMinFreq = 50_000.0, shoutedFixFreq = 100_000.0
    /// What cannot follow an apostrophe, whatever comes before it: "did'nt", "do't", "you'r", "I'am".
    static let wrongApostropheTails: Set<String> = ["nt", "t", "r", "am"]
    static let knownCost = 0.1, nameCost = 0.4
    /// How common a name counts as when it has no frequency of its own ("usd"), so the model gets to read it.
    static let nameFrequency = 30_000.0
    static let splitMinFreq = 300.0, enSentence = 0.25
    public static let splitAutoFreq = 600_000.0
    /// Sentences that read as Danish are not checked until Danish correction ships.
    public static let danishSkip = 0.5
    static let daSuffixes = ["ernes", "erne", "enes", "eren", "ere", "ene", "ede", "ens", "ets", "ers",
                             "en", "et", "er", "e", "t"]
    static let inflections = ["s", "e", "t", "n", "r", "en", "et", "er", "ne", "ns", "es", "ts", "ede", "ende"]

    let enUS: HunspellDictionary
    let enGB: HunspellDictionary
    let daDK: HunspellDictionary
    let lexicon: Lexicon
    let symspell: SymSpellIndex
    /// Keeps the memory the indexes below read from.
    private let index: EngineIndex
    /// Words sounding alike, by phonetic code.
    var phoneticEN: HashPostings { index.phonetic }
    /// Words the English dictionaries list as names ("Tom", "Ned"), lower-cased.
    var names: WordHashes { index.names }
    /// Words the Danish dictionary lists as names ("Søren", "Kastrup"), lower-cased.
    var daNames: WordHashes { index.danishNames }
    /// Words the dictionaries only list in capitals ("NASA", "EU"), lower-cased.
    var acronyms: WordHashes { index.acronyms }
    /// Common misspellings and their one right spelling ("definatly" -> "definitely").
    let misspellings: [String: String]
    /// The same for Danish ("egenlig" -> "egentlig"), for sentences that read as Danish.
    let danishMisspellings: [String: String]
    /// Words the dictionaries miss (tech terms, products, modern English): lower case -> how it is written.
    let extra: [String: String]
    /// Words used in each other's place ("bare" / "bear", "went" / "gone").
    let mixups: Mixups
    let alternativeCache = AlternativeCache()
    private let personalLock = NSLock()
    private var personal: Set<String> = []
    private var learnedFixes: [String: LearnedFix] = [:]

    public static var bundledResources: URL { Bundle.module.resourceURL! }

    /// Lets go of what is only kept to answer faster.
    public func releaseMemory() {
        [enUS, enGB, daDK].forEach { $0.forgetResults() }
        alternativeCache.forget()
    }

    /// What the dictionaries know about a word, for tools: valid in English, in Danish, and its frequency.
    public func dictionaryStatus(_ w: String) -> (en: Bool, da: Bool, freq: Double) { (validEN(w), validDA(w), freq(w)) }

    /// Where the worked-out index is kept. Only holds what comes from the bundled word lists.
    public static var defaultCacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("Typefix", isDirectory: true)
    }

    /// `cacheDirectory`: where the index is kept between launches; nil keeps it in memory, built at every launch.
    public init(resources: URL = SpellEngine.bundledResources, cacheDirectory: URL? = SpellEngine.defaultCacheDirectory) throws {
        let dicts = resources.appendingPathComponent("Dictionaries")
        func open(_ name: String) throws -> HunspellDictionary {
            guard let d = HunspellDictionary(aff: dicts.appendingPathComponent(name + ".aff"),
                                             dic: dicts.appendingPathComponent(name + ".dic"))
            else { throw EngineError.dictionary(name) }
            return d
        }
        enUS = try open("en_US"); enGB = try open("en_GB"); daDK = try open("da_DK")
        extra = Self.extraWords(at: resources.appendingPathComponent("words_en.txt"))
        Canonical.set(extra.filter { $0.key != $0.value })
        lexicon = try Lexicon(url: resources.appendingPathComponent("lexicon_en.tsv"), extra: extra.keys.sorted())
        let lexicon = self.lexicon
        let dictionaries = ["en_US", "en_GB", "da_DK"].map { dicts.appendingPathComponent($0 + ".dic") }
        index = EngineIndex.open(directory: cacheDirectory,
                                 sources: dictionaries + [resources.appendingPathComponent("lexicon_en.tsv"), resources.appendingPathComponent("words_en.txt")]) {
            var phonetic: [(UInt64, Int32)] = []
            for (i, w) in lexicon.words.enumerated() where w.count >= 3 && lexicon.freq[i] > 0 {
                phonetic.append((StableHash.of(Metaphone.encode(w)), Int32(i)))
            }
            phonetic.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
            let found = dictionaries.map(Self.capitalised(in:))
            func hashes(_ words: Set<String>) -> [UInt64] { words.map(StableHash.of).sorted() }
            return EngineIndex.Contents(symspell: SymSpellIndex.entries(for: lexicon.words), phonetic: phonetic,
                                        names: hashes(found[0].names.union(found[1].names)), danishNames: hashes(found[2].names),
                                        acronyms: hashes(found[0].acronyms.union(found[1].acronyms).union(found[2].acronyms)))
        }
        symspell = SymSpellIndex(words: lexicon.words, frequencies: lexicon.freq, postings: index.symspell)
        misspellings = Self.misspellingTable(at: resources.appendingPathComponent("misspellings_en.txt"))
        mixups = Mixups(url: resources.appendingPathComponent("mixups_en.txt"))
        danishMisspellings = Self.misspellingTable(at: resources.appendingPathComponent("misspellings_da.txt"))
    }

    /// One word per line, `#` starts a comment.
    static func extraWords(at url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let w = line.trimmingCharacters(in: .whitespaces)
            if w.isEmpty || w.hasPrefix("#") { continue }
            out[w.lowercased()] = w
        }
        return out
    }

    /// A word from the extra list, or its plural ("configs", "webhooks").
    func extraForm(_ w: String) -> String? {
        let lw = w.lowercased()
        if let c = extra[lw] { return c }
        if lw.count >= 4, lw.hasSuffix("s"), let c = extra[String(lw.dropLast())] { return c + "s" }
        return nil
    }

    /// `typo<TAB>fix` per line, `#` starts a comment.
    static func misspellingTable(at url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if parts.count == 2 { out[parts[0]] = parts[1] }
        }
        return out
    }

    /// The right spelling of a common misspelling.
    public func knownMisspelling(_ w: String) -> String? { misspellings[w.lowercased()] }

    /// The right spelling of a common Danish misspelling, cased like what was typed. A word in the user's own
    /// dictionary, or one with a capital mid-sentence or capitals throughout, is theirs ("Ike", "IKE").
    public func knownDanishMisspelling(_ w: String, atSentenceStart: Bool) -> String? {
        guard let fix = danishMisspellings[w.lowercased()], !isPersonal(w), !isAllUpper(w),
              w.first?.isLowercase == true || atSentenceStart else { return nil }
        return matchCase(w, fix)
    }

    /// The entries a .dic file lists with capitals, lower-cased: names ("Tom/M") and acronyms ("NASA/M").
    static func capitalised(in url: URL) -> (names: Set<String>, acronyms: Set<String>) {
        var names = Set<String>(), acronyms = Set<String>()
        guard let data = try? Data(contentsOf: url) else { return (names, acronyms) }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            guard let first = line.first, first.isUppercase else { continue }
            let stem = line.split(separator: "/", maxSplits: 1).first ?? line
            if (2...6).contains(stem.count), stem.allSatisfy({ $0.isUppercase }) {
                acronyms.insert(stem.lowercased())
            } else if stem.count > 1, stem.dropFirst().allSatisfy({ $0.isLowercase }) {
                names.insert(stem.lowercased())
            }
        }
        return (names, acronyms)
    }

    public enum EngineError: Error { case dictionary(String) }

    // MARK: personal dictionary

    public func setPersonalWords(_ words: Set<String>) {
        personalLock.lock(); personal = Set(words.map { $0.lowercased() }); personalLock.unlock()
    }

    /// The fixes the user picked for words they typed wrong (typed word in lower case -> fix).
    public func setLearnedFixes(_ fixes: [String: LearnedFix]) {
        personalLock.lock(); learnedFixes = fixes; personalLock.unlock()
    }

    func learnedFix(_ lw: String) -> LearnedFix? {
        personalLock.lock(); defer { personalLock.unlock() }
        return learnedFixes[lw]
    }

    func isPersonal(_ w: String) -> Bool {
        personalLock.lock(); defer { personalLock.unlock() }
        return personal.contains(w.lowercased())
    }

    /// What a word is that the user put back after a fix.
    public enum KeptWord: Sendable {
        case own    // no dictionary has it: a name, slang, a word of their trade ("incensio")
        case real   // a word that was fixed for its sentence ("there")
        case other  // a common misspelling ("teh"), a missing capital, or more than one word
    }

    public func kept(_ original: String, insteadOf fix: String) -> KeptWord {
        let tokens = WordTokenizer.tokens(in: original)
        guard original.count >= 2, tokens.count == 1, tokens[0].kind == .word, tokens[0].range.length == (original as NSString).length,
              original.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "\u{2019}" }),
              original.lowercased() != fix.lowercased() else { return .other }
        if misspellings[original.lowercased()] != nil || danishMisspellings[original.lowercased()] != nil { return .other }
        return isValid(original, pDa: 0) == nil ? .own : .real
    }

    // MARK: dictionary check

    func validEN(_ w: String) -> Bool { enUS.spell(w) || enGB.spell(w) }
    func validDA(_ w: String) -> Bool { daDK.spell(w) }
    func freq(_ w: String) -> Double { lexicon.frequency(w) }

    func onlyIn(_ w: String) -> LanguageDetector.Only? {
        if w.first?.isUppercase == true { return nil }  // names say little about the language
        let ve = validEN(w), vd = validDA(w)
        return ve && !vd ? .english : vd && !ve ? .danish : nil
    }

    enum Reason { case personal, extra, en, da, mixed, abbrev, hyphen }

    func validSimple(_ w: String, pDa: Double) -> Reason? {
        if isPersonal(w) { return .personal }
        if extraForm(w) != nil { return .extra }
        if validEN(w) { return .en }
        if validDA(w) { return .da }
        if let apo = w.firstIndex(of: "'") {  // "USA's", "Mac'en", "Peter's"
            let base = String(w[..<apo]), tail = String(w[w.index(after: apo)...]).lowercased()
            if !base.isEmpty, !Self.wrongApostropheTails.contains(tail),
               isAllUpper(base) || validSimple(base, pDa: pDa) != nil { return .en }
        }
        if pDa <= 0.55 { return nil }
        if mixedStem(w.lowercased()) != nil { return .mixed }
        return nil
    }

    /// English stem + Danish ending ("roadmappen" -> "roadmap", "reviewe" -> "review").
    func mixedStem(_ lw: String) -> String? {
        let chars = Array(lw)
        for s in Self.daSuffixes where chars.count - s.count >= 4 && lw.hasSuffix(s) {
            let stem = Array(chars.dropLast(s.count))
            var options = [String(stem)]
            if stem.count > 4 && stem[stem.count - 1] == stem[stem.count - 2] { options.append(String(stem.dropLast())) }
            for st in options where validEN(st) && (st.count >= 6 || !validDA(st))
                && (freq(st) >= 300 || st.count >= 6) {
                return st
            }
        }
        return nil
    }

    func isValid(_ w: String, pDa: Double) -> Reason? {
        if let r = validSimple(w, pDa: pDa) { return r }
        if w.hasSuffix("."), validSimple(String(w.dropLast()), pDa: pDa) != nil { return .abbrev }
        if w.trimmingCharacters(in: CharacterSet(charactersIn: "-")).contains("-") {
            let parts = w.split(separator: "-").map(String.init)
            return parts.allSatisfy { isAllUpper($0) || validSimple($0, pDa: pDa) != nil } ? .hyphen : nil
        }
        if w.contains(".") {
            let ok = validSimple(w.replacingOccurrences(of: ".", with: ""), pDa: pDa) != nil
                || w.split(separator: ".").allSatisfy { validSimple(String($0), pDa: pDa) != nil }
            return ok ? .abbrev : nil
        }
        return nil
    }

    /// Full per-word decision. `sentence` is the text the language is judged from, and `followedByPeriod`
    /// tells whether a "." comes right after the word (for abbreviations).
    public func classify(_ word: String, sentence: String, followedByPeriod: Bool) -> (Flag?, Double, Double) {
        let p = !sentence.isEmpty && sentence != word
            ? LanguageDetector.probabilities(sentence, skipping: word, onlyIn: onlyIn) : (en: 0.5, da: 0.5)
        return classify(word, language: p, followedByPeriod: followedByPeriod)
    }

    func classify(_ word: String, around range: NSRange, in sentences: TextSentences,
                  followedByPeriod: Bool) -> (Flag?, Double, Double) {
        let sentence = sentences.text(around: range)
        let p = !sentence.isEmpty && sentence != word
            ? sentences.probabilities(around: range, skipping: word, onlyIn: onlyIn) : (en: 0.5, da: 0.5)
        return classify(word, language: p, followedByPeriod: followedByPeriod)
    }

    private func classify(_ word: String, language: (en: Double, da: Double), followedByPeriod: Bool) -> (Flag?, Double, Double) {
        let (pEn, pDa) = language
        var reason = isValid(word, pDa: pDa)
        if reason == nil && followedByPeriod { reason = isValid(word + ".", pDa: pDa) }
        if reason == nil && followedByPeriod && Self.danishAbbreviations.contains(word.lowercased()) { reason = .abbrev }
        guard let reason else { return (.unknown, pEn, pDa) }
        // Danish compounds accept much ("su" + "prise"); in a sentence that is not Danish it is the known typo
        if reason == .da || reason == .mixed, pDa <= Self.danishSkip, misspellings[word.lowercased()] != nil {
            return (.unknown, pEn, pDa)
        }
        // a word only the Danish dictionary knows, in a clearly English sentence, one slip from a common English
        // word, is that word typed wrong ("eb" -> "be", "frist" -> "first"): a typo like any other
        if reason == .da && pDa < Self.enSentence && englishSlip(word) { return (.unknown, pEn, pDa) }
        if reason == .da || reason == .mixed, suspicious(word, pEn: pEn, pDa: pDa, reason: reason) != nil {
            return (.suspicious, pEn, pDa)
        }
        if reason == .da && pDa < Self.enSentence && englishLookalike(word) { return (.suspicious, pEn, pDa) }
        return (nil, pEn, pDa)
    }

    /// A Danish-only word in a clearly English sentence that is one cheap edit from a common English word
    /// ("dont" -> "don't"). Suggest-only.
    func englishLookalike(_ word: String) -> Bool {
        if word.first?.isUppercase == true || isPersonal(word) { return false }
        return candidates(for: word).contains { $0.ve && $0.cost <= 0.6 && $0.fe >= 1000 }
    }

    /// How common an English word must be, and how close, for a Danish-only word to count as it typed wrong.
    static let slipFreq = 3000.0, slipCost = 1.0

    /// A Danish-only word one slip from a common English word: "eb" (be), "frist" (first), "sory" (sorry),
    /// "bulid" (build). A word with a capital or an apostrophe, or one of the user's own, is left alone.
    func englishSlip(_ word: String) -> Bool {
        if word.first?.isUppercase == true || isPersonal(word) || word.contains("'") { return false }
        return candidates(for: word).contains {
            $0.ve && $0.cost <= Self.slipCost && $0.fe >= Self.slipFreq && $0.source != .name
        }
    }

    /// A word accepted only as Danish (or English stem + Danish ending) that is rare and one cheap edit away
    /// from a far more common word. Without Danish frequencies (English first) its own frequency counts as 0.
    func suspicious(_ word: String, pEn: Double, pDa: Double, reason: Reason) -> String? {
        let lw = word.lowercased()
        if lw.count < 5 || word.first?.isUppercase == true || isPersonal(lw) { return nil }
        var maxCost = 1.0
        var stem: String? = nil
        if reason == .mixed { stem = mixedStem(lw); maxCost = 0.6 }
        let own = freq(lw) * pEn
        if own > 150 { return nil }
        var best: (String, Double)? = nil
        for c in symspell.lookup(lw, maxEdit: 1, limit: 30) {
            if Self.inflections.contains(where: { lw == c + $0 }) || lw == "u" + c || !(validDA(c) || validEN(c)) { continue }
            if let stem, ["", "s", "es", "ed", "d", "ing", "er", "ers"].contains(where: { c == stem + $0 }) { continue }
            let cf = freq(c) * pEn
            if cf >= 3000 && cf >= 300 * max(own, 1) {
                let cost = EditCost.cost(typed: lw, candidate: c)
                if cost <= maxCost && (best == nil || cf > best!.1) { best = (c, cf) }
            }
        }
        return best?.0
    }

    // MARK: candidates

    public func candidates(for word: String) -> [Candidate] {
        let lw = word.lowercased()
        var order: [String] = []
        var source: [String: Candidate.Source] = [:]
        for c in symspell.lookup(lw) where source[c] == nil { order.append(c); source[c] = .symspell }
        let ke = Metaphone.encode(lw), kd = DanishPhonetic.encode(lw)
        let lwCount = lw.count
        for i in phoneticEN.values(for: StableHash.of(ke)).prefix(200) {
            let c = lexicon.words[Int(i)]
            if c != lw && abs(c.count - lwCount) <= 3 && source[c] == nil { order.append(c); source[c] = .phonetic }
        }
        var out = apostropheCandidates(lw.replacingOccurrences(of: "'", with: "")) + splitCandidates(lw)
        out += hyphenCandidates(lw)
        // the shift key held a letter too long: nothing else it could be
        if isHeldShift(word), validEN(lw) || validDA(lw) {
            out.append(Candidate(word: lw, cost: Self.knownCost, fe: max(freq(lw), 1), ve: validEN(lw), vd: validDA(lw),
                                 source: .known, phon: true))
        }
        // the table's fix replaces the same word found another way
        if let known = misspellings[lw] {
            out.removeAll { $0.word.lowercased() == known.lowercased() }
            out.append(Candidate(word: known, cost: Self.knownCost, fe: max(freq(known), 1), ve: true, vd: false,
                                 source: .known, phon: true))
        }
        // a fix the user picked often enough is the one right spelling, as sure as the table's
        if let learned = learnedFix(lw), learned.sure {
            out.removeAll { $0.source == .known || $0.word.lowercased() == learned.fix.lowercased() }
            out.append(Candidate(word: learned.fix, cost: Self.knownCost, fe: max(freq(learned.fix.lowercased()), 1),
                                 ve: true, vd: false, source: .known, phon: true))
        }
        // a name or acronym typed in lower case: what the sentence reads best with decides ("I met tom", "I luke it")
        if word == lw, !validEN(lw), !validDA(lw), let name = nameForm(lw) {
            out.append(Candidate(word: name, cost: Self.nameCost, fe: max(freq(lw), Self.nameFrequency), ve: true, vd: false,
                                 source: .name, phon: true))
        }
        let seen = Set(out.map { $0.word.lowercased() })
        for c in order where !seen.contains(c) {
            let ve = validEN(c) || extra[c] != nil, vd = validDA(c)
            guard ve || vd else { continue }
            let cost = (EditCost.cost(typed: lw, candidate: c) * 1000).rounded() / 1000
            guard cost <= 2.6 else { continue }
            out.append(Candidate(word: c, cost: cost, fe: freq(c), ve: ve, vd: vd, source: source[c]!,
                                 phon: Metaphone.encode(c) == ke || DanishPhonetic.encode(c) == kd))
        }
        // stable sort by (cost, -frequency)
        let sorted = out.enumerated().sorted {
            $0.element.cost != $1.element.cost ? $0.element.cost < $1.element.cost
                : $0.element.fe != $1.element.fe ? $0.element.fe > $1.element.fe : $0.offset < $1.offset
        }
        return sorted.prefix(40).map(\.element)
    }

    /// Missing apostrophe: dont -> don't, im -> I'm, thats -> that's.
    func apostropheCandidates(_ lw: String) -> [Candidate] {
        let chars = Array(lw)
        guard chars.count > 1 else { return [] }
        var out: [Candidate] = []
        for i in 1..<chars.count {
            let c = String(chars[..<i]) + "'" + String(chars[i...])
            var forms = [c]
            if c.hasPrefix("i'") { forms.append("I" + c.dropFirst()) }
            for form in forms where validEN(form) {
                out.append(Candidate(word: form, cost: Self.apostropheCost, fe: max(freq(c), Self.contractionFreq),
                                     ve: true, vd: false, source: .apostrophe, phon: true))
                break
            }
        }
        return out
    }

    /// One part typed wrong in a hyphenated word: well-knwon -> well-known, state-of-teh-art -> state-of-the-art.
    func hyphenCandidates(_ lw: String) -> [Candidate] {
        guard lw.contains("-") else { return [] }
        let parts = lw.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, !parts.contains("") else { return [] }
        let wrong = parts.indices.filter { !validEN(parts[$0]) && !validDA(parts[$0]) && extraForm(parts[$0]) == nil }
        guard wrong.count == 1, let at = wrong.first else { return [] }
        return candidates(for: parts[at]).filter { !$0.word.contains(" ") }.prefix(8).map { c in
            var whole = parts
            whole[at] = c.word
            return Candidate(word: whole.joined(separator: "-"), cost: c.cost, fe: c.fe, ve: c.ve, vd: c.vd,
                             source: c.source, phon: c.phon)
        }
    }

    /// A missing space costs little between everyday words ("want to") and more as the rarer half gets rarer ("cam pains").
    static func splitCost(rarer: Double) -> Double {
        splitBaseCost + splitRarityCost * max(0, log10(splitCommonFreq / max(rarer, 1)))
    }

    /// Missing space: wantto -> want to, inthe -> in the, alot -> a lot.
    func splitCandidates(_ lw: String) -> [Candidate] {
        let chars = Array(lw)
        guard chars.count >= 3 else { return [] }
        var out: [Candidate] = []
        for i in 1..<chars.count {
            let a = String(chars[..<i]), b = String(chars[i...])
            if (a.count == 1 && !"ai".contains(a)) || (b.count == 1 && !"ai".contains(b)) { continue }
            let fa = freq(a), fb = freq(b)
            if fa < Self.splitMinFreq || fb < Self.splitMinFreq { continue }
            let a2 = a == "i" ? "I" : a, b2 = b == "i" ? "I" : b
            if validEN(a2) && validEN(b2) {
                out.append(Candidate(word: "\(a2) \(b2)", cost: Self.splitCost(rarer: min(fa, fb)), fe: min(fa, fb), ve: true, vd: false,
                                     source: .split, phon: false, commonPartFreq: max(fa, fb)))
            }
        }
        return out
    }

    // MARK: checking text

    /// Checks every word in `text` (or only those inside `range`). Sentences that read as Danish are skipped.
    public func issues(in text: String, range: NSRange? = nil) -> [Issue] {
        let normalized = text.replacingOccurrences(of: "’", with: "'")
        let sentences = TextSentences(normalized as NSString)
        let tokens = WordTokenizer.tokens(in: normalized)
        let terms = documentTerms(tokens)
        var out: [Issue] = []
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            i += 1
            guard t.kind == .word || isShoutedTypo(t) else { continue }
            if let range, NSIntersectionRange(range, t.range).length == 0 { continue }
            if i < tokens.count, let merged = brokenWord(t, tokens[i], in: sentences) {
                out.append(merged)
                i += 1
            } else if var issue = check(token: t, in: sentences) {
                issue.afterNumber = followsNumber(t, in: sentences)
                if !terms.isEmpty { issue = withDocumentTerms(issue, terms) }
                out.append(issue)
            }
        }
        return out
    }

    /// A term must be this long and the text must use it this often before it counts as one.
    static let termMinLength = 4, termMinUses = 2
    /// How far a typo may be from a term of the document for the term to be offered.
    static let termMaxCost = 1.5

    /// Words the dictionaries miss that the text uses at least twice, written the same way each time.
    /// A known misspelling is never a term, however often it is typed.
    func documentTerms(_ tokens: [Token]) -> Set<String> {
        var uses: [String: Int] = [:]
        for t in tokens where t.kind == .word && t.text.count >= Self.termMinLength { uses[t.text, default: 0] += 1 }
        return Set(uses.compactMap { w, n in
            guard n >= Self.termMinUses, w.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            let lw = w.lowercased()
            if misspellings[lw] != nil || validEN(lw) || validDA(lw) || extraForm(lw) != nil || isPersonal(lw) { return nil }
            return w
        })
    }

    /// Adds the document's terms close to a flagged word to its candidates. A word that is itself a term and
    /// looks like a name (a capital or a digit) is marked so it is never changed without asking.
    func withDocumentTerms(_ issue: Issue, _ terms: Set<String>) -> Issue {
        guard issue.flag == .unknown else { return issue }
        var issue = issue
        if terms.contains(issue.word) {
            if issue.word.contains(where: { $0.isUppercase || $0.isNumber }) { issue.documentTerm = true }
            return issue
        }
        let lw = issue.word.lowercased()
        let have = Set(issue.candidates.map { $0.word.lowercased() })
        var added: [Candidate] = []
        for term in terms where !have.contains(term.lowercased()) && abs(term.count - lw.count) <= 2 {
            let cost = (EditCost.cost(typed: lw, candidate: term.lowercased()) * 1000).rounded() / 1000
            guard cost <= Self.termMaxCost else { continue }
            added.append(Candidate(word: term, cost: cost, fe: Self.nameFrequency, ve: true, vd: false, source: .document,
                                   phon: Metaphone.encode(term.lowercased()) == Metaphone.encode(lw)))
        }
        guard !added.isEmpty else { return issue }
        var out = Issue(range: issue.range, word: issue.word, flag: issue.flag,
                        candidates: (issue.candidates + added).sorted { $0.cost != $1.cost ? $0.cost < $1.cost : $0.fe > $1.fe },
                        pEn: issue.pEn, pDa: issue.pDa)
        out.afterNumber = issue.afterNumber
        out.learnedFix = issue.learnedFix
        return out
    }

    /// Three letters at most, straight after a number with at most one space between.
    private func followsNumber(_ t: Token, in sentences: TextSentences) -> Bool {
        guard t.text.count <= 3 else { return false }
        var at = t.range.location - 1
        if at >= 0, sentences.ns.character(at: at) == 0x20 { at -= 1 }
        guard at >= 0, let digit = UnicodeScalar(sentences.ns.character(at: at)) else { return false }
        return CharacterSet.decimalDigits.contains(digit)
    }

    /// A short word in capitals is usually an acronym, so it is only checked when it is a known misspelling
    /// or, from five letters, one edit from a very common word: "TEH", "MEETNG", but not "NASA".
    func isShoutedTypo(_ t: Token) -> Bool {
        let w = t.text
        guard t.kind == .skip, w.count >= 3, w.allSatisfy(\.isLetter), isAllUpper(w) else { return false }
        let lw = w.lowercased()
        if misspellings[lw] != nil { return true }
        guard w.count >= 5, !validEN(lw), !validDA(lw), extraForm(lw) == nil, !isPersonal(w) else { return false }
        return symspell.lookup(lw, maxEdit: 1, limit: 10).contains { validEN($0) && freq($0) >= Self.shoutedFixFreq }
    }

    /// One word with a stray space in it: "wo rk", "th e". At least one piece must be wrong by itself, and the
    /// join must be a common word.
    func brokenWord(_ a: Token, _ b: Token, in sentences: TextSentences) -> Issue? {
        guard a.kind == .word, b.kind == .word, b.range.location == NSMaxRange(a.range) + 1,
              sentences.ns.character(at: NSMaxRange(a.range)) == 0x20,
              a.text.allSatisfy(\.isLetter), b.text.allSatisfy(\.isLetter),
              b.text == b.text.lowercased(), a.text.dropFirst() == a.text.dropFirst().lowercased() else { return nil }
        let join = (a.text + b.text).lowercased()
        guard validEN(join), freq(join) >= Self.mergeMinFreq else { return nil }
        guard let wrong = check(token: a, in: sentences) ?? check(token: b, in: sentences) else { return nil }
        let r = NSRange(location: a.range.location, length: NSMaxRange(b.range) - a.range.location)
        let merged = Candidate(word: join, cost: Self.apostropheCost, fe: freq(join), ve: true, vd: false, source: .merge, phon: true)
        return Issue(range: r, word: "\(a.text) \(b.text)", flag: wrong.flag, candidates: [merged], pEn: wrong.pEn, pDa: wrong.pDa)
    }

    func check(token t: Token, in sentences: TextSentences) -> Issue? {
        let ns = sentences.ns
        let end = t.range.location + t.range.length
        let period = end < ns.length && ns.character(at: end) == 0x2E
        let (flag, pEn, pDa) = classify(t.text, around: t.range, in: sentences, followedByPeriod: period)
        guard let flag else { return nil }
        var issue = Issue(range: t.range, word: t.text, flag: flag, candidates: candidates(for: t.text), pEn: pEn, pDa: pDa)
        if flag == .unknown, let learned = learnedFix(t.text.lowercased()), !learned.sure { issue.learnedFix = learned.fix }
        return englishFirst(issue)
    }

    /// English first: in a sentence that reads as Danish, only an English word typed wrong is flagged
    /// ("Jeg er definately med"), and only when a close, common English fix exists. Danish typos wait for
    /// Danish correction.
    public func englishFirst(_ issue: Issue) -> Issue? {
        guard issue.pDa > Self.danishSkip else { return issue }
        if isHeldShift(issue.word), let fix = issue.candidates.first(where: { $0.source == .known }) {
            return Issue(range: issue.range, word: issue.word, flag: issue.flag, candidates: [fix], pEn: issue.pEn, pDa: issue.pDa)
        }
        // a fix the user picked before: they know what they meant
        if issue.learnedFix != nil { return issue }
        guard issue.flag == .unknown, issue.word.count >= 8 else { return nil }
        let english = issue.candidates.filter {
            $0.source == .known
                || ($0.ve && $0.fe >= 1000 && $0.cost <= 1.5 && ($0.source == .symspell || $0.source == .phonetic))
        }
        guard english.contains(where: { $0.cost <= 1.0 }) else { return nil }
        return Issue(range: issue.range, word: issue.word, flag: issue.flag, candidates: english,
                     pEn: max(issue.pEn, 0.5), pDa: issue.pDa)
    }

}

/// A fix the user picked for a word they typed. Picked `sureAfter` times, it is made on its own.
public struct LearnedFix: Sendable, Equatable, Codable {
    public static let sureAfter = 2
    public let fix: String
    public let times: Int
    public init(fix: String, times: Int) { self.fix = fix; self.times = times }
    public var sure: Bool { times >= Self.sureAfter }
}

/// "THe", "HEllo": two capitals, then only small letters. "IDs" and "PCs" are written that way on purpose.
func isHeldShift(_ s: String) -> Bool {
    let c = Array(s)
    return c.count >= 3 && c[0].isUppercase && c[1].isUppercase && c[2...].allSatisfy(\.isLowercase) && s.dropFirst(2) != "s"
}

func isAllUpper(_ s: String) -> Bool {
    s.contains(where: { $0.isLetter }) && s == s.uppercased() && s != s.lowercased()
}

/// How products and names from the extra word list are written ("github" -> "GitHub"), set by the engine.
enum Canonical {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var map: [String: String] = [:]
    static func set(_ m: [String: String]) { lock.lock(); map = m; lock.unlock() }
    static func of(_ lw: String) -> String? { lock.lock(); defer { lock.unlock() }; return map[lw] }
}

/// Copies the capitalisation of what was typed onto a suggestion ("Teh" -> "The", "TEH" -> "THE").
/// A product name keeps its own ("githb" -> "GitHub").
public func matchCase(_ typed: String, _ candidate: String) -> String {
    if isAllUpper(typed) && typed.count > 1 { return candidate.uppercased() }
    if let c = Canonical.of(candidate.lowercased()) { return c }
    if typed.first?.isUppercase == true { return candidate.prefix(1).uppercased() + candidate.dropFirst() }
    return candidate
}
