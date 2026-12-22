// Measures the real check pipeline against the test sets in phase0/testsets. Not part of the app.
//
//   swift run -c release typefix-bench appeval [--lm] [--sample N] [--sets a,b]    accuracy, per test set
//   swift run -c release typefix-bench wrongword --lm [--split dev|test]           real words that are wrong in their sentence
//   swift run -c release typefix-bench missingspace [--sample N]      missing-space recall against wrong splits
//   swift run -c release typefix-bench scenarios [--lm] [file]        what each line of a file gets, to read by eye
//   swift run -c release typefix-bench speed [--lm]                   time per pause while typing
//   swift run -c release typefix-bench help [--lm] [--synonyms]       words spelled by ear (hard_en), and other words
//   swift run -c release typefix-bench load                           start time and memory
//   swift run -c release typefix-bench memory                         memory with the model through long sentences
//
// The model only loads with --lm, from --model <folder> or where the app keeps it. It needs Metal shaders, so with
// the model build with xcodebuild (-scheme typefix-bench) rather than swift run.
import AppKit
import Foundation
import TypefixEngine

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "appeval" : args.removeFirst()
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
let useLM = flag("--lm")
let showSynonyms = flag("--synonyms")
if let d = option("--drop").flatMap(Double.init) { EditCost.setDropCost(d) }
let sampleSize = Int(option("--sample") ?? "0") ?? 0
let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let testSets = option("--testsets").map { URL(fileURLWithPath: $0) } ?? repository.appendingPathComponent("phase0/testsets")
let modelURL = option("--model").map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Typefix/Models/qwen3-0.6b-base-4bit")

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func rows(_ name: String) -> [[String: Any]] {
    guard let text = try? String(contentsOf: testSets.appendingPathComponent(name + ".jsonl"), encoding: .utf8) else {
        print("no test set", name)
        return []
    }
    return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}
