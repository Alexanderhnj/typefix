import Foundation

/// Danish Mac (ISO) keyboard geometry for neighbour-key costs.
enum Keyboard {
    private static let position: [Character: (Double, Double)] = {
        var p: [Character: (Double, Double)] = [:]
        for (row, (keys, offset)) in [("qwertyuiopå", 0.0), ("asdfghjklæø", 0.25), ("zxcvbnm", 0.75)].enumerated() {
            for (col, k) in keys.enumerated() { p[k] = (Double(col) + offset, Double(row)) }
        }
        return p
    }()

    static func isNeighbour(_ a: Character, _ b: Character) -> Bool {
        guard a != b, let p = position[a], let q = position[b] else { return false }
        return hypot(p.0 - q.0, p.1 - q.1) <= 1.2
    }
}

/// Weighted OSA distance: the cost of a user typing `typed` when they meant `candidate`.
/// Cheap: neighbour keys, doubled letters, swapped letters, vowels, diacritics and sound-alike pairs.
public enum EditCost {
    static let vowels: Set<Character> = Set("aeiouyæøåéü")
    static let diacriticGroups: [Set<Character>] = [Set("aåæä"), Set("oøö"), Set("eéè"), Set("uü")]
    static let soundAlike: [Set<Character>] = [Set("ck"), Set("cs"), Set("sz"), Set("dt"), Set("vw"), Set("gk"), Set("bp")]

    /// A letter left out ("wich" for "which"). The most common slip when typing fast, so cheaper than a wrong letter
    /// that is not a neighbour key.
    nonisolated(unsafe) private(set) static var dropCost = 0.65

    /// For the benchmark only: tries another cost for a left-out letter.
    public static func setDropCost(_ c: Double) { dropCost = c }

    public static func cost(typed: String, candidate: String) -> Double {
        let t = Array(typed.lowercased()), c = Array(candidate.lowercased())
        let n = c.count, m = t.count
        let inf = 1e9
        var d = Array(repeating: Array(repeating: inf, count: m + 1), count: n + 1)
        d[0][0] = 0
        for i in 0...n {
            for j in 0...m {
                if i == 0 && j == 0 { continue }
                var best = inf
                if i > 0 { // user dropped c[i-1]
                    let doubled = (i > 1 && c[i - 1] == c[i - 2]) || (i < n && c[i - 1] == c[i])
                    best = min(best, d[i - 1][j] + (doubled ? 0.6 : dropCost))
                }
                if j > 0 { // user inserted t[j-1]
                    let x = t[j - 1]
                    let prev: Character? = j > 1 ? t[j - 2] : nil
                    let next: Character? = j < m ? t[j] : nil
                    let ic: Double
                    if x == prev || x == next { ic = 0.45 }
                    else if (prev.map { Keyboard.isNeighbour(x, $0) } ?? false)
                                || (next.map { Keyboard.isNeighbour(x, $0) } ?? false) { ic = 0.6 }
                    else { ic = 1.0 }
                    best = min(best, d[i][j - 1] + ic)
                }
                if i > 0 && j > 0 {
                    let a = c[i - 1], b = t[j - 1]
                    best = min(best, d[i - 1][j - 1] + substitution(a, b))
                    if i > 1 && j > 1 && a == t[j - 2] && c[i - 2] == b && a != b {
                        best = min(best, d[i - 2][j - 2] + 0.55)
                    }
                }
                d[i][j] = best
            }
        }
        return d[n][m]
    }

    static func substitution(_ a: Character, _ b: Character) -> Double {
        if a == b { return 0 }
        if diacriticGroups.contains(where: { $0.contains(a) && $0.contains(b) }) { return 0.4 }
        if Keyboard.isNeighbour(a, b) { return 0.5 }
        if vowels.contains(a) && vowels.contains(b) { return 0.7 }
        if soundAlike.contains(where: { $0.contains(a) && $0.contains(b) }) { return 0.7 }
        return 1.0
    }

    /// Plain optimal-string-alignment distance with an early exit above `limit`.
    static func osa(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        let n = a.count, m = b.count
        if n == 0 { return m }
        if m == 0 { return n }
        var prev2 = [Int](repeating: 0, count: m + 1)
        var prev = Array(0...m)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...m {
                let sub = a[i - 1] == b[j - 1] ? 0 : 1
                var v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + sub)
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    v = min(v, prev2[j - 2] + 1)
                }
                cur[j] = v
                rowMin = min(rowMin, v)
            }
            if rowMin > limit { return limit + 1 }
            (prev2, prev, cur) = (prev, cur, prev2)
        }
        return prev[m]
    }
}
