import Foundation
import AppKit
import TypefixEngine

// engine-cli: runs the Swift engine over the Phase 0 test sets so its numbers can be compared with
// the Python harness.
//
//   engine-cli eval [--no-lm] [--model DIR] [--testsets DIR] [set ...]
//   engine-cli features --out DIR [--testsets DIR] [set ...]
//   engine-cli check [--no-lm] "some text to check"

let home = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../../../phase0").standardized
var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i); return true
}
let command = args.isEmpty ? "eval" : args.removeFirst()
let noLM = flag("--no-lm")
let modelDir = URL(fileURLWithPath: option("--model") ?? home.appendingPathComponent("models/qwen3-0.6b-base-4bit").path)
let testDir = URL(fileURLWithPath: option("--testsets") ?? home.appendingPathComponent("testsets").path)
let outDir = option("--out").map { URL(fileURLWithPath: $0) }

let typoSets = ["en_user", "mine", "mixed_typo", "da_common", "synth_en_holdout", "synth_da_holdout", "wiki_en",
                "synth_en", "synth_da"]
let correctSets = ["correct_en_holdout", "correct_da_holdout", "correct_mixed", "correct_en", "correct_da"]
let devSets: Set<String> = ["synth_en", "synth_da", "wiki_en"]
let sourceTypos: Set<String> = ["correct_en_holdout/methof", "correct_da_holdout/eftermidagen", "correct_da_dev/tidskrift"]

