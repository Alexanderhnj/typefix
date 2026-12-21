import AppKit
import ApplicationServices
import Combine
import ServiceManagement
import TypefixEngine

struct FrontApp: Equatable {
    let name: String
    let bundleID: String
    let icon: NSImage?
    static func == (a: FrontApp, b: FrontApp) -> Bool { a.bundleID == b.bundleID }
}

/// Today's counters, shown in the menu.
struct DayStats: Codable, Equatable {
    var day: String
    var checked = 0
    var caught = 0
    var fixed = 0
    static var today: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }
}

/// How long checks take, over the last 100: the whole check and the part spent reading the field.
struct CheckSpeed: Equatable {
    private(set) var checks: [Double] = []
    private(set) var reads: [Double] = []
    mutating func add(ms: Double, readMs: Double) {
        checks.append(ms); reads.append(readMs)
        if checks.count > 100 { checks.removeFirst(); reads.removeFirst() }
    }
    var enough: Bool { checks.count >= 10 }
    static func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
    var typical: Double { Self.median(checks) }
    var slow: Double { checks.isEmpty ? 0 : checks.sorted()[min(checks.count - 1, checks.count * 95 / 100)] }
    var reading: Double { Self.median(reads) }
}

/// Everything the menu, settings and onboarding show. Main thread only.
@MainActor
final class AppModel: ObservableObject {
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "enabled"); onChange?() } }
    @Published var excluded: Set<String> { didSet { defaults.set(Array(excluded), forKey: "excluded"); onChange?() } }
    /// Apps where typos are only underlined, never fixed on their own.
    @Published var underlineOnly: Set<String> { didSet { defaults.set(Array(underlineOnly), forKey: "underlineOnly") } }
    /// How long recent checks took, for the menu: from reading the field to the final underlines (ms).
    @Published private(set) var speed = CheckSpeed()
    @Published var showSuspicious: Bool { didSet { defaults.set(showSuspicious, forKey: "showSuspicious"); onChange?() } }
    /// Capital letters at sentence starts, "I", names, weekdays and months (yellow, fixed in auto mode).
    @Published var capitals: Bool { didSet { defaults.set(capitals, forKey: "capitals"); onChange?() } }
    /// Repeated words, "a"/"an", missing apostrophes, verbs that do not agree (yellow).
    @Published var grammar: Bool { didSet { defaults.set(grammar, forKey: "grammar"); onChange?() } }
    /// The language assumed when a sentence is too short to tell, and the other languages to check.
    /// Sentences clearly in any other language are left alone.
    /// Red words the user keeps leaving as typed go into the dictionary by themselves.
    @Published var learnWords: Bool { didSet { defaults.set(learnWords, forKey: "learnWords"); onChange?() } }
    /// Keep the user's own typos and their fixes on this Mac, as a test set (off unless turned on).
    @Published var keepTypos: Bool { didSet { defaults.set(keepTypos, forKey: "keepTypos") } }
    @Published var mainLanguage: String { didSet { defaults.set(mainLanguage, forKey: "mainLanguage"); onChange?() } }
    @Published var otherLanguages: [String] { didSet { defaults.set(otherLanguages, forKey: "otherLanguages"); onChange?() } }
    /// Auto mode: clear typos are fixed the moment the word is finished (and can be undone).
    @Published var autoFix: Bool { didSet { defaults.set(autoFix, forKey: "autoFix"); onChange?() } }
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published var engine: EngineState = .loading
    @Published var frontApp: FrontApp?
    @Published private(set) var stats: DayStats
    /// The fixes made since launch, newest first. In memory only: nothing the user typed goes to disk.
    @Published var recentFixes: [FixRecord<AXUIElement>] = []
    var onUndoFix: ((String) -> Void)?
    var onClearFixes: (() -> Void)?
    /// Global shortcuts: fix the typo nearest the caret, undo the last fix.
    @Published var shortcuts: Bool { didSet { defaults.set(shortcuts, forKey: "shortcuts"); onChange?() } }
    @Published var shortcutTaken = false
    /// Word help (⌃⌥W): spellings, or other words, for the word at the caret. On unless turned off.
    @Published var wordHelp: Bool { didSet { defaults.set(wordHelp, forKey: "wordHelp"); onChange?() } }
    @Published var wordHelpTaken = false
    /// An "Other words" button under a word the user double-clicks.
    @Published var wordPill: Bool { didSet { defaults.set(wordPill, forKey: "wordPill"); onChange?() } }
    /// The word card on a word the user presses and holds.
    @Published var wordHold: Bool { didSet { defaults.set(wordHold, forKey: "wordHold"); onChange?() } }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    let dictionary = PersonalDictionary()
    let models = ModelStore()
    var onChange: (() -> Void)?
    private let defaults = UserDefaults.standard
    private var trustTimer: Timer?

    init() {
        defaults.register(defaults: ["enabled": true, "showSuspicious": true, "autoFix": true, "capitals": true,
                                      "grammar": true, "learnWords": true, "wordHelp": true,
                                      "wordPill": true, "wordHold": true])
        enabled = defaults.bool(forKey: "enabled")
        showSuspicious = defaults.bool(forKey: "showSuspicious")
        autoFix = defaults.bool(forKey: "autoFix")
        capitals = defaults.bool(forKey: "capitals")
        grammar = defaults.bool(forKey: "grammar")
        learnWords = defaults.bool(forKey: "learnWords")
        keepTypos = defaults.bool(forKey: "keepTypos")
        shortcuts = defaults.bool(forKey: "shortcuts")
        wordHelp = defaults.bool(forKey: "wordHelp")
        wordPill = defaults.bool(forKey: "wordPill")
        wordHold = defaults.bool(forKey: "wordHold")
        mainLanguage = defaults.string(forKey: "mainLanguage") ?? "en"
        otherLanguages = defaults.stringArray(forKey: "otherLanguages") ?? ["da"]
        let apps = ExcludedApps.merged(stored: defaults.stringArray(forKey: "excluded"),
                                       offered: defaults.stringArray(forKey: "excludedOffered"))
        excluded = apps.excluded
        underlineOnly = Set(defaults.stringArray(forKey: "underlineOnly") ?? [])
        defaults.set(Array(apps.excluded), forKey: "excluded")
        defaults.set(Array(apps.offered), forKey: "excludedOffered")
        if let data = defaults.data(forKey: "stats"), let s = try? JSONDecoder().decode(DayStats.self, from: data),
           s.day == DayStats.today {
            stats = s
        } else {
            stats = DayStats(day: DayStats.today)
        }
        dictionary.load()
    }

    var isActiveHere: Bool {
        guard enabled, let app = frontApp else { return enabled }
        return !excluded.contains(app.bundleID)
    }

    func toggleCurrentApp() {
        guard let id = frontApp?.bundleID else { return }
        if excluded.contains(id) { excluded.remove(id) } else { excluded.insert(id) }
    }

    /// What Typefix does in one app: fix clear typos, only underline, or nothing.
    enum AppMode: String, CaseIterable { case fix = "Fix", underline = "Underline", off = "Off" }

    func mode(of app: String) -> AppMode {
        excluded.contains(app) ? .off : underlineOnly.contains(app) ? .underline : .fix
    }

    func setMode(_ mode: AppMode, of app: String) {
        if mode == .off { excluded.insert(app) } else { excluded.remove(app) }
        if mode == .underline { underlineOnly.insert(app) } else { underlineOnly.remove(app) }
    }

    func recordCheck(ms: Double, readMs: Double) { speed.add(ms: ms, readMs: readMs) }

    func count(checked: Int = 0, caught: Int = 0, fixed: Int = 0) {
        if stats.day != DayStats.today { stats = DayStats(day: DayStats.today) }
        stats.checked += checked
        stats.caught += caught
        stats.fixed += fixed
        if let data = try? JSONEncoder().encode(stats) { defaults.set(data, forKey: "stats") }
    }

    // MARK: Accessibility permission

    func refreshTrust() {
        #if DEBUG
        if let pretended { trusted = pretended; return }
        #endif
        trusted = AXIsProcessTrusted()
    }

    #if DEBUG
    private var pretended: Bool?
    /// For the gallery: shows the screens with or without the permission, with made-up counters.
    func pretend(trusted on: Bool, checked: Int = 0, caught: Int = 0, fixed: Int = 0) {
        pretended = on
        trusted = on
        stats = DayStats(day: DayStats.today, checked: checked, caught: caught, fixed: fixed)
    }
    #endif

    /// Asks macOS to show the Accessibility prompt and opens the right Settings pane.
    func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        watchTrust()
    }

    /// Polls until the permission is granted. Handlers from every caller run once, in order.
    func watchTrust(onGranted: (() -> Void)? = nil) {
        if let onGranted { grantedHandlers.append(onGranted) }
        guard trustTimer == nil else { return }
        trustTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                self.refreshTrust()
                guard self.trusted else { return }
                t.invalidate()
                self.trustTimer = nil
                let handlers = self.grantedHandlers
                self.grantedHandlers.removeAll()
                handlers.forEach { $0() }
                self.onTrusted?()
            }
        }
    }

    private var grantedHandlers: [() -> Void] = []
    var onTrusted: (() -> Void)?
}
