import Foundation

/// Original Metaphone, ported from jellyfish (MIT) so the Swift engine matches the Phase 0 harness.
public enum Metaphone {
    public static func encode(_ word: String) -> String {
        // NFKD like jellyfish: "å" becomes "a" + a combining ring, which no rule matches.
        var s = word.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars.map { Character($0) }
        for p in ["kn", "gn", "pn", "wr", "ae"] where s.starts(with: Array(p)) {
            s.removeFirst()
            break
        }
        var out: [Character] = []
        var i = 0
        func at(_ k: Int) -> Character? { k >= 0 && k < s.count ? s[k] : nil }
        func isIn(_ c: Character?, _ set: String) -> Bool { c.map { set.contains($0) } ?? false }
        while i < s.count {
            let c = s[i], next = at(i + 1), nextnext = at(i + 2)
            if c == next && c != "c" { i += 1; continue }
            switch c {
            case "a", "e", "i", "o", "u":
                if i == 0 || s[i - 1] == " " { out.append(c) }
            case "b":
                if !(next == nil && i > 0 && s[i - 1] == "m") { out.append("b") }  // silent in "thumb"
            case "c":
                if (next == "i" && nextnext == "a") || next == "h" { out.append("x"); i += 1 }
                else if isIn(next, "iey") { out.append("s"); i += 1 }
                else { out.append("k") }
            case "d":
                if next == "g" && isIn(nextnext, "iey") { out.append("j"); i += 2 }
                else { out.append("t") }
            case "f", "j", "l", "m", "n", "r":
                out.append(c)
            case "g":
                if next == "n" && i + 2 == s.count { i += 1 }  // final "gn" is silent, as in jellyfish ("sign")
                else if isIn(next, "iey") { out.append("j") }
                else if next == "h" && !isIn(nextnext, "aeiou") { i += 1 }
                else { out.append("k") }
            case "h":
                if i == 0 || isIn(next, "aeiou") || !"aeiou".contains(s[i - 1]) { out.append("h") }
            case "k":
                if i == 0 || s[i - 1] != "c" { out.append("k") }
            case "p":
                if next == "h" { out.append("f"); i += 1 } else { out.append("p") }
            case "q":
                out.append("k")
            case "s":
                if next == "h" { out.append("x"); i += 1 }
                else if next == "i" && isIn(nextnext, "oa") { out.append("x"); i += 2 }
                else { out.append("s") }
            case "t":
                if next == "i" && isIn(nextnext, "oa") { out.append("x") }
                else if next == "h" { out.append("0"); i += 1 }
                else if next != "c" || nextnext != "h" { out.append("t") }
            case "v":
                out.append("f")
            case "w":
                if i == 0 && next == "h" { i += 1; out.append("w") }
                else if isIn(next, "aeiou") { out.append("w") }
            case "x":
                if i == 0 {
                    out.append(next == "h" || (next == "i" && isIn(nextnext, "oa")) ? "x" : "s")
                } else {
                    out.append("k"); out.append("s")
                }
            case "y":
                if isIn(next, "aeiou") { out.append("y") }
            case "z":
                out.append("s")
            case " ":
                if let last = out.last, last != " " { out.append(" ") }
            default:
                break
            }
            i += 1
        }
        return String(out).uppercased()
    }
}