func rows(_ name: String) -> [[String: Any]] {
    let url = testDir.appendingPathComponent(name + ".jsonl")
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func pct(_ x: Double) -> String { x.isNaN ? "n/a" : String(format: "%.1f%%", x * 100) }
func percentile(_ v: [Double], _ p: Double) -> Double {
    let s = v.sorted(); return s.isEmpty ? .nan : s[min(s.count - 1, Int(Double(s.count) * p))]
}

/// Python indices are code points; convert to UTF-16 for NSString.
func utf16Range(_ text: String, _ start: Int, _ end: Int) -> NSRange {
    let scalars = Array(text.unicodeScalars)
    let s = scalars[..<start].reduce(0) { $0 + $1.utf16.count }
    let l = scalars[start..<end].reduce(0) { $0 + $1.utf16.count }
    return NSRange(location: s, length: l)
}

let t0 = now()
let engine = try SpellEngine()
print(String(format: "engine loaded in %.0f ms", now() - t0))
let corrector = Corrector(engine: engine)
if !noLM && command != "features" {
    let t1 = now()
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var loaded: LMScorer?
    Task.detached {
        do { loaded = try await LMScorer.load(directory: modelDir) } catch { print("model load failed:", error) }
        semaphore.signal()
    }
    semaphore.wait()
    if let loaded { corrector.attach(scorer: loaded) }
    print(String(format: "model loaded in %.0f ms", now() - t1))
}

struct Checked {
    let issue: Issue?
    let candidateMs: Double
}

func checkWord(_ word: String, text: String, range: NSRange) -> Checked {
    let ns = text as NSString
    let end = range.location + range.length
    let t = now()
    let (flag, pEn, pDa) = engine.classify(word, sentence: text, followedByPeriod: end < ns.length && ns.character(at: end) == 0x2E)
    guard let flag else { return Checked(issue: nil, candidateMs: now() - t) }
    let issue = Issue(range: range, word: word, flag: flag, candidates: engine.candidates(for: word), pEn: pEn, pDa: pDa)
    return Checked(issue: issue, candidateMs: now() - t)
}

var candMs: [Double] = [], lmMs: [Double] = []

func verdict(_ issue: Issue, _ text: String) -> Verdict {
    let t = now()
    let v = corrector.verdict(for: issue, in: text)
    if corrector.scorer != nil && text != issue.word { lmMs.append(now() - t) }
    return v
}

switch command {
case "metaphone":
    // parity check with the Python engine: one word per line in, "word<TAB>code" out
    let words = (try? String(contentsOfFile: args[0], encoding: .utf8))?.split(separator: "\n") ?? []
    print(words.map { "\($0)\t\(Metaphone.encode(String($0)))" }.joined(separator: "\n"))
case "valid":
    // which words the dictionaries already know: word<TAB>en<TAB>da<TAB>freq
    let words = args.count == 1 && FileManager.default.fileExists(atPath: args[0])
        ? ((try? String(contentsOfFile: args[0], encoding: .utf8)) ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        : args
    for w in words {
        let st = engine.dictionaryStatus(w)
        print("\(w)\t\(st.en ? 1 : 0)\t\(st.da ? 1 : 0)\t\(Int(st.freq))")
    }
case "grammareval":
    // false alarms of the grammar rules on correct text, and how many known slips they fix
    //   engine-cli grammareval [--sample N]   (N Tatoeba sentences from data/corpus/eng_sentences.tsv)
    let sample = Int(option("--sample") ?? "20000") ?? 20000
    var texts: [(String, String)] = []
    for set in correctSets { texts += rows(set).compactMap { r in (r["text"] as? String).map { (set, $0) } } }
    if let tsv = try? String(contentsOf: home.appendingPathComponent("data/corpus/eng_sentences.tsv"), encoding: .utf8) {
        let lines = tsv.split(separator: "\n")
        let step = max(1, lines.count / max(1, sample))
        for k in stride(from: 0, to: lines.count, by: step).prefix(sample) {
            if let text = lines[k].split(separator: "\t").last { texts.append(("tatoeba", String(text))) }
        }
    }
    var flags: [String: Int] = [:], words: [String: Int] = [:], shown = 0
    for (set, text) in texts {
        words[set, default: 0] += WordTokenizer.tokens(in: text).count
        for g in engine.grammarIssues(in: text) {
            flags["\(set) \(g.kind.rawValue)\(g.autoFixable ? " auto" : "")", default: 0] += 1
            if shown < 60 { shown += 1; print("  \(set): \(g.word) -> \(g.fixed) [\(g.kind.rawValue)] in: \(text.prefix(110))") }
        }
    }
    for (set, n) in words.sorted(by: { $0.key < $1.key }) { print("\(set): \(n) words") }
    for (k, n) in flags.sorted(by: { $0.key < $1.key }) { print("  \(k): \(n)") }
    let slips = rows("grammar_en")
    var fixed = 0
    for r in slips {
        guard let text = r["text"] as? String, let want = r["fixed"] as? String else { continue }
        let out = NSMutableString(string: text.replacingOccurrences(of: "\u{2019}", with: "'"))
        for g in engine.grammarIssues(in: text).sorted(by: { $0.range.location > $1.range.location }) {
            out.replaceCharacters(in: g.range, with: g.fixed)
        }
        if (out as String) == want { fixed += 1 } else { print("  miss: \(text) => \(out)") }
    }
    if !slips.isEmpty { print("grammar_en: \(fixed)/\(slips.count) fixed exactly") }
case "grammar":
    let text = args.joined(separator: " ").replacingOccurrences(of: "\\n", with: "\n")
    for g in engine.grammarIssues(in: text) {
        print("\(g.word) -> \(g.fixed)  \(g.kind.rawValue)\(g.autoFixable ? "  auto" : "")")
    }
case "check":
    let text = args.joined(separator: " ")
    for issue in engine.issues(in: text) {
        let v = verdict(issue, text)
        print("\(issue.word) [\(issue.flag.rawValue)] -> \(v.suggestions.prefix(3).joined(separator: ", "))"
              + String(format: "  conf %.2f margin %.1f", v.confidence, v.margin) + (v.autoFixable ? "  auto" : ""))
    }

case "realword":
    // LM gains of every alternative of every checkable word, for tuning the context check offline
    //   engine-cli realword --out FILE set ...
    guard let scorer = corrector.scorer else { print("needs the model"); exit(1) }
    let checker = ContextChecker(engine: engine, scorer: scorer)
    // --slack N: how unlikely an alternative may be before it is scored; --every N: only every Nth row
    if let slack = option("--slack").flatMap(Double.init) { checker.tuning.screenSlack = slack; checker.tuning.maxAlternatives = 30 }
    let follow = option("--follow").flatMap(Int.init)
    let every = option("--every").flatMap(Int.init) ?? 1
    var lines: [String] = []
    var ms: [Double] = []
    for name in args {
        for (n, r) in rows(name).enumerated() where n % every == 0 && (r["split"] as? String ?? "dev") == "dev" {
            let text = r["text"] as! String
            let target = (r["start"] as? Int).map { utf16Range(text, $0, r["end"] as! Int) }
            let t = now()
            if let follow {
                // each word as it stands while the sentence is still being typed, `follow` words after it
                for (_, words) in checker.sentences(in: text) {
                    for (i, w) in words.enumerated() where (target == nil || target == w.range) && i + follow < words.count {
                        let cut = (text as NSString).substring(to: NSMaxRange(words[i + follow].range)) + " "
                        for s in checker.score(text: cut, sentence: NSRange(location: 0, length: (cut as NSString).length), words: [w]) where !s.alternatives.isEmpty {
                            let alts = s.alternatives.map { a, g in ["w": a.word, "gain": (g * 1000).rounded() / 1000, "cost": a.cost, "kind": a.kind.rawValue] as [String: Any] }
                            let row: [String: Any] = ["id": r["id"]!, "set": name, "word": w.text, "target": target == nil ? 0 : 1, "gold": r["gold"] ?? NSNull(), "cut": cut, "alts": alts]
                            lines.append(String(data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), encoding: .utf8)!)
                        }
                    }
                }
                continue
            }
            for (sentence, words) in checker.sentences(in: text) {
                for w in checker.score(text: text, sentence: sentence, words: words) {
                    let alts = w.alternatives.map { a, g in
                        ["w": a.word, "gain": (g * 1000).rounded() / 1000, "cost": a.cost, "b": (a.bound * 100).rounded() / 100, "f": a.freq, "kind": a.kind.rawValue] as [String: Any]
                    }
                    let row: [String: Any] = ["id": r["id"]!, "set": name, "word": w.token.text, "loc": w.token.range.location,
                                              "target": target == w.token.range ? 1 : 0, "kind": r["kind"] ?? "", "gold": target == w.token.range ? r["gold"]! : NSNull(),
                                              "fw": w.ownFreq, "alts": alts]
                    lines.append(String(data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), encoding: .utf8)!)
                }
            }
            ms.append(now() - t)
        }
        print(name, "done", String(format: "sentence ms p50 %.0f p95 %.0f", percentile(ms, 0.5), percentile(ms, 0.95)))
    }
    try lines.joined(separator: "\n").write(toFile: outDir!.path, atomically: true, encoding: .utf8)

case "scoretime":
    // time of one model call, by how many rows it scores
    guard let scorer = corrector.scorer else { print("needs the model"); exit(1) }
    let left = "Yesterday we went to the new restaurant by the harbour and had a really good dinner with the whole team, and then we "
    let words = ["walked", "drove", "went", "ran", "talked", "came", "left", "sat", "ate", "drank", "cooked", "slept", "rode", "flew"]
    for n in [2, 4, 8, 14] {
        var ms: [Double] = []
        for k in 0..<30 {
            let t = now()
            _ = scorer.score(words.prefix(n).map { left + $0 + " home together after \(k % 7)" })
            ms.append(now() - t)
        }
        print(String(format: "%d rows: p50 %.1f ms, p95 %.1f ms", n, percentile(ms, 0.5), percentile(ms, 0.95)))
    }

case "context":
    // engine-cli context "some text": what the context check would underline or fix
    guard let scorer = corrector.scorer else { print("needs the model"); exit(1) }
    let checker = ContextChecker(engine: engine, scorer: scorer)
    let text = args.joined(separator: " ")
    let t = now()
    let found = checker.issues(in: text)
    for i in found {
        print("\(i.word) -> \(i.suggestions.joined(separator: ", "))" + String(format: "  score %.1f margin %.1f", i.score, i.margin) + (i.autoFixable ? "  auto" : ""))
    }
    print(String(format: "%.0f ms", now() - t))

case "langplan":
    // which sentences of the typo and correct sets the language plan would leave alone (main English + Danish)
    //   engine-cli langplan [main] [other ...]
    let choice = LanguageChoice(main: args.first ?? "en", others: args.count > 1 ? Array(args.dropFirst()) : ["da"])
    for set in typoSets + correctSets {
        var counts: [String: Int] = [:], shown = 0
        for r in rows(set) {
            guard let text = r["text"] as? String else { continue }
            for (range, lang) in SentenceLanguages.plan(text, choice: choice) {
                let key: String
                switch lang { case .english: key = "en"; case .danish: key = "da"; case .other(let c): key = c; case .skip: key = "skip" }
                counts[key, default: 0] += 1
                if key == "skip" && shown < 4 { shown += 1; print("  skip \(set): \((text as NSString).substring(with: range).prefix(90))") }
            }
        }
        print("\(set): " + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }
case "contexteval":
    // the context check on correct text: how many words it would underline or change, and which
    guard let scorer = corrector.scorer else { print("needs the model"); exit(1) }
    let checker = ContextChecker(engine: engine, scorer: scorer)
    for set in ["correct_en", "correct_en_holdout"] {
        var words = 0, flagged = 0, auto = 0, grammar = 0
        for r in rows(set) {
            guard let text = r["text"] as? String else { continue }
            words += WordTokenizer.tokens(in: text).count
            for i in checker.issues(in: text) {
                flagged += 1; if i.autoFixable { auto += 1 }; if i.grammar { grammar += 1 }
                print("  \(set): \(i.word) -> \(i.suggestions.first ?? "")\(i.autoFixable ? " AUTO" : "")\(i.grammar ? " grammar" : "") in: \(text.prefix(100))")
            }
        }
        print("\(set): \(words) words, \(flagged) flagged (\(grammar) grammar), \(auto) auto")
    }
case "daeval":
    // Danish typos through the app's path: language plan, then Apple's Danish checker, minus words the engine accepts
    //   engine-cli daeval [set ...]
    let choice = LanguageChoice(main: option("--main") ?? "en", others: ["da"])
    let sets = args.isEmpty ? ["synth_da", "synth_da_holdout", "da_common"] : args
    let checker = NSSpellChecker.shared
    for set in sets {
        var n = 0, flagged = 0, top1 = 0, top3 = 0, shown = 0
        var why: [String: Int] = [:]
        for r in rows(set) {
            guard let text = r["text"] as? String, let gold = r["gold"] as? String,
                  let s0 = r["start"] as? Int, let e0 = r["end"] as? Int else { continue }
            n += 1
            let target = utf16Range(text, s0, e0)
            let typo = (text as NSString).substring(with: target)
            let lang = SentenceLanguages.plan(text, choice: choice).first { NSLocationInRange(target.location, $0.range) }?.language ?? .english
            var reason = ""
            var guesses: [String] = []
            if lang != .danish { reason = "plan \(lang)" }
            else {
                var found = false, start = 0, r = NSRange(location: NSNotFound, length: 0)
                while start < (text as NSString).length {
                    r = checker.checkSpelling(of: text, startingAt: start, language: "da", wrap: false,
                                              inSpellDocumentWithTag: 0, wordCount: nil)
                    guard r.location != NSNotFound, r.length > 0, r.location >= start else { break }
                    if r == target { found = true; break }
                    start = NSMaxRange(r)
                }
                if !found { reason = "apple ok" }
                else if engine.accepts(typo, danish: true) { reason = "engine accepts" }
                else { guesses = checker.guesses(forWordRange: r, in: text, language: "da", inSpellDocumentWithTag: 0) ?? [] }
            }
            if reason.isEmpty {
                flagged += 1
                if guesses.first == gold { top1 += 1 }
                if guesses.prefix(3).contains(gold) { top3 += 1 } else { reason = "flagged, gold not in top 3" }
            }
            if !reason.isEmpty {
                why[reason, default: 0] += 1
                if shown < 25 { shown += 1; print("  \(set): \(typo) -> \(gold) [\(reason)] \(guesses.prefix(3)) in: \(text.prefix(80))") }
            }
        }
        print(String(format: "%@: n %d, flagged %.1f%%, top-1 %.1f%%, top-3 %.1f%%", set, n,
                     100.0 * Double(flagged) / Double(n), 100.0 * Double(top1) / Double(n), 100.0 * Double(top3) / Double(n)))
        for (k, v) in why.sorted(by: { $0.value > $1.value }) { print("    \(k): \(v)") }
    }
case "dadump":
    // features of Danish candidates (Apple's guesses + one-edit Danish words) for tuning the Danish ranking
    //   engine-cli dadump --out FILE [set ...]
    guard let scorer = corrector.scorer else { print("needs the model"); exit(1) }
    let outPath = outDir!.path
    let checker = NSSpellChecker.shared
    let alphabet = Array("abcdefghijklmnopqrstuvwxyzæøå")
    func edits1(_ w: String) -> Set<String> {
        let c = Array(w)
        var out = Set<String>()
        for i in 0...c.count {
            if i < c.count { out.insert(String(c[..<i] + c[(i + 1)...])) }
            if i + 1 < c.count { var d = c; d.swapAt(i, i + 1); out.insert(String(d)) }
            for a in alphabet {
                if i < c.count, a != c[i] { var d = c; d[i] = a; out.insert(String(d)) }
                out.insert(String(c[..<i] + [a] + c[i...]))
            }
        }
        return out
    }
    var lines: [String] = []
    var ms: [Double] = []
    for set in args {
        for r in rows(set) {
            guard let text = r["text"] as? String, let gold = r["gold"] as? String,
                  let s0 = r["start"] as? Int, let e0 = r["end"] as? Int else { continue }
            let target = utf16Range(text, s0, e0)
            let typo = (text as NSString).substring(with: target)
            let t = now()
            let apple = checker.guesses(forWordRange: target, in: text, language: "da", inSpellDocumentWithTag: 0) ?? []
            let lw = typo.lowercased()
            var cands: [String] = []
            for g in apple where !cands.contains(g.lowercased()) && !g.contains(" ") { cands.append(g.lowercased()) }
            let own = edits1(lw).filter { $0 != lw && engine.dictionaryStatus($0).da }
            for w in own.sorted() where !cands.contains(w) { cands.append(w) }
            let costs = cands.map { EditCost.cost(typed: lw, candidate: $0) }
            let short = zip(cands, costs).sorted { $0.1 < $1.1 }.prefix(12).map(\.0)
            let words = short + [lw]
            let lm = scorer.score(LMContext.texts(text: text, range: target, typed: typo, candidates: words))
            ms.append(now() - t)
            var lmOf: [String: Double] = [:]
            for (w, v) in zip(words, lm) { lmOf[w] = v }
            let cs: [[String: Any]] = cands.enumerated().map { i, w in
                ["w": w, "cost": costs[i], "apple": apple.firstIndex { $0.lowercased() == w } ?? -1,
                 "lm": lmOf[w] ?? NSNull(), "en": engine.dictionaryStatus(w).en] as [String: Any]
            }
            let row: [String: Any] = ["id": r["id"]!, "set": set, "split": r["split"] ?? "", "typo": typo, "gold": gold,
                                      "lmOrig": lmOf[lw] ?? 0, "cands": cs]
            lines.append(String(data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), encoding: .utf8)!)
        }
        print(set, "done", String(format: "ms p50 %.0f p95 %.0f", percentile(ms, 0.5), percentile(ms, 0.95)))
    }
    try lines.joined(separator: "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
case "dacorrect":
    // Apple's Danish checker on correct Danish text, after the app's filters: words it would underline
    let choice = LanguageChoice(main: "en", others: ["da"])
    let checker = NSSpellChecker.shared
    for set in ["correct_da", "correct_da_holdout", "correct_mixed"] {
        var words = 0, flagged = 0, shown = 0
        for r in rows(set) {
            guard let text = r["text"] as? String else { continue }
            let ns = text as NSString
            words += WordTokenizer.tokens(in: text).filter { $0.kind == .word }.count
            for (range, lang) in SentenceLanguages.plan(text, choice: choice) where lang == .danish {
                let sentence = ns.substring(with: range)
                let lead = sentence.prefix { $0.isWhitespace || $0.isPunctuation }.utf16.count
                var start = 0
                while start < (sentence as NSString).length {
                    let m = checker.checkSpelling(of: sentence, startingAt: start, language: "da", wrap: false,
                                                  inSpellDocumentWithTag: 0, wordCount: nil)
                    guard m.location != NSNotFound, m.length > 0, m.location >= start else { break }
                    start = NSMaxRange(m)
                    let w = (sentence as NSString).substring(with: m)
                    if engine.accepts(w, danish: true) { continue }
                    if w.first?.isUppercase == true, m.location > lead { continue }
                    flagged += 1
                    if shown < 30 { shown += 1; print("  \(set): \(w) in: \(sentence.prefix(90))") }
                }
            }
        }
        print("\(set): \(words) words, \(flagged) underlined")
    }
case "danish":
    // the app's Danish path end to end: language plan, Apple's Danish checker, the app's filters, Danish ranking
    //   engine-cli danish [--nolm]
    let choice = LanguageChoice(main: "en", others: ["da"])
    let checker = NSSpellChecker.shared
    let useLM = corrector.scorer != nil
    func flagged(_ text: String) -> [(NSRange, String)] {
        let ns = text as NSString
        var out: [(NSRange, String)] = []
        for (range, lang) in SentenceLanguages.plan(text, choice: choice) where lang == .danish {
            let sentence = ns.substring(with: range)
            let lead = sentence.prefix { $0.isWhitespace || $0.isPunctuation }.utf16.count
            var start = 0
            while start < (sentence as NSString).length {
                let m = checker.checkSpelling(of: sentence, startingAt: start, language: "da", wrap: false,
                                              inSpellDocumentWithTag: 0, wordCount: nil)
                guard m.location != NSNotFound, m.length > 0, m.location >= start else { break }
                start = NSMaxRange(m)
                let w = (sentence as NSString).substring(with: m)
                if engine.acceptsInDanish(w) { continue }
                if w.first?.isUppercase == true, m.location > lead { continue }
                out.append((NSRange(location: range.location + m.location, length: m.length), w))
            }
        }
        return out
    }
    var danishTuning = DanishTuning()
    let env = ProcessInfo.processInfo.environment
    if let v = env["MARGIN"].flatMap(Double.init) { danishTuning.autoMargin = v }
    if let v = env["GAIN"].flatMap(Double.init) { danishTuning.autoGain = v }
    if let v = env["MAXCOST"].flatMap(Double.init) { danishTuning.autoMaxCost = v }
    func verdict(_ text: String, _ r: NSRange, _ w: String) -> DanishVerdict {
        let guesses = checker.guesses(forWordRange: r, in: text, language: "da", inSpellDocumentWithTag: 0) ?? []
        return corrector.danishVerdict(word: w, range: r, in: text, guesses: guesses, isWord: { c in
            checker.checkSpelling(of: c, startingAt: 0, language: "da", wrap: false, inSpellDocumentWithTag: 0,
                                  wordCount: nil).location == NSNotFound
        }, useLM: useLM, tuning: danishTuning)
    }
    var ms: [Double] = []
    for set in ["synth_da", "synth_da_holdout", "da_common", "mixed_typo"] {
        var n = 0, det = 0, top1 = 0, top3 = 0, auto = 0, autoOK = 0, shown = 0
        for r in rows(set) {
            guard let text = r["text"] as? String, let gold = r["gold"] as? String,
                  let s0 = r["start"] as? Int, let e0 = r["end"] as? Int else { continue }
            n += 1
            let target = utf16Range(text, s0, e0)
            guard let hit = flagged(text).first(where: { $0.0 == target }) else { continue }
            det += 1
            if set == "mixed_typo" { print("  mixed \(hit.1) -> \(verdict(text, hit.0, hit.1).suggestions) (\(gold))") }
            let t = now()
            let v = verdict(text, hit.0, hit.1)
            ms.append(now() - t)
            if v.suggestions.first == gold { top1 += 1 }
            if v.suggestions.prefix(3).contains(gold) { top3 += 1 }
            if v.autoFixable { auto += 1; if v.suggestions.first == gold { autoOK += 1 } else if shown < 12 { shown += 1; print("  wrong auto \(hit.1) -> \(v.suggestions.first ?? "") (\(gold))") } }
        }
        print(String(format: "%@: n %d, detected %.1f%%, top-1 %.1f%%, top-3 %.1f%%, auto %.1f%% at %.1f%% precision", set, n,
                     100.0 * Double(det) / Double(n), 100.0 * Double(top1) / Double(n), 100.0 * Double(top3) / Double(n),
                     100.0 * Double(auto) / Double(n), auto > 0 ? 100.0 * Double(autoOK) / Double(auto) : 0))
    }
    for set in ["correct_da", "correct_da_holdout", "correct_mixed"] {
        var words = 0, under = 0, autos = 0
        for r in rows(set) {
            guard let text = r["text"] as? String else { continue }
            words += WordTokenizer.tokens(in: text).filter { $0.kind == .word }.count
            for (range, w) in flagged(text) {
                under += 1
                let v = verdict(text, range, w)
                if v.autoFixable { autos += 1 }
                print("  \(set): \(w) -> \(v.suggestions.first ?? "-")\(v.autoFixable ? " AUTO" : "")")
            }
        }
        print("\(set): \(words) words, \(under) underlined, \(autos) auto")
    }
    print(String(format: "ranking ms p50 %.0f p95 %.0f", percentile(ms, 0.5), percentile(ms, 0.95)))
case "contextwhy":
    // the best alternatives of every checked word, with LM gain and final score
    guard let scorer = corrector.scorer else { print("needs the model"); exit(1) }
    let checker = ContextChecker(engine: engine, scorer: scorer)
    let text = args.joined(separator: " ")
    let tn = checker.tuning
    for (s, words) in checker.sentences(in: text) {
        for ws in checker.score(text: text, sentence: s, words: words) {
            let top = ws.alternatives.map { a, g in (a, g, g - tn.costWeight * a.cost + tn.bonus(a.kind)) }
                .sorted { $0.2 > $1.2 }.prefix(3)
            print(ws.token.text + ": " + top.map { String(format: "%@ gain %.1f score %.1f", $0.0.word, $0.1, $0.2) }.joined(separator: " | "))
        }
    }
case "capitals":
    // engine-cli capitals "some text" (\n for a line break): the capital letters Typefix would add
    let text = args.joined(separator: " ").replacingOccurrences(of: "\\n", with: "\n")
    var out = text as NSString
    for c in engine.capitalIssues(in: text, atTextStart: true).reversed() {
        out = out.replacingCharacters(in: c.range, with: c.fixed) as NSString
        print("\(c.word) -> \(c.fixed)  \(c.kind.rawValue)")
    }
    print("=> \(out)")

case "features":
    guard let outDir else { print("--out DIR required"); exit(1) }
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    for name in args.isEmpty ? typoSets : args {
        var lines: [String] = []
        for r in rows(name) {
            let text = r["text"] as! String, typo = r["typo"] as! String
            let c = checkWord(typo, text: text, range: utf16Range(text, r["start"] as! Int, r["end"] as! Int))
            let cands = c.issue?.candidates.map { ["word": $0.word, "cost": $0.cost, "fe": $0.fe, "src": $0.source.rawValue,
                                                   "phon": $0.phon ? 1 : 0] as [String: Any] } ?? []
            let row: [String: Any] = ["id": r["id"]!, "typo": typo, "flag": c.issue?.flag.rawValue ?? NSNull(),
                                      "p_da": c.issue?.pDa ?? NSNull(), "cands": cands]
            lines.append(String(data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), encoding: .utf8)!)
        }
        try lines.joined(separator: "\n").write(to: outDir.appendingPathComponent("swift_\(name).jsonl"), atomically: true, encoding: .utf8)
        print(name, lines.count)
    }

default:
    let wanted = Set(args)
    print("| Test set | n | detected | top-1 | top-3 | auto coverage / precision |")
    print("|---|---|---|---|---|---|")
    for name in typoSets where wanted.isEmpty || wanted.contains(name) {
        let rs = rows(name).filter { !devSets.contains(name) || ($0["split"] as? String) == "test" }
        var det = 0, t1 = 0, t3 = 0, an = 0, ag = 0
        var misses: [String] = []
        for r in rs {
            let text = r["text"] as! String, typo = r["typo"] as! String, gold = (r["gold"] as! String).lowercased()
            let c = checkWord(typo, text: text, range: utf16Range(text, r["start"] as! Int, r["end"] as! Int))
            candMs.append(c.candidateMs)
            guard let raw = c.issue, let issue = engine.englishFirst(raw) else { continue }
            let v = verdict(issue, text)
            guard v.flagged else { continue }
            det += 1
            let words = v.suggestions.map { $0.lowercased() }
            if words.first == gold { t1 += 1 } else if misses.count < 12 { misses.append("\(typo)→\(words.first ?? "-") (\(gold))") }
            if words.prefix(3).contains(gold) { t3 += 1 }
            if v.autoFixable { an += 1; if words.first == gold { ag += 1 } }
        }
        let n = Double(rs.count)
        print("| \(name) | \(rs.count) | \(pct(Double(det) / n)) | \(pct(Double(t1) / n)) | \(pct(Double(t3) / n)) | "
              + "\(pct(Double(ag) / n)) / \(pct(an > 0 ? Double(ag) / Double(an) : .nan)) |")
        if !misses.isEmpty { print("  misses: " + misses.joined(separator: ", ")) }
    }
    print("\n| Correct text | words | underlined | lowercase underlined | wrong auto-fixes |")
    print("|---|---|---|---|---|")
    for name in correctSets where wanted.isEmpty || wanted.contains(name) {
        var ntok = 0, flagged: [String] = [], autos: [String] = []
        for r in rows(name) {
            let text = r["text"] as! String
            for t in WordTokenizer.tokens(in: text) where t.kind == .word {
                ntok += 1
                let c = checkWord(t.text, text: text.replacingOccurrences(of: "’", with: "'"), range: t.range)
                guard let raw = c.issue, let issue = engine.englishFirst(raw),
                      !sourceTypos.contains("\(name)/\(t.text)") else { continue }
                let v = verdict(issue, text)
                if v.flagged { flagged.append(t.text) }
                if v.autoFixable { autos.append("\(t.text)→\(v.suggestions.first ?? "")") }
            }
        }
        let lower = flagged.filter { $0.first?.isLowercase == true }
        print("| \(name) | \(ntok) | \(flagged.count) (\(pct(Double(flagged.count) / Double(ntok)))) | \(lower.count) | \(autos.count) |")
        if !lower.isEmpty { print("  lowercase: " + lower.prefix(20).joined(separator: ", ")) }
        if !autos.isEmpty { print("  auto: " + autos.joined(separator: ", ")) }
    }
    print(String(format: "\nlatency ms: candidates p50 %.2f p95 %.2f", percentile(candMs, 0.5), percentile(candMs, 0.95))
          + (lmMs.isEmpty ? "" : String(format: " | LM step p50 %.1f p95 %.1f", percentile(lmMs, 0.5), percentile(lmMs, 0.95))))
}
