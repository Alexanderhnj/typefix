#if DEBUG
import SwiftUI
import TypefixEngine

/// Debug only: TYPEFIX_GALLERY=1 opens every Typefix surface in windows parked below the desktop, so they
/// can be captured with `screencapture -l` without covering anything on screen. Prints "name windowNumber".
@MainActor
enum Gallery {
    static var windows: [NSWindow] = []
    static var items: [UnderlineItem] = []

    static func open(model: AppModel) -> Bool {
        guard ProcessInfo.processInfo.environment["TYPEFIX_GALLERY"] != nil else { return false }
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        func add<V: View>(_ name: String, _ size: CGSize, dark: Bool = false, titled: Bool = false, _ view: V) {
            let w = NSWindow(contentRect: NSRect(origin: CGPoint(x: 40, y: 40), size: size),
                             styleMask: titled ? [.titled, .closable, .fullSizeContentView] : [.borderless],
                             backing: .buffered, defer: false)
            w.level = level
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            if titled { w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden }
            w.contentView = NSHostingView(rootView: view.environmentObject(model).environmentObject(model.dictionary).environmentObject(model.models))
            w.orderFront(nil)
            windows.append(w)
            print("\(name) \(w.windowNumber)")
        }
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            for (i, size) in [CGFloat(13), 16].enumerated() {
                let w = underlineScene(dark: dark, size: size, level: level, origin: CGPoint(x: 40 + CGFloat(i) * 600, y: 300))
                print("underline\(Int(size))-\(tag) \(w.windowNumber)")
            }
            add("card-\(tag)", CGSize(width: 560, height: 300), dark: dark, CardScene(flag: .unknown))
            add("card2-\(tag)", CGSize(width: 560, height: 300), dark: dark, CardScene(flag: .suspicious))
            add("menu-\(tag)", CGSize(width: 380, height: 520), dark: dark, MenuScene())
            for step in 0..<3 {
                add("onboarding\(step)-\(tag)", CGSize(width: 560, height: 600), dark: dark, titled: true,
                    OnboardingView(close: {}, step: step))
            }
            for t in [SettingsTab.general, .languages, .dictionary] {
                add("settings-\(t.title.lowercased())-\(tag)", CGSize(width: 640, height: 480), dark: dark, titled: true,
                    SettingsView(initial: t))
            }
        }
        fflush(stdout)
        return true
    }
}

/// A real text view with real underline layers on top, placed with the same kind of rects AX returns.
@MainActor
private func underlineScene(dark: Bool, size: CGFloat, level: NSWindow.Level, origin: CGPoint) -> NSWindow {
    let screen = NSScreen.main!
    let w = OverlayWindow(screen: screen)
    w.level = level
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.isOpaque = true
    w.backgroundColor = .textBackgroundColor
    w.setFrame(NSRect(origin: origin, size: CGSize(width: 560, height: 150)), display: false)
    let text = "Hi Sara, I hafe a meeting tomorow, it will eb fine.\nThanks forthe quick reply, whic one makes sence?"
    let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 150))
    tv.string = text
    tv.font = .systemFont(ofSize: size)
    tv.textContainerInset = NSSize(width: 24, height: 24)
    tv.drawsBackground = false
    w.contentView!.addSubview(tv)
    w.orderFront(nil)
    tv.layoutManager?.ensureLayout(for: tv.textContainer!)
    let ns = text as NSString
    let words: [(String, Flag)] = [("hafe", .unknown), ("tomorow", .unknown), ("eb", .suspicious), ("forthe", .unknown),
                                   ("whic", .unknown), ("sence", .unknown)]
    for (k, (word, flag)) in words.enumerated() {
        let r = tv.firstRect(forCharacterRange: ns.range(of: word), actualRange: nil)
        let item = UnderlineItem(in: w, rect: r, flag: flag, drawIn: false)
        if k == 1 { item.setHighlighted(true) }
        Gallery.items.append(item)
    }
    Gallery.windows.append(w)
    return w
}

/// A document with an underlined word and the fix card under it.
private struct CardScene: View {
    let flag: Flag
    @StateObject private var state = SuggestionState()

    var body: some View {
        let word = flag == .unknown ? "tomorow" : "eb"
        ZStack(alignment: .topLeading) {
            Color(nsColor: .textBackgroundColor)
            Text("Hi Sara, I have a meeting \(word) at nine, it will be fine.\\nThanks for the quick reply!")
                .font(.system(size: 15))
                .foregroundStyle(.primary)
                .padding(.top, 34).padding(.leading, 40)
            SuggestionCard(state: state)
                .offset(x: flag == .unknown ? 196 : 196, y: 40)
        }
        .onAppear {
            state.finding = Finding(id: "x#0", range: NSRange(location: 0, length: word.count), word: word, flag: flag,
                                    suggestions: flag == .unknown ? ["tomorrow", "tomorrows"] : ["be", "web", "ebb"],
                                    autoFixable: false, ranked: true)
            state.appeared = true
        }
    }
}

private struct MenuScene: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [.blue.opacity(0.5), .purple.opacity(0.4), .orange.opacity(0.3)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            MenuView()
                .glassSurface(cornerRadius: 18)
        }
    }
}
#endif
