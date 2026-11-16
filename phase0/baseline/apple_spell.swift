// Apple NSSpellChecker baseline. Reads JSONL on stdin, writes JSONL on stdout.
// Input:  {"id","text","spans":[[start,end],...],"mode":"auto"|"en"|"da"|"oracle","span_langs":["en"|"da",...]}
// Output: {"id","flags":[[s,e],...],"lang":"<dominant>","spans":[{"flagged","guesses","correction","ms"}]}
// Offsets are UTF-16 code units (the test sets are BMP-only, so they equal Python str indices).
import AppKit
import Foundation

let checker = NSSpellChecker.shared
let tag = NSSpellChecker.uniqueSpellDocumentTag()
if CommandLine.arguments.contains("--languages") {
    print("available:", checker.availableLanguages)
    print("userPreferred:", checker.userPreferredLanguages)
    print("current:", checker.language(), "auto:", checker.automaticallyIdentifiesLanguages)
    exit(0)
}

func overlaps(_ a: NSRange, _ s: Int, _ e: Int) -> Bool { a.location < e && s < a.location + a.length }

while let line = readLine(strippingNewline: true) {
    guard let data = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let id = obj["id"] as? String, let text = obj["text"] as? String else { continue }
    let spans = (obj["spans"] as? [[Int]]) ?? []
    let mode = (obj["mode"] as? String) ?? "auto"
    let spanLangs = (obj["span_langs"] as? [String]) ?? []
    let ns = text as NSString
    var flags: [[Int]] = []
    var dominant = ""
    let t0 = DispatchTime.now()
    if mode == "auto" {
        checker.automaticallyIdentifiesLanguages = true
        let types = NSTextCheckingResult.CheckingType.spelling.rawValue | NSTextCheckingResult.CheckingType.orthography.rawValue
        let res = checker.check(text, range: NSRange(location: 0, length: ns.length), types: types,
                                options: nil, inSpellDocumentWithTag: tag, orthography: nil, wordCount: nil)
        for r in res {
            if r.resultType == .spelling { flags.append([r.range.location, r.range.location + r.range.length]) }
            if r.resultType == .orthography, let o = r.orthography { dominant = o.dominantLanguage }
        }
    } else {
        checker.automaticallyIdentifiesLanguages = false
    }
    let checkMs = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e6
    var outSpans: [[String: Any]] = []
    for (k, sp) in spans.enumerated() {
        let r = NSRange(location: sp[0], length: sp[1] - sp[0])
        var lang: String? = nil
        var flagged = false
        let t1 = DispatchTime.now()
        if mode == "auto" {
            lang = dominant.isEmpty ? nil : dominant
            flagged = flags.contains { overlaps(NSRange(location: $0[0], length: $0[1] - $0[0]), sp[0], sp[1]) }
        } else {
            lang = mode == "oracle" ? (k < spanLangs.count ? spanLangs[k] : "en") : mode
            let word = ns.substring(with: r)
            let m = checker.checkSpelling(of: word, startingAt: 0, language: lang, wrap: false,
                                          inSpellDocumentWithTag: tag, wordCount: nil)
            flagged = m.location != NSNotFound
        }
        var guesses: [String] = []
        var correction = ""
        if flagged {
            guesses = checker.guesses(forWordRange: r, in: text, language: lang, inSpellDocumentWithTag: tag) ?? []
            correction = checker.correction(forWordRange: r, in: text, language: lang ?? checker.language(),
                                            inSpellDocumentWithTag: tag) ?? ""
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t1.uptimeNanoseconds) / 1e6
        outSpans.append(["flagged": flagged, "guesses": guesses, "correction": correction, "lang": lang ?? "", "ms": ms])
    }
    let out: [String: Any] = ["id": id, "flags": flags, "lang": dominant, "check_ms": checkMs, "spans": outSpans]
    if let d = try? JSONSerialization.data(withJSONObject: out), let s = String(data: d, encoding: .utf8) {
        print(s)
        fflush(stdout)
    }
}