func sample<T>(_ all: [T], _ n: Int) -> [T] {
    guard n > 0, all.count > n else { return all }
    let step = Double(all.count) / Double(n)
    return (0..<n).map { all[Int(Double($0) * step)] }
}
/// Test sets count in Unicode scalars, the checker in UTF-16.
func utf16Range(_ text: String, _ start: Int, _ end: Int) -> NSRange {
    let s = Array(text.unicodeScalars)
    return NSRange(location: s[..<start].reduce(0) { $0 + $1.utf16.count }, length: s[start..<end].reduce(0) { $0 + $1.utf16.count })
}
func percent(_ a: Int, _ b: Int) -> String { b == 0 ? "n/a" : String(format: "%.1f%%", 100 * Double(a) / Double(b)) }
func quantile(_ values: [Double], _ q: Double) -> Double {
    let s = values.sorted()
    return s.isEmpty ? .nan : s[min(s.count - 1, Int(Double(s.count) * q))]
}
func footprintMB() -> Double {
    var info = rusage_info_v4()
    let r = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return r == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

/// The same calls the app makes.
final class Pipeline {
    let checker = Checker()
    var generation = 0

    init(model: Bool, languages: LanguageChoice = LanguageChoice(main: "en", others: ["da"])) {
        let ready = DispatchSemaphore(value: 0)
        checker.load(modelURL: model ? modelURL : nil, personal: []) { state in
            if case .ready = state { ready.signal() }
            if case .failed(let message) = state { print("FAILED", message); ready.signal() }
        }
        ready.wait()
        checker.setOptions(CheckOptions(capitals: true, grammar: true, languages: languages))
    }

    func input(_ text: String) -> CheckInput {
        generation += 1
        return CheckInput(generation: generation, text: text, selection: NSRange(location: (text as NSString).length, length: 0))
    }

    /// `partial`: when the dictionary result came, `done`: when everything had. In milliseconds.
    func run(_ text: String) -> (partial: Double, done: Double, findings: [Finding]) {
        let finished = DispatchSemaphore(value: 0)
        let start = now()
        nonisolated(unsafe) var partial = 0.0, done = 0.0
        nonisolated(unsafe) var out: [Finding] = []
        checker.check(input(text), ignored: [], partial: { _ in if partial == 0 { partial = now() - start } }, done: { findings in
            done = now() - start
            out = findings
            finished.signal()
        })
        finished.wait()
        return (partial == 0 ? done : partial, done, out)
    }
}

func wouldAuto(_ f: Finding) -> Bool { f.autoFixable && f.ranked && (f.flag != .suspicious || f.context) && !f.suggestions.isEmpty }
func kind(_ f: Finding) -> String {
    if f.capital { return "capital" }
    if f.danish { return "danish" }
    if f.context { return "context" }
    if f.flag == .grammar { return f.title ?? "grammar" }
    return f.flag.rawValue
}
func describe(_ f: Finding) -> String {
    "\(f.word) -> \(f.suggestions.prefix(3).joined(separator: " / ")) [\(kind(f))]\(wouldAuto(f) ? " AUTO" : "")"
}
func plainSentences() -> [String] {
    rows("correct_en_holdout").compactMap { $0["text"] as? String }.filter { !$0.contains("?") }
}

switch command {
case "appeval":
    let pipeline = Pipeline(model: useLM)
    print(useLM ? "== with the model" : "== without the model")
    let developed = ["synth_en", "synth_da", "wiki_en"]  // only their held-out part counts
    var typoSets = ["en_user", "mine", "synth_en_holdout", "wiki_en", "mixed_typo", "da_common", "da_misspellings", "synth_da_holdout"]
    if useLM { typoSets.append("realword_en_holdout") }
    // --sets wiki_en,en_user: only these test sets
    let only = option("--sets").map { Set($0.split(separator: ",").map(String.init)) }
    for name in typoSets where only?.contains(name) ?? true {
        let all = rows(name).filter { !developed.contains(name) || ($0["split"] as? String) == "test" }
        let items = sample(all, sampleSize)
        var detected = 0, top1 = 0, top3 = 0, auto = 0, autoRight = 0, others = 0
        var wrongAuto: [String] = [], misses: [String] = []
        let start = now()
        for r in items {
            guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
                  let s = r["start"] as? Int, let e = r["end"] as? Int else { continue }
            let target = utf16Range(text, s, e)
            let found = pipeline.run(text + " ").findings
            let hit = found.first { NSIntersectionRange($0.range, target).length > 0 }
            others += found.filter { $0.id != hit?.id && wouldAuto($0) }.count
            guard let hit else {
                if misses.count < 10 { misses.append((r["typo"] as? String ?? "?") + " (not found)") }
                continue
            }
            detected += 1
            let suggestions = hit.suggestions.map { $0.lowercased() }
            let right = suggestions.first == gold
            if right { top1 += 1 } else if misses.count < 10 { misses.append("\(hit.word) -> \(suggestions.first ?? "-") (\(gold))") }
            if suggestions.prefix(3).contains(gold) { top3 += 1 }
            if wouldAuto(hit) {
                auto += 1
                if right { autoRight += 1 } else if wrongAuto.count < 12 { wrongAuto.append("\(hit.word) -> \(suggestions.first ?? "-") (\(gold))") }
            }
        }
        let n = items.count
        print("\(name): n \(n) | detected \(percent(detected, n)) | top-1 \(percent(top1, n)) | top-3 \(percent(top3, n)) | auto \(percent(auto, n)) precision \(percent(autoRight, auto)) | other auto-fixes \(others) | \(Int(now() - start)) ms")
        if !wrongAuto.isEmpty { print("  wrong auto: " + wrongAuto.joined(separator: ", ")) }
        if !misses.isEmpty { print("  misses: " + misses.joined(separator: ", ")) }
    }
    for name in ["correct_en_holdout", "correct_da_holdout", "correct_mixed"] where only?.contains(name) ?? true {
        let items = sample(rows(name), sampleSize)
        var words = 0, flagged: [String: Int] = [:], autos: [String] = []
        let start = now()
        for r in items {
            guard let text = r["text"] as? String else { continue }
            words += WordTokenizer.tokens(in: text).filter { $0.kind == .word }.count
            for f in pipeline.run(text + " ").findings {
                flagged[kind(f), default: 0] += 1
                if wouldAuto(f) { autos.append("\(f.word) -> \(f.suggestions.first ?? "") [\(kind(f))] in: \(text.prefix(70))") }
            }
        }
        print("\(name): \(items.count) sentences, \(words) words | underlined \(flagged.values.reduce(0, +)) \(flagged.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }) | auto-changed \(autos.count) | \(Int(now() - start)) ms")
        for a in autos.prefix(30) { print("   AUTO " + a) }
    }
case "near":
    // near misses, by kind of slip: how many are caught, fixed right, and fixed on their own
    let pipeline = Pipeline(model: useLM)
    let part = option("--split") ?? "test"
    print(useLM ? "== with the model" : "== without the model")
    // `--lang da`: the Danish near misses (near_user_da, near_da), which need Apple's checker, so a Mac
    let lang = option("--lang") ?? "en"
    for name in ["near_user_\(lang)", "near_\(lang)"] {
        let generated = !name.hasPrefix("near_user")
        let items = sample(rows(name).filter { !generated || part == "all" || ($0["split"] as? String) == part }, sampleSize)
        var groups: [String: (n: Int, found: Int, top1: Int, top3: Int, auto: Int, autoRight: Int)] = [:]
        var wrongAuto: [String] = [], misses: [String] = []
        var others = 0
        let start = now()
        for r in items {
            guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
                  let s = r["start"] as? Int, let e = r["end"] as? Int, let typo = r["typo"] as? String else { continue }
            let op = (r["op"] as? String).map { $0.contains("+") ? "two slips" : $0 } ?? "hand"
            let size = gold.count <= 4 ? "short (<=4)" : gold.count <= 7 ? "medium (5-7)" : "long (8+)"
            let target = utf16Range(text, s, e)
            let result = pipeline.run(text + " ")
            let hit = result.findings.first { NSIntersectionRange($0.range, target).length > 0 }
            others += result.findings.filter { $0.id != hit?.id && wouldAuto($0) }.count
            let right = hit?.suggestions.first?.lowercased() == gold
            let top3 = hit?.suggestions.prefix(3).map { $0.lowercased() }.contains(gold) ?? false
            let auto = hit.map(wouldAuto) ?? false
            for key in ["all", "kind: " + op, "length: " + size] {
                var g = groups[key, default: (0, 0, 0, 0, 0, 0)]
                g.n += 1
                if hit != nil { g.found += 1 }
                if right { g.top1 += 1 }
                if top3 { g.top3 += 1 }
                if auto { g.auto += 1; if right { g.autoRight += 1 } }
                groups[key] = g
            }
            if hit == nil { if misses.count < 25 { misses.append("\(typo) (\(gold), not found)") } }
            else if !right { if misses.count < 25 { misses.append("\(typo) -> \(hit!.suggestions.first ?? "-") (\(gold))") } }
            if auto && !right && wrongAuto.count < 25 { wrongAuto.append("\(typo) -> \(hit!.suggestions.first ?? "-") (\(gold))") }
        }
        print("\(name) (\(items.count) items, \(Int(now() - start)) ms, other auto-fixes \(others))")
        for (key, g) in groups.sorted(by: { $0.key == "all" ? true : $1.key == "all" ? false : $0.key < $1.key }) {
            print("  \(key.padding(toLength: 22, withPad: " ", startingAt: 0)) n \(String(g.n).padding(toLength: 5, withPad: " ", startingAt: 0)) | caught \(percent(g.found, g.n)) | top-1 \(percent(g.top1, g.n)) | top-3 \(percent(g.top3, g.n)) | auto \(percent(g.auto, g.n)) precision \(percent(g.autoRight, g.auto))")
        }
        if !wrongAuto.isEmpty { print("  wrong auto: " + wrongAuto.joined(separator: ", ")) }
        if !misses.isEmpty { print("  misses: " + misses.joined(separator: ", ")) }
    }
case "wrongword":
    // Words spelled right but wrong in their sentence, by kind, and the false alarms on text that is right.
    let pipeline = Pipeline(model: useLM)
    let part = option("--split") ?? "test"
    let dev = part == "dev"
    for (name, all) in [("wrongword_en", false), ("realword_user", true), (dev ? "realword_en" : "realword_en_holdout", true)] {
        let items = sample(rows(name).filter { all || ($0["split"] as? String) == part }, sampleSize)
        var groups: [String: (n: Int, found: Int, top1: Int, auto: Int, right: Int)] = [:]
        var misses: [String] = [], wrongAuto: [String] = []
        for r in items {
            guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
                  let s = r["start"] as? Int, let e = r["end"] as? Int, let typo = r["typo"] as? String else { continue }
            let target = utf16Range(text, s, e)
            let hit = pipeline.run(text + " ").findings.first {
                NSIntersectionRange($0.range, target).length > 0 && !$0.capital
            }
            let best = hit?.suggestions.first?.lowercased()
            let auto = hit.map(wouldAuto) ?? false
            for key in ["all", r["kind"] as? String ?? "?"] {
                var g = groups[key, default: (0, 0, 0, 0, 0)]
                g.n += 1
                if hit != nil { g.found += 1 }
                if best == gold { g.top1 += 1 }
                if auto { g.auto += 1; if best == gold { g.right += 1 } }
                groups[key] = g
            }
            if auto && best != gold { wrongAuto.append("\(typo) -> \(best ?? "-") (\(gold)) in: \(text)") }
            if best != gold { misses.append("\(typo) -> \(best ?? "nothing") (\(gold)) in: \(text)") }
        }
        print("\(name)")
        for (k, g) in groups.sorted(by: { $0.key == "all" ? true : $1.key == "all" ? false : $0.key < $1.key }) {
            print("  \(k.padding(toLength: 10, withPad: " ", startingAt: 0)) n \(g.n) | flagged \(percent(g.found, g.n)) | right word first \(percent(g.top1, g.n)) | fixed \(percent(g.auto, g.n)), right \(percent(g.right, g.auto))")
        }
        for w in wrongAuto { print("   WRONG AUTO " + w) }
        if name != "realword_en" && name != "realword_en_holdout" { for m in misses { print("   " + m) } }
    }
    for (name, all) in [("wrongword_correct_en", false), (dev ? "correct_en_dev" : "correct_en_holdout", true)] {
        var words = 0, alarms: [String] = [], autos = 0
        for r in sample(rows(name).filter { all || ($0["split"] as? String) == part }, sampleSize) {
            guard let text = r["text"] as? String else { continue }
            words += WordTokenizer.tokens(in: text).filter { $0.kind == .word }.count
            for f in pipeline.run(text + " ").findings where f.context || f.flag != .unknown {
                alarms.append(describe(f) + " in: " + text)
                if wouldAuto(f) { autos += 1 }
            }
        }
        print("\(name): \(words) words | false alarms \(alarms.count), changed on their own \(autos)")
        for a in alarms { print("   " + a) }
    }
case "tune":
    // How the auto-fix thresholds and the number of words the model reads trade off, on the dev sets only.
    // Every verdict is worked out once with the thresholds off, then the thresholds are applied here.
    let engine = try SpellEngine()
    let corrector = Corrector(engine: engine)
    if useLM {
        let box = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var loaded: LMScorer?
        Task { loaded = try? await LMScorer.load(directory: modelURL); box.signal() }
        box.wait()
        guard let loaded else { print("no model at \(modelURL.path)"); exit(1) }
        corrector.attach(scorer: loaded)
    }
    func open(_ t: Tuning) -> Tuning { var t = t; t.autoConfidence = 0; t.autoMargin = -1e9; t.autoMarginFar = -1e9; t.autoMarginShort = -1e9; t.autoMaxCost = 9; return t }
    let shortlists = (option("--shortlists") ?? (useLM ? "4,6,8" : "4")).split(separator: ",").compactMap { Int($0) }
    // `--widen 0,1.0`: rescore with `widenTo` candidates when the model's top two are closer than this (0 = never).
    let widens = (option("--widen") ?? (useLM ? "0,1.0" : "0")).split(separator: ",").compactMap { Double($0) }
    struct Config: Hashable { var k: Int; var widen: Double; var far: Int }
    struct Seen { var right: Bool; var gate: Bool; var confidence: Double; var margin: Double; var cost: Double; var length: Int }
    var typos: [Config: [Seen]] = [:], correct: [Config: [Seen]] = [:]
    var times: [Config: [Double]] = [:]
    var typoCount = 0
    // `--far 4,8`: how many the model reads when nothing is one slip away
    let fars = (option("--far") ?? "8").split(separator: ",").compactMap { Int($0) }
    let configs = shortlists.flatMap { k in widens.flatMap { w in fars.map { Config(k: k, widen: w, far: $0) } } }
    func tuning(_ c: Config) -> Tuning {
        var t = open(Tuning()); t.lmCandidates = c.k; t.widenBelow = c.widen; t.farCandidates = c.far; return t
    }
    // Dev rows only: near_user_en, en_user and correct_en are held out for near/appeval.
    let typoRows = ["near_en", "synth_en"].flatMap { rows($0).filter { ($0["split"] as? String) == "dev" } }
    for r in sample(typoRows, sampleSize) {
        guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
              let s = r["start"] as? Int, let e = r["end"] as? Int else { continue }
        typoCount += 1
        let target = utf16Range(text, s, e)
        guard let issue = engine.issues(in: text + " ").first(where: { NSIntersectionRange($0.range, target).length > 0 }) else { continue }
        for c in configs {
            corrector.tuning = tuning(c)
            let start = now()
            let v = corrector.verdict(for: issue, in: text + " ")
            times[c, default: []].append(now() - start)
            typos[c, default: []].append(Seen(right: v.suggestions.first?.lowercased() == gold, gate: v.autoFixable,
                                              confidence: v.confidence, margin: v.margin, cost: v.topCost, length: issue.word.count))
        }
    }
    var correctWords = 0
    for name in ["correct_en_dev"] {
        for r in sample(rows(name), sampleSize) {
            guard let text = r["text"] as? String else { continue }
            correctWords += WordTokenizer.tokens(in: text).filter { $0.kind == .word }.count
            for issue in engine.issues(in: text + " ") where issue.flag == .unknown {
                for c in configs {
                    corrector.tuning = tuning(c)
                    let v = corrector.verdict(for: issue, in: text + " ")
                    correct[c, default: []].append(Seen(right: false, gate: v.autoFixable, confidence: v.confidence, margin: v.margin, cost: v.topCost, length: issue.word.count))
                }
            }
        }
    }
    print(useLM ? "== with the model" : "== without the model", "| \(typoCount) typos, \(correctWords) correct words")
    func row(_ label: String, _ c: Config, _ ok: (Seen) -> Bool) {
        let auto = (typos[c] ?? []).filter(ok)
        let wrong = (correct[c] ?? []).filter(ok).count
        print("  \(label) | \(percent(auto.count, typoCount).padding(toLength: 6, withPad: " ", startingAt: 0)) \(percent(auto.filter(\.right).count, auto.count).padding(toLength: 10, withPad: " ", startingAt: 0)) \(wrong)")
    }
    let base = Tuning()
    for c in configs {
        print("model reads \(c.k) candidates\(c.widen > 0 ? ", \(base.widenTo) when closer than \(c.widen)" : ""), \(c.far) with nothing one slip away: time per word p50 \(String(format: "%.1f", quantile(times[c] ?? [], 0.5))) ms, p95 \(String(format: "%.1f", quantile(times[c] ?? [], 0.95))) ms | top-1 \(percent(typos[c]?.filter(\.right).count ?? 0, typoCount))")
        print("  margin  conf | auto   precision  wrong-on-correct-text")
        for m in [0.5, 1.0, 1.5, 2.0, 2.5, 3.0] {
            for cf in [0.3, 0.4, 0.5, 0.6] {
                row(String(format: "%5.1f  %4.1f", m, cf), c) { $0.gate && $0.margin >= m && $0.confidence >= cf }
            }
        }
        // a fix one slip away may go with less of a lead than one two slips away
        print("  near (top fix costs 1 slip or less) / far margin | auto   precision  wrong-on-correct-text")
        for near in [1.0, 1.5, 2.0] {
            for far in [1.5, 2.0, 2.5, 3.0, 3.5] {
                row(String(format: "%5.1f / %4.1f", near, far), c) { $0.gate && $0.confidence >= 0.3 && $0.margin >= ($0.cost <= Tuning.oneSlip ? near : far) }
            }
        }
        // short words have many close neighbours: what lead they need, with the shipped near/far margins for the rest
        print("  short words (<= n letters) need margin | auto   precision  wrong-on-correct-text")
        for n in [2, 3, 4] {
            for short in [base.autoMargin, 2.0, 2.5, 3.0, 4.0] {
                row(String(format: "  n=%d  %4.1f", n, short), c) { x in
                    var need = x.cost <= Tuning.oneSlip ? base.autoMargin : base.autoMarginFar
                    if x.length <= n { need = max(need, short) }
                    return x.gate && x.confidence >= base.autoConfidence && x.margin >= need
                }
            }
        }
    }
case "sure":
    // Which dictionary-only fixes are safe to make without asking the model: share settled and precision,
    // by the dictionary's lead and the word's length. `--split dev` to choose, `--split test` to check.
    let engine = try SpellEngine()
    let corrector = Corrector(engine: engine)
    let part = option("--split") ?? "dev"
    struct Seen { var right: Bool; var auto: Bool; var margin: Double; var cost: Double; var length: Int; var word: String; var gold: String }
    var seen: [Seen] = []
    var total = 0
    for name in ["near_en", "synth_en", "wiki_en"] {
        for r in sample(rows(name).filter { ($0["split"] as? String) == part }, sampleSize) {
            guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
                  let s = r["start"] as? Int, let e = r["end"] as? Int else { continue }
            total += 1
            let target = utf16Range(text, s, e)
            guard let issue = engine.issues(in: text + " ").first(where: { NSIntersectionRange($0.range, target).length > 0 }),
                  issue.flag == .unknown, !Corrector.needsNoModel(issue) else { continue }
            let v = corrector.verdictWithoutLM(for: issue, in: text + " ")
            seen.append(Seen(right: v.suggestions.first?.lowercased() == gold, auto: v.autoFixable, margin: v.margin,
                             cost: v.topCost, length: issue.word.count, word: issue.word, gold: gold))
        }
    }
    var correctSure: [(Double, String)] = []
    for name in ["correct_en_dev", "correct_en", "correct_mixed"] {
        for r in rows(name) {
            guard let text = r["text"] as? String else { continue }
            for issue in engine.issues(in: text + " ") where issue.flag == .unknown && !Corrector.needsNoModel(issue) {
                let v = corrector.verdictWithoutLM(for: issue, in: text + " ")
                if v.autoFixable && v.topCost <= Tuning.oneSlip { correctSure.append((v.margin, "\(issue.word)->\(v.suggestions.first ?? "")")) }
            }
        }
    }
    print("== \(part): \(total) typos, \(seen.count) would go to the model today")
    for m in [1.5, 2.0, 2.5, 3.0] {
        let hits = correctSure.filter { $0.0 >= m }
        print("  correct text, margin \(m): \(hits.count) words would be changed: \(hits.prefix(8).map(\.1).joined(separator: " "))")
    }
    print("  margin  min-length | settled  precision  wrong")
    for m in [1.5, 2.0, 2.5, 3.0, 3.5, 4.0] {
        for len in [3, 4, 5, 6] {
            let sure = seen.filter { $0.auto && $0.margin >= m && $0.cost <= Tuning.oneSlip && $0.length >= len }
            let wrong = sure.filter { !$0.right }
            print("  \(String(format: "%5.1f  %3d", m, len))        | \(percent(sure.count, seen.count).padding(toLength: 8, withPad: " ", startingAt: 0)) \(percent(sure.count - wrong.count, sure.count).padding(toLength: 10, withPad: " ", startingAt: 0)) \(wrong.prefix(6).map { "\($0.word)->(\($0.gold))" }.joined(separator: " "))")
        }
    }
case "candidates":
    // How often the right word is among the candidates at all, by kind of slip (`--split`, default dev).
    // A word missing here cannot be fixed by any ranking.
    let engine = try SpellEngine()
    let part = option("--split") ?? "dev"
    // `--preselect cost,freq,phon`: try other weights for the order that picks what the model reads
    var preselect = Tuning()
    if let w = option("--preselect")?.split(separator: ",").compactMap({ Double($0) }), w.count == 3 {
        preselect.preselect = RankWeights(cost: w[0], freq: w[1], phon: w[2], lm: 0)
    }
    var groups: [String: (n: Int, found: Int, top4: Int, top8: Int)] = [:], lost: [String] = []
    for r in sample(rows("near_en").filter { part == "all" || ($0["split"] as? String) == part }, sampleSize) {
        guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
              let s = r["start"] as? Int, let e = r["end"] as? Int else { continue }
        let op = (r["op"] as? String).map { $0.contains("+") ? "two slips" : $0 } ?? "hand"
        let target = utf16Range(text, s, e)
        guard let issue = engine.issues(in: text + " ").first(where: { NSIntersectionRange($0.range, target).length > 0 }) else { continue }
        let found = issue.candidates.contains { $0.word.lowercased() == gold }
        // where it stands in the order that picks what the model reads
        let order = Ranker.lmShortlist(issue, tuning: preselect, count: 40).map { $0.word.lowercased() }
        let place = order.firstIndex(of: gold).map { $0 + 1 } ?? 99
        for key in ["all", op] {
            var g = groups[key, default: (0, 0, 0, 0)]; g.n += 1; if found { g.found += 1 }
            if place <= 4 { g.top4 += 1 }; if place <= 8 { g.top8 += 1 }; groups[key] = g
        }
        if !found && lost.count < 30 { lost.append("\(issue.word) (\(gold))") }
    }
    for (k, g) in groups.sorted(by: { $0.key < $1.key }) { print("  \(k.padding(toLength: 12, withPad: " ", startingAt: 0)) n \(g.n) | right word among candidates \(percent(g.found, g.n)) | in the model's 4 \(percent(g.top4, g.n)) | in 8 \(percent(g.top8, g.n))") }
    print("  not among them: " + lost.joined(separator: ", "))
case "grammar":
    // Grammar slips found in correct text, which should be none: every one is a false alarm. By kind, with examples.
    let engine = try SpellEngine()
    for name in (option("--sets") ?? "correct_en_holdout,correct_da_holdout,correct_da_dev,correct_mixed").split(separator: ",").map(String.init) {
        var kinds: [String: Int] = [:], examples: [String] = []
        let items = sample(rows(name), sampleSize)
        for r in items {
            guard let text = r["text"] as? String else { continue }
            for g in engine.grammarIssues(in: text) {
                kinds[g.kind.rawValue + (g.autoFixable ? " (auto)" : ""), default: 0] += 1
                if examples.count < 20 { examples.append("\(g.word) -> \(g.fixed) in: \(text.prefix(80))") }
            }
        }
        print("\(name): \(items.count) sentences | \(kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })")
        for e in examples { print("   " + e) }
    }
case "missingspace":
    let pipeline = Pipeline(model: useLM)
    for (name, part) in [("en_user", nil), ("missing_space_en", "test"), ("wiki_en", "test"), ("synth_en", "test")] as [(String, String?)] {
        let items = sample(rows(name).filter { part == nil || ($0["split"] as? String) == part }, sampleSize)
        var top1 = 0, splitGolds = 0, splitTop1 = 0, splitAuto = 0, wrongSplit = 0
        var wrong: [String] = []
        for r in items {
            guard let text = r["text"] as? String, let gold = (r["gold"] as? String)?.lowercased(),
                  let s = r["start"] as? Int, let e = r["end"] as? Int else { continue }
            if gold.contains(" ") { splitGolds += 1 }
            let target = utf16Range(text, s, e)
            guard let hit = pipeline.run(text + " ").findings.first(where: { NSIntersectionRange($0.range, target).length > 0 }),
                  let best = hit.suggestions.first?.lowercased() else { continue }
            if best == gold {
                top1 += 1
                if gold.contains(" ") { splitTop1 += 1; if wouldAuto(hit) { splitAuto += 1 } }
            } else if best.contains(" ") {
                wrongSplit += 1
                if wrong.count < 30 { wrong.append("\(hit.word) -> \(best) (\(gold))") }
            }
        }
        print("\(name): n \(items.count) top-1 \(percent(top1, items.count)) | wrong split on top \(wrongSplit) | missing spaces \(splitGolds): top-1 \(splitTop1), auto \(splitAuto)")
        if !wrong.isEmpty { print("  " + wrong.joined(separator: ", ")) }
    }
case "scenarios":
    let pipeline = Pipeline(model: useLM)
    let file = args.first.map { URL(fileURLWithPath: $0) } ?? testSets.appendingPathComponent("scenarios.txt")
    for raw in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where !raw.hasPrefix("//") {
        let found = pipeline.run(raw.replacingOccurrences(of: "\\n", with: "\n") + " ").findings
        print("> \(raw)")
        print(found.isEmpty ? "   (nothing)" : found.sorted { $0.range.location < $1.range.location }.map { "   " + describe($0) }.joined(separator: "\n"))
    }
case "speed":
    let pipeline = Pipeline(model: useLM)
    // a pause after every word, the caret at the end
    let sentences = sample(rows("correct_en_holdout").compactMap { $0["text"] as? String }.filter {
        let words = $0.split(separator: " ").count
        return words >= 15 && words <= 30
    }, 20)
    var full: [Double] = [], dictionary: [Double] = []
    for sentence in sentences {
        let words = sentence.split(separator: " ").map(String.init)
        for i in 1...words.count {
            let r = pipeline.run(words[..<i].joined(separator: " ") + " ")
            full.append(r.done)
            dictionary.append(r.partial)
        }
    }
    print("per pause, \(full.count) pauses: dictionary result p50 \(Int(quantile(dictionary, 0.5))) p95 \(Int(quantile(dictionary, 0.95))) ms, full result p50 \(Int(quantile(full, 0.5))) p95 \(Int(quantile(full, 0.95))) max \(Int(full.max() ?? 0)) ms")
    guard useLM else { break }
    // the next keystroke's underline while the model is busy with an older text
    let joined = plainSentences().joined(separator: " ").replacingOccurrences(of: ".", with: ",")
    for n in [15, 30, 60] {
        let text = joined.split(separator: " ").prefix(n).joined(separator: " ")
        var waits: [Double] = []
        for k in 0..<8 {
            let older = text + " v\(k)x "
            pipeline.checker.check(pipeline.input(older), ignored: [], partial: { _ in }, done: { _ in })
            usleep(40_000)
            waits.append(pipeline.run(older + "tomorow ").partial)
        }
        print("\(n)-word sentence: next dictionary result while the model is busy p50 \(Int(quantile(waits, 0.5))) ms, max \(Int(waits.max() ?? 0)) ms")
    }
case "paste":
    // a long text pasted in at once, with a slip every twenty words, then typed on: how long the first check
    // takes, and the next ones while the user types after it
    let pipeline = Pipeline(model: useLM)
    let words = plainSentences().joined(separator: " ").split(separator: " ").map(String.init)
    for n in [150, 400, 900] {
        let slipped = words.prefix(n).enumerated().map { i, w -> String in
            guard i % 20 == 7, w.count >= 5, w.allSatisfy(\.isLetter) else { return w }
            var c = Array(w)
            c.swapAt(1, 2)
            return String(c)
        }
        let text = slipped.joined(separator: " ")
        let pasted = pipeline.run(text + " ")
        var typed: [Double] = []
        var typedDone: [Double] = []
        for tail in ["and", "and then", "and then we", "and then we wnet", "and then we wnet home"] {
            let r = pipeline.run(text + " " + tail + " ")
            typed.append(r.partial)
            typedDone.append(r.done)
        }
        print("\((text as NSString).length) characters, \(pasted.findings.count) findings: first check \(Int(pasted.partial)) ms "
              + "(all \(Int(pasted.done)) ms); typing after it p50 \(Int(quantile(typed, 0.5))) max \(Int(typed.max() ?? 0)) ms "
              + "(all p50 \(Int(quantile(typedDone, 0.5))) max \(Int(typedDone.max() ?? 0)) ms)")
    }
case "help":
    // Words spelled by ear (hard_en): is the right word on the red underline's card, and on the word card, and
    // how long the word card takes. --synonyms also prints the other words offered for a few sentences.
    let pipeline = Pipeline(model: useLM)
    func ask(_ text: String, _ range: NSRange, atCaret: Bool = false) -> (WordHelp?, Double) {
        let finished = DispatchSemaphore(value: 0)
        let start = now()
        nonisolated(unsafe) var out: WordHelp?
        nonisolated(unsafe) var waiting = true
        pipeline.checker.help(text: text, offset: 0, range: range, atCaret: atCaret, partial: { help in
            out = help
            // without the model, or with nothing to order, the dictionary's answer is the last
            if help == nil || !useLM || (help?.options.count ?? 0) <= 1 { waiting = false; finished.signal() }
        }, done: { help in
            out = help
            if waiting { waiting = false; finished.signal() }
        })
        finished.wait()
        return (out, now() - start)
    }
    var n = 0, card1 = 0, card3 = 0, help1 = 0, help3 = 0, help5 = 0, typed1 = 0, typed5 = 0
    var times: [Double] = []
    var misses: [String] = []
    for r in rows("hard_en") {
        guard let text = r["text"] as? String, let start = r["start"] as? Int, let end = r["end"] as? Int,
              let gold = (r["gold"] as? String)?.lowercased() else { continue }
        let range = utf16Range(text, start, end)
        n += 1
        let found = pipeline.run(text).findings.first { $0.range.location == range.location }
        let card = found?.suggestions.map { $0.lowercased() } ?? []
        if card.first == gold { card1 += 1 }
        if card.prefix(3).contains(gold) { card3 += 1 }
        let (help, ms) = ask(text, range)
        times.append(ms)
        let options = help?.options.map { $0.lowercased() } ?? []
        if options.first == gold { help1 += 1 }
        if options.prefix(3).contains(gold) { help3 += 1 }
        if options.prefix(5).contains(gold) { help5 += 1 }
        // the usual way: the word was just typed, the caret is right after it, so it may be only a start
        let upTo = (text as NSString).substring(to: NSMaxRange(range))
        let (atEnd, _) = ask(upTo, range, atCaret: true)
        let typed = atEnd?.options.map { $0.lowercased() } ?? []
        if typed.first == gold { typed1 += 1 }
        if typed.prefix(5).contains(gold) { typed5 += 1 }
        if !options.prefix(5).contains(gold) || card.first != gold || typed.first != gold {
            misses.append("\(r["typo"] ?? "") -> \(gold): card \(card.prefix(3).joined(separator: "/")), word card \(options.prefix(5).joined(separator: "/")), at the caret \(typed.prefix(5).joined(separator: "/"))")
        }
    }
    print("hard_en \(n) words spelled by ear\(useLM ? " (with the model)" : "")")
    print("  underline card: right word first \(percent(card1, n)), in the 3 shown \(percent(card3, n))")
    print("  word card:      right word first \(percent(help1, n)), in the first 3 \(percent(help3, n)), in the 5 shown \(percent(help5, n))")
    print("  word card at the caret, right after typing the word: first \(percent(typed1, n)), in the 5 shown \(percent(typed5, n))")
    print(String(format: "  word card time p50 %.0f ms, p95 %.0f ms", quantile(times, 0.5), quantile(times, 0.95)))
    misses.forEach { print("   ", $0) }
    // half-typed words, at the caret
    for (text, part) in [("There is so much bureauc", "bureauc"), ("I need to acomod", "acomod"), ("It was absolut", "absolut"),
                         ("The restaur", "restaur"), ("We should definit", "definit")] {
        let (help, ms) = ask(text, (text as NSString).range(of: part, options: .backwards), atCaret: true)
        print(String(format: "  %@ -> %@ (%.0f ms)", part, help?.options.joined(separator: " / ") ?? "-", ms))
    }
    if showSynonyms {
        for (text, word) in [("I walked home after work.", "walked"), ("She is a very smart student.", "smart"),
                             ("He wore a smart suit to the wedding.", "smart"), ("It was a big mistake.", "big"),
                             ("We need a quick answer.", "quick"), ("The results were very important.", "important"),
                             ("I think we should leave.", "think"), ("She said she was happy.", "happy"),
                             ("He drove his car to the office.", "car"), ("Can you help me with this?", "help"),
                             ("The bright light hurt my eyes.", "bright"), ("She is a bright student.", "bright")] {
            let (help, ms) = ask(text, (text as NSString).range(of: word))
            print(String(format: "  %@ [%@] -> %@ (%.0f ms)", text, word, help?.options.joined(separator: ", ") ?? "-", ms))
        }
    }
case "load":
    let base = footprintMB()
    let start = now()
    let pipeline = Pipeline(model: false)
    print(String(format: "dictionaries ready %.0f ms, footprint %.1f MB (%.1f MB before)", now() - start, footprintMB(), base))
    _ = pipeline.run("I hafe a meetng tomorow, it will eb fine. ")
    print(String(format: "after the first check %.0f ms, footprint %.1f MB", now() - start, footprintMB()))
case "memory":
    let pipeline = Pipeline(model: true)
    print(String(format: "engine and model loaded: %.0f MB", footprintMB()))
    _ = pipeline.run("I hafe a meetng tomorow, it will eb fine. ")
    print(String(format: "after a short check: %.0f MB", footprintMB()))
    let joined = plainSentences().joined(separator: " ").replacingOccurrences(of: ".", with: ",")
    for n in [15, 30, 60, 120] {
        let r = pipeline.run(joined.split(separator: " ").prefix(n).joined(separator: " ") + ". ")
        print(String(format: "%d-word sentence: full check %.0f ms, footprint %.0f MB", n, r.done, footprintMB()))
    }
    sleep(20)
    print(String(format: "after 20 s idle: %.0f MB", footprintMB()))
    func afterPressure(_ pressure: Checker.MemoryPressure) {
        pipeline.checker.respond(to: pressure)
        sleep(5)
        print(String(format: "5 s after memory pressure (%@): %.0f MB", "\(pressure)", footprintMB()))
    }
    _ = pipeline.run(joined.split(separator: " ").prefix(30).joined(separator: " ") + ". ")
    print(String(format: "after another check: %.0f MB", footprintMB()))
    afterPressure(.warning)
    _ = pipeline.run(joined.split(separator: " ").prefix(30).joined(separator: " ") + ". ")
    afterPressure(.critical)
    let r = pipeline.run(joined.split(separator: " ").prefix(30).joined(separator: " ") + " tomorow. ")
    print(String(format: "a check without the model: %.0f ms, %d findings, %.0f MB", r.done, r.findings.count, footprintMB()))
    afterPressure(.normal)
default:
    print("unknown command: \(command)")
    exit(2)
}
