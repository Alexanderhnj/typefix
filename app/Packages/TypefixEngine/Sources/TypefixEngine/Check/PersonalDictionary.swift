import Combine
import Foundation

/// Words the user taught Typefix. Stored as JSON in Application Support. On first run it also imports the
/// words macOS learned for this user (~/Library/Spelling/LocalDictionary).
public final class PersonalDictionary: ObservableObject {
    @Published public private(set) var words: [String] = []
    /// Words Typefix learned by itself (lower case), shown as "learned" in Settings.
    @Published public private(set) var learned: Set<String> = []
    /// How many times each red word was left as typed, and words the user corrected (never learned).
    private var sightings: [String: Int] = [:]
    private var corrections: Set<String> = []
    /// Where each red word was seen, so the same message seen twice counts once.
    private var places: [String: [UInt32]] = [:]
    /// Words the user changed back after an automatic fix (lower case): underlined, never fixed on their own.
    @Published public private(set) var neverAuto: Set<String> = []
    /// Fixes the user picked, by the word as typed (lower case): fix -> how many times. Only the two words are
    /// kept, never the text around them.
    private var picks: [String: [String: Int]] = [:]
    /// The fix most picked for each word, for the engine.
    @Published public private(set) var learnedFixes: [String: LearnedFix] = [:]

    private let url: URL

