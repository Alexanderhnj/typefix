import SwiftUI
import TypefixEngine

enum SettingsTab: Int, CaseIterable, Identifiable {
    case general, languages, model, dictionary, apps, about
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .languages: return "Languages"
        case .model: return "AI Model"
        case .dictionary: return "Dictionary"
        case .apps: return "Apps"
        case .about: return "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .languages: return "globe"
        case .model: return "cpu"
        case .dictionary: return "book.closed"
        case .apps: return "square.grid.2x2"
        case .about: return "info.circle"
        }
    }
}

/// Settings: a glass tab strip, and pages that slide and fade into each other in the direction you move.
/// Every page has the same size, so the window never jumps.
struct SettingsView: View {
    @State private var tab: SettingsTab
    init(initial: SettingsTab = .general) { _tab = State(initialValue: initial) }
    @State private var forward = true
    @Namespace private var strip

    var body: some View {
        VStack(spacing: 0) {
            tabStrip
                .padding(.top, 12)
                .padding(.bottom, 4)
            ZStack {
                page(tab)
                    .id(tab)
                    .transition(.page(forward: forward))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .frame(width: 640, height: 480)
        .navigationTitle(tab.title)
    }

    private var tabStrip: some View {
        HStack(spacing: 2) {
            ForEach(SettingsTab.allCases) { t in
                TabButton(tab: t, selected: t == tab, namespace: strip) { select(t) }
            }
        }
        .padding(4)
        .glassCapsule(interactive: false)
    }

    /// The direction is set first, so the page that leaves already knows which way to go.
    private func select(_ t: SettingsTab) {
        guard t != tab else { return }
        forward = t.rawValue > tab.rawValue
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { tab = t }
        }
    }

    @ViewBuilder
    private func page(_ t: SettingsTab) -> some View {
        switch t {
        case .general: GeneralSettings()
        case .languages: LanguageSettings()
        case .model: ModelSettings()
        case .dictionary: DictionarySettings()
        case .apps: AppsSettings()
        case .about: AboutSettings()
        }
    }
}

private struct TabButton: View {
    let tab: SettingsTab
    let selected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .symbolEffect(.bounce, value: selected)
                Text(tab.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(hover ? .primary : .secondary))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.accentColor)  // flat, so the white text stays readable
                        .matchedGeometryEffect(id: "selected", in: namespace)
                } else if hover {
                    Capsule().fill(Color.primary.opacity(0.07))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

private struct PageMotion: ViewModifier {
    let x: CGFloat
    let blur: CGFloat
    let opacity: Double
    func body(content: Content) -> some View {
        content.offset(x: x).blur(radius: blur).opacity(opacity)
    }
}

extension AnyTransition {
    static func page(forward: Bool) -> AnyTransition {
        let d: CGFloat = forward ? 1 : -1
        return .asymmetric(
            insertion: .modifier(active: PageMotion(x: 36 * d, blur: 8, opacity: 0),
                                 identity: PageMotion(x: 0, blur: 0, opacity: 1)),
            removal: .modifier(active: PageMotion(x: -36 * d, blur: 8, opacity: 0),
                               identity: PageMotion(x: 0, blur: 0, opacity: 1)))
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            Section {
                Toggle("Check spelling", isOn: $model.enabled)
                Toggle(isOn: $model.autoFix.animation(.snappy)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fix typos automatically")
                        Text("Clear typos are fixed the moment you finish the word, only when Typefix is sure. Rest the pointer on a fixed word to undo it.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!model.enabled)
                Toggle(isOn: $model.wordHelp) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Word help")
                        Text("Press \(HotKeys.wordLabel) in a word for other ways to spell it, or other words that mean the same and fit the sentence. Use the arrow keys and Return to pick one, or click it.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.wordHelpTaken {
                            Text("Another app is using \(HotKeys.wordLabel), so it will not work until that app lets it go.")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .disabled(!model.enabled)
                Toggle(isOn: $model.wordHold) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Other words on press and hold")
                        Text("Press a word in a text field and hold for half a second. The words that mean the same open under it, the ones that fit your sentence first.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!model.enabled || !model.wordHelp)
                Toggle(isOn: $model.wordPill) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Other words on double-click")
                        Text("Double-click a word in a text field and an \u{201C}Other words\u{201D} button appears under it. It goes as soon as you type.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!model.enabled || !model.wordHelp)
                Toggle(isOn: $model.shortcuts) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keyboard shortcuts")
                        Text("\(HotKeys.fixLabel) fixes the underlined word nearest the caret. \(HotKeys.sentenceLabel) fixes every underlined word in the sentence you just typed. \(HotKeys.undoLabel) undoes the last fix in the field you are in.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.shortcutTaken {
                            Text("Another app is using one of these, so it will not work until that app lets it go.")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .disabled(!model.enabled)
            }
            Section {
                Toggle("Show \u{201C}did you mean\u{201D} hints", isOn: $model.showSuspicious)
                Toggle("Capital letters", isOn: $model.capitals)
                Toggle("Grammar", isOn: $model.grammar)
                HStack(spacing: 18) {
                    UnderlineSample(color: Mark.typo, label: "Spelling", dotted: false)
                    UnderlineSample(color: Mark.grammar, label: "Grammar", dotted: false)
                    UnderlineSample(color: Mark.wrongWord, label: "Did you mean", dotted: true)
                    UnderlineSample(color: Mark.fixed, label: "Fixed", dotted: false, straight: true)
                }
                .padding(.vertical, 4)
            } footer: {
                Text("Amber dots mark real words that look wrong where they are, like \u{201C}there\u{201D} for \u{201C}their\u{201D} or \u{201C}wan\u{201D} for \u{201C}want\u{201D}. With the AI model, Typefix fixes them automatically only when it is very sure. A yellow line marks grammar: a missing capital letter (the start of a sentence, \u{201C}I\u{201D}, names, weekdays, months, products like GitHub), a word typed twice, \u{201C}a\u{201D} or \u{201C}an\u{201D}, a missing apostrophe (\u{201C}dont\u{201D}) or a verb that does not fit (\u{201C}I has\u{201D}).")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open at login", isOn: $model.launchAtLogin)
                LabeledContent("Accessibility", value: model.trusted ? "Allowed" : "Not allowed")
                if !model.trusted {
                    Button("Allow Accessibility Access…") { model.requestTrust() }
                }
                Button("Show Welcome Window") { NotificationCenter.default.post(name: .showOnboarding, object: nil) }
            }
        }
        .formStyle(.grouped)
    }
}

/// The main language and the other languages to watch. English gets the full check; the others use
/// Apple's spell checker and only suggest.
struct LanguageSettings: View {
    @EnvironmentObject var model: AppModel
    private let languages = AppleSpelling.available()

    var body: some View {
        Form {
            Section {
                Picker("Main language", selection: $model.mainLanguage) {
                    ForEach(languages, id: \.code) { Text($0.name).tag($0.code) }
                }
            } footer: {
                Text("Used when a sentence is too short to tell which language it is in.")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(languages.filter { $0.code != model.mainLanguage }, id: \.code) { lang in
                    Toggle(lang.name, isOn: Binding(
                        get: { model.otherLanguages.contains(lang.code) },
                        set: { on in
                            if on { model.otherLanguages.append(lang.code) } else { model.otherLanguages.removeAll { $0 == lang.code } }
                        }))
                }
            } header: {
                Text("Also check")
            } footer: {
                Text("Typefix works out the language of each sentence and checks it in that language. Text clearly in a language you have not chosen is left alone. English gets everything: AI suggestions, grammar and automatic fixes. Other languages use the spell checker built into macOS and show suggestions without fixing anything automatically. English words in a sentence in another language are fine as they are.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// The optional AI model: what it does, its size, and Download / Remove.
struct ModelSettings: View {
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(colors: [Brand.top, Brand.bottom], startPoint: .top, endPoint: .bottom))
                        Image(systemName: "text.badge.checkmark").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                    }
                    .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Smarter suggestions").font(.system(size: 14, weight: .semibold))
                        Text("A small language model reads the words around a typo and puts the right fix first, so \u{201C}I hafe\u{201D} becomes \u{201C}I have\u{201D}, not \u{201C}I hate\u{201D}. It also catches real words used wrongly, like \u{201C}there\u{201D} for \u{201C}their\u{201D} or \u{201C}wan\u{201D} for \u{201C}want\u{201D}. It runs on this Mac and never sends anything anywhere. Without it, Typefix still finds and fixes misspelled words using its dictionaries.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                ModelStatusRow()
            } footer: {
                Text("Qwen3 0.6B (Apache 2.0), 4-bit. Downloaded from Hugging Face and checked against a fixed fingerprint before use.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Status, progress and the Download / Cancel / Remove button. Also used in the welcome window.
struct ModelStatusRow: View {
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var model: AppModel
    var compact = false

    private static let size = ByteCountFormatter.string(fromByteCount: ModelStore.totalBytes, countStyle: .file)

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: icon).foregroundStyle(tint).contentTransition(.symbolEffect(.replace))
                    Text(title).font(.system(size: 13, weight: .medium)).contentTransition(.opacity)
                }
                if case .downloading(let p) = models.state {
                    ProgressView(value: p).progressViewStyle(.linear).frame(maxWidth: compact ? 180 : 260)
                    Text(progressText(p)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                } else if models.state == .verifying {
                    ProgressView().progressViewStyle(.linear).frame(maxWidth: compact ? 180 : 260)
                } else if !compact || detail != nil {
                    Text(detail ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            button
        }
        .animation(.snappy, value: models.state)
    }

    @ViewBuilder
    private var button: some View {
        switch models.state {
        case .notInstalled, .failed:
            Button { models.download() } label: {
                Label(models.state == .notInstalled ? "Download" : "Try Again", systemImage: "arrow.down.circle")
            }
            .glassButton(prominent: true)
        case .downloading:
            Button("Cancel") { models.cancel() }.glassButton()
        case .verifying:
            EmptyView()
        case .installed:
            Button("Remove", role: .destructive) { models.remove() }.glassButton()
        }
    }

    private var icon: String {
        switch models.state {
        case .notInstalled: return "arrow.down.circle"
        case .downloading, .verifying: return "arrow.down.circle.dotted"
        case .installed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch models.state {
        case .installed: return .green
        case .failed: return .orange
        default: return Brand.coral
        }
    }

    private var title: String {
        switch models.state {
        case .notInstalled: return "Not installed"
        case .downloading: return "Downloading…"
        case .verifying: return "Checking the files…"
        case .installed: return model.engine == .dictionaryReady ? "Installed · loading" : "Installed · in use"
        case .failed: return "Download failed"
        }
    }

    private var detail: String? {
        switch models.state {
        case .notInstalled: return "\(Self.size) download"
        case .installed: return "\(Self.size) on this Mac"
        case .failed(let message): return message
        default: return nil
        }
    }

    private func progressText(_ p: Double) -> String {
        let done = ByteCountFormatter.string(fromByteCount: Int64(p * Double(ModelStore.totalBytes)), countStyle: .file)
        return "\(Int(p * 100))% · \(done) of \(Self.size)"
    }
}

struct UnderlineSample: View {
    let color: Color
    let label: String
    let dotted: Bool
    var straight = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 13))
            Group {
                if dotted {
                    Rectangle().fill(.clear).frame(height: 3)
                        .overlay(Line().stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.01, 4])))
                } else if straight {
                    Rectangle().fill(.clear).frame(height: 3)
                        .overlay(Line().stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: 1.6, lineCap: .round)))
                } else {
                    WaveLine().stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).frame(height: 3)
                }
            }
            .frame(width: 70)
        }
    }

    struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    }
}

struct DictionarySettings: View {
    @EnvironmentObject var dictionary: PersonalDictionary
    @EnvironmentObject var model: AppModel
    @State private var newWord = ""
    @State private var search = ""
    @State private var selection: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // the search field sits in the page, not the window's toolbar, so the tab bar never moves
            HStack(spacing: 8) {
                TextField("Add a word", text: $newWord).onSubmit(add)
                Button("Add", action: add).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                SearchField(text: $search).frame(width: 180)
            }
            List(selection: $selection) {
                ForEach(filtered, id: \.self) { w in
                    HStack {
                        Text(w)
                        if dictionary.learned.contains(w.lowercased()) {
                            Text("learned")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.12)))
                        }
                    }
                }
            }
            Toggle(isOn: $model.keepTypos) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep my typos as a test set")
                    Text("Each fix you pick or take back is saved with its sentence in a file on this Mac, never sent anywhere. Developers can measure Typefix on it with typefix-bench. Off unless you turn it on.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.keepTypos {
                        HStack(spacing: 10) {
                            Button("Show the File") { NSWorkspace.shared.activateFileViewerSelecting([TypoLog.url]) }
                            Button("Delete It") { TypoLog.forget() }
                        }
                        .controlSize(.small)
                    }
                }
            }
            Toggle(isOn: $model.learnWords) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Learn words I keep using")
                    Text("A word you leave as typed in \(WordLearner.timesNeeded) different messages is added here, marked \u{201C}learned\u{201D}, and so is a word you change back after a fix. Words that look like typos are not. Remove a word to unlearn it.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !dictionary.neverAuto.isEmpty {
                HStack {
                    Text("\(dictionary.neverAuto.count) \(dictionary.neverAuto.count == 1 ? "fix" : "fixes") you changed back \(dictionary.neverAuto.count == 1 ? "is" : "are") only suggested now, never made automatically.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(dictionary.neverAuto.sorted().joined(separator: ", "))
                    Spacer()
                    Button("Reset") { dictionary.allowAllAutoFixes() }
                }
            }
            if !dictionary.learnedFixes.isEmpty {
                HStack {
                    Text("Typefix remembers the fix you picked for \(dictionary.learnedFixes.count) \(dictionary.learnedFixes.count == 1 ? "word" : "words") and shows it first. Picked twice, it is made on its own.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(dictionary.learnedFixes.sorted { $0.key < $1.key }.map { "\($0.key) \u{2192} \($0.value.fix)" }.joined(separator: ", "))
                    Spacer()
                    Button("Forget") { dictionary.forgetPicks() }
                }
            }
            HStack {
                Text("\(dictionary.words.count) words").foregroundStyle(.secondary)
                Spacer()
                Button("Remove") { selection.forEach(dictionary.remove); selection.removeAll() }
                    .disabled(selection.isEmpty)
            }
        }
        .padding(20)
    }

    private var filtered: [String] {
        search.isEmpty ? dictionary.words : dictionary.words.filter { $0.localizedCaseInsensitiveContains(search) }
    }

    private func add() {
        let w = newWord.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return }
        withAnimation { dictionary.add(w) }
        newWord = ""
    }
}

struct AppsSettings: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Typefix is off in these apps.").foregroundStyle(.secondary)
            List {
                // the defaults also name apps that are not on this Mac
                ForEach(model.excluded.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }.sorted(), id: \.self) { id in
                    HStack {
                        AppIcon(bundleID: id)
                        Text(name(for: id))
                        Spacer()
                        Button { model.excluded.remove(id) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
            }
            Button("Add App…", action: pick)
        }
        .padding(20)
    }

    private func name(for id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
            model.excluded.insert(id)
        }
    }
}

struct AppIcon: View {
    let bundleID: String
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
        } else {
            Image(systemName: "app.dashed").frame(width: 20, height: 20)
        }
    }
}

struct AboutSettings: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(spacing: 14) {
            AppGlyph(size: 72)
            Text("Typefix").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .foregroundStyle(.secondary)
            Text("Spell checking runs entirely on this Mac: Hunspell dictionaries and, if you download it, a small language model (Qwen3 0.6B) that only ranks dictionary suggestions.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
            Text("Hunspell (MPL 1.1) · SCOWL / en_US dictionary · Stavekontrolden da_DK · SymSpell frequency list (MIT) · Qwen3 (Apache 2.0) · MLX (MIT) · WordNet 3.1 (WordNet License) · Sparkle (MIT)")
                .font(.system(size: 10.5))
                .multilineTextAlignment(.center)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: 400)
            if updater.available {
                HStack(spacing: 14) {
                    Toggle("Check for updates automatically", isOn: $updater.automatic)
                        .toggleStyle(.checkbox)
                    Button("Check Now") { updater.checkNow() }
                        .disabled(!updater.canCheck)
                }
                .padding(.top, 4)
                Text("Updates come from Typefix\u{2019}s GitHub releases and are checked against its signature before they install. The check sends only the app\u{2019}s version.")
                    .font(.system(size: 10.5))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: 380)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A small rounded search field that lives in the page.
private struct SearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear the search")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(focused ? Color.primary.opacity(0.45) : Color.primary.opacity(0.1), lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}