    /// `directory`: where the files live, by default Application Support.
    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Typefix", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("PersonalDictionary.json")
    }

    private var learningURL: URL { url.deletingLastPathComponent().appendingPathComponent("Learning.json") }

    private struct Learning: Codable {
        var learned: [String] = []
        var sightings: [String: Int] = [:]
        var corrections: [String] = []
        // optional: files from earlier versions do not have them
        var places: [String: [UInt32]]?
        var neverAuto: [String]?
        var picks: [String: [String: Int]]?
    }

    public var set: Set<String> { Set(words.map { $0.lowercased() }) }

    public func load() {
        if let data = try? Data(contentsOf: learningURL), let l = try? JSONDecoder().decode(Learning.self, from: data) {
            learned = Set(l.learned); sightings = l.sightings; corrections = Set(l.corrections)
            places = l.places ?? [:]; neverAuto = Set(l.neverAuto ?? [])
            picks = l.picks ?? [:]; publishFixes()
        }
        if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([String].self, from: data) {
            words = list
            return
        }
        let system = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Spelling/LocalDictionary")
        if let text = try? String(contentsOf: system, encoding: .utf8) {
            words = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        save()
    }

    public func add(_ word: String) {
        guard !set.contains(word.lowercased()) else { return }
        if picks.removeValue(forKey: word.lowercased()) != nil { publishFixes(); saveLearning() }
        words.append(word)
        words.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        save()
    }

    public func remove(_ word: String) {
        words.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        let lw = word.lowercased()
        if learned.remove(lw) != nil {
            // taken out by the user: do not learn it again
            sightings.removeValue(forKey: lw)
            places.removeValue(forKey: lw)
            corrections.insert(lw)
            saveLearning()
        }
        save()
    }

    public func markCorrected(_ lw: String) {
        guard !corrections.contains(lw) else { return }
        corrections.insert(lw)
        sightings.removeValue(forKey: lw)
        places.removeValue(forKey: lw)
        if corrections.count > 2000 { corrections.removeFirst() }
        saveLearning()
    }

    /// The correction was taken back.
    public func clearCorrection(_ lw: String) {
        if corrections.remove(lw) != nil { saveLearning() }
    }

    /// The user picked `fix` for `typed`. Picked twice, it is made on its own from then on.
    public func picked(_ typed: String, _ fix: String) {
        let lw = typed.lowercased()
        guard lw != fix.lowercased(), !fix.isEmpty else { return }
        picks[lw, default: [:]][fix, default: 0] += 1
        if picks.count > 2000, let rare = picks.min(by: { $0.value.values.reduce(0, +) < $1.value.values.reduce(0, +) })?.key {
            picks.removeValue(forKey: rare)
        }
        publishFixes()
        saveLearning()
    }

    /// The user took back `fix` for `typed`: it is no longer the one they pick.
    public func rejected(_ typed: String, _ fix: String) {
        let lw = typed.lowercased()
        guard picks[lw]?.removeValue(forKey: fix) != nil else { return }
        if picks[lw]?.isEmpty == true { picks.removeValue(forKey: lw) }
        publishFixes()
        saveLearning()
    }

    /// Forgets every fix the user picked.
    public func forgetPicks() {
        picks.removeAll()
        publishFixes()
        saveLearning()
    }

    private func publishFixes() {
        learnedFixes = picks.compactMapValues { fixes in
            fixes.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }.map { LearnedFix(fix: $0.key, times: $0.value) }
        }
    }

    /// The user put `word` back after Typefix changed it, and it is not a word Typefix knows: it is one of their
    /// own, so it joins the dictionary now, marked as learned. Returns false when it was there already.
    @discardableResult
    public func learnNow(_ word: String) -> Bool {
        let lw = word.lowercased()
        sightings.removeValue(forKey: lw)
        places.removeValue(forKey: lw)
        corrections.remove(lw)
        neverAuto.remove(lw)  // nothing left to leave alone: it is not a typo any more
        guard !set.contains(lw) else { saveLearning(); return false }
        learned.insert(lw)
        add(word)
        saveLearning()
        return true
    }

    /// How a real word the user put back is kept: with the fix they did not want. "there" changed back from
    /// "their" stays as typed, but "there" is still fixed to "they're" where that is meant.
    private static func pair(_ word: String, _ fix: String) -> String { "\(word.lowercased()) \u{2192} \(fix.lowercased())" }

    /// Only this fix for a real word is never made again on its own, not every fix for it.
    public func neverFixAutomatically(_ word: String, to fix: String) {
        let gone = neverAuto.remove(word.lowercased()) != nil
        if neverAuto.insert(Self.pair(word, fix)).inserted || gone { saveLearning() }
    }

    /// True when the user has taken this fix back before, so it is only suggested.
    public func leavesAlone(_ word: String, fix: String?) -> Bool {
        neverAuto.contains(word.lowercased()) || fix.map { neverAuto.contains(Self.pair(word, $0)) } == true
    }

    public func neverFixAutomatically(_ lw: String) {
        if neverAuto.insert(lw).inserted { saveLearning() }
    }

    /// `fix`: the one they picked now, which may be made on its own again too.
    public func allowAutoFix(_ lw: String, fix: String? = nil) {
        let word = neverAuto.remove(lw) != nil
        let pair = fix.map { neverAuto.remove(Self.pair(lw, $0)) != nil } ?? false
        if word || pair { saveLearning() }
    }

    public func allowAllAutoFixes() {
        neverAuto.removeAll()
        saveLearning()
    }

    /// The user left `word` as typed in the message identified by `place`. Learns it (returns true) at
    /// `needed` different messages.
    public func sighted(_ word: String, place: UInt32, needed: Int) -> Bool {
        let lw = word.lowercased()
        guard !corrections.contains(lw), !set.contains(lw), places[lw]?.contains(place) != true else { return false }
        let n = sightings[lw, default: 0] + 1
        if n >= needed {
            sightings.removeValue(forKey: lw)
            places.removeValue(forKey: lw)
            learned.insert(lw)
            add(word)
            saveLearning()
            return true
        }
        sightings[lw] = n
        places[lw, default: []].append(place)
        if sightings.count > 1000 {  // forget the words seen least
            for (k, _) in sightings.sorted(by: { $0.value < $1.value }).prefix(200) {
                sightings.removeValue(forKey: k)
                places.removeValue(forKey: k)
            }
        }
        saveLearning()
        return false
    }

    private func saveLearning() {
        let l = Learning(learned: learned.sorted(), sightings: sightings, corrections: corrections.sorted(),
                         places: places, neverAuto: neverAuto.sorted(), picks: picks)
        if let data = try? JSONEncoder().encode(l) { try? data.write(to: learningURL, options: .atomic) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(words) { try? data.write(to: url, options: .atomic) }
    }
}
