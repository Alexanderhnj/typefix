import Cocoa
import SwiftUI
import TypefixEngine

/// The word card (⌃⌥W): spellings for a word that is not spelled right yet, or other words for one that is, in a
/// glass card under the word. Like the fix card it never takes focus from the app being typed in. While it is
/// open, the arrow keys move between the words, Return or Tab puts the chosen one in and Escape closes it; any
/// other key closes it and types as usual.
@MainActor
final class WordCardController {
    var onPick: ((WordHelp, String) -> Void)?

    private let panel: SuggestionPanel
    private let host: FirstClickHostingView<WordCardView>
    private let state = WordCardState()
    private let keys = CardKeys()
    private(set) var help: WordHelp?
    /// Which reading of the field the card belongs to, so a late answer for an earlier word is dropped.
    private(set) var ticket = 0
    private var anchor: CGRect = .zero

    init() {
        host = FirstClickHostingView(rootView: WordCardView(state: state))
        panel = SuggestionPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120))
        panel.contentView = host
        state.pick = { [weak self] i in self?.choose(i) }
        keys.onKey = { [weak self] key in
            guard let self else { return }
            switch key {
            case .previous: self.move(-1)
            case .next: self.move(1)
            case .choose: self.choose(self.state.selected)
            case .close, .other: self.hide()
            }
        }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    /// Opens the card under `rect` at once, with the word and a quiet placeholder while the options are found.
    /// Returns the ticket that `show` must bring.
    @discardableResult
    func open(word: String, under rect: CGRect) -> Int {
        ticket += 1
        help = nil
        anchor = rect
        state.word = word
        state.kind = nil
        state.message = nil
        state.options = []
        state.selected = 0
        state.ranked = false
        present(fresh: true)
        keys.start()
        return ticket
    }

    /// Fills the card in, or brings the model's order. Keeps the chosen word chosen when the order changes.
    func show(_ h: WordHelp, ticket t: Int) {
        guard t == ticket, panel.isVisible else { return }
        let chosen = state.options.indices.contains(state.selected) ? state.options[state.selected] : nil
        help = h
        withAnimation(.snappy(duration: 0.24)) {
            state.word = h.word
            state.kind = h.kind
            state.options = h.options
            state.ranked = h.ranked
            // the first word stays the default until the user moves
            state.selected = state.moved ? (chosen.flatMap { h.options.firstIndex(of: $0) } ?? 0) : 0
        }
        present(fresh: false)
    }

    /// Nothing to help with here (no word at the caret): the card says so for a moment, then goes.
    func nothing(ticket t: Int, _ message: String = "Put the caret in a word, or select one") {
        guard t == ticket, panel.isVisible else { return }
        withAnimation(.snappy(duration: 0.2)) { state.message = message }
        present(fresh: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self, self.ticket == t else { return }
            self.hide()
        }
    }

    private func move(_ step: Int) {
        guard !state.options.isEmpty else { return }
        state.moved = true
        withAnimation(.snappy(duration: 0.16)) {
            state.selected = (state.selected + step + state.options.count) % state.options.count
        }
    }

    private func choose(_ i: Int) {
        guard let h = help, h.options.indices.contains(i) else { hide(); return }
        let word = h.options[i]
        hide()
        onPick?(h, word)
    }

    private func present(fresh: Bool) {
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let rect = anchor
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        // the card sits 16 pt inside the panel (room for its shadow)
        var origin = CGPoint(x: rect.minX - 28, y: rect.minY + 12 - size.height)
        if origin.y < visible.minY { origin.y = rect.maxY - 12 }  // no room below: show above the word
        origin.x = min(max(origin.x, visible.minX + 6), visible.maxX - size.width - 6)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        if fresh {
            state.appeared = false
            panel.orderFrontRegardless()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { state.appeared = true }
        }
    }

    func hide() {
        keys.stop()
        ticket += 1
        guard panel.isVisible else { return }
        withAnimation(.easeOut(duration: 0.14)) { state.appeared = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.state.appeared else { return }
            self.panel.orderOut(nil)
            self.help = nil
            self.state.moved = false
        }
    }
}

@MainActor
final class WordCardState: ObservableObject {
    @Published var word = ""
    /// Nil while the options are being found.
    @Published var kind: WordHelp.Kind?
    @Published var options: [String] = []
    /// Shown instead of the words, when there is nothing to offer.
    @Published var message: String?
    @Published var selected = 0
    @Published var ranked = false
    @Published var appeared = false
    var moved = false
    var pick: (Int) -> Void = { _ in }
}

struct WordCardView: View {
    @ObservedObject var state: WordCardState

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if let message = state.message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 3)
            } else if state.kind == nil {
                placeholder
            } else if state.options.isEmpty {
                Text(state.kind == .synonyms ? "No other words found" : "No spellings found")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 3)
            } else {
                ChipFlow(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(state.options.enumerated()), id: \.element) { i, option in
                        WordChip(text: option, selected: i == state.selected) { state.pick(i) }
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 360, alignment: .leading)
            }
            Divider().opacity(0.5)
            hints
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(minWidth: 220, alignment: .leading)
        .fixedSize()
        .glassSurface(cornerRadius: 18)
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        .padding(16)  // room for the shadow inside the transparent panel
        .scaleEffect(state.appeared ? 1 : 0.92, anchor: .topLeading)
        .opacity(state.appeared ? 1 : 0)
        .offset(y: state.appeared ? 0 : -4)
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: state.kind == .synonyms ? "book.closed" : "textformat.abc")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .contentTransition(.symbolEffect(.replace))
            Text(state.kind == .synonyms ? "Other words" : state.kind == .spelling ? "Spelling" : "Word help")
                .contentTransition(.opacity)
            Spacer(minLength: 14)
            Text(state.word)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if state.kind != nil && !state.ranked && !state.options.isEmpty {
                // the model is still reading the sentence: the order may change
                ProgressView().controlSize(.mini).transition(.opacity)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
    }

    private var placeholder: some View {
        HStack(spacing: 6) {
            ForEach([58.0, 74.0, 50.0], id: \.self) { w in
                Capsule().fill(Color.primary.opacity(0.07)).frame(width: w, height: 27)
            }
        }
        .modifier(Shimmer())
    }

    private var hints: some View {
        HStack(spacing: 12) {
            Hint(keys: "\u{2190} \u{2192}", label: "choose")
            Hint(keys: "\u{21A9}", label: "replace")
            Hint(keys: "esc", label: "close")
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 1)
    }
}

private struct Hint: View {
    let keys: String
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.07)))
            Text(label).font(.system(size: 11))
        }
        .foregroundStyle(.tertiary)
    }
}

/// One word on the card. The chosen one is filled with the accent colour; the pointer lifts the others.
struct WordChip: View {
    let text: String
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background {
                    Capsule().fill(selected ? AnyShapeStyle(Color.accentColor.gradient)
                                   : AnyShapeStyle(Color.primary.opacity(hover ? 0.12 : 0.06)))
                }
                .contentShape(Capsule())
                .scaleEffect(hover && !selected ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy(duration: 0.16)) { hover = h } }
    }
}

/// Lays the words out in rows, wrapping to a new row when the next word does not fit.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? 360, subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > maxWidth, !current.items.isEmpty {
                rows.append(current)
                current = ([i], size.width, size.height)
            } else {
                current = (current.items + [i], needed, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// A soft light that sweeps across the placeholder while the options are found.
private struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, .white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: g.size.width * 0.5)
                        .offset(x: phase * g.size.width)
                }
                .mask(content)
                .allowsHitTesting(false)
            }
            .onAppear {
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { phase = 1.5 }
            }
    }
}

/// The small glass button that appears under a word the user double-clicks in a text field: "Other words". It
/// only shows when there are other words to offer, never takes focus, and goes as soon as the user types,
/// clicks elsewhere or scrolls, or after a few seconds.
@MainActor
final class WordPillController {
    var onOpen: ((WordHelp, CGRect) -> Void)?
    private let panel: SuggestionPanel
    private let host: FirstClickHostingView<WordPillView>
    private let state = WordPillState()
    private var help: WordHelp?
    private var anchor: CGRect = .zero
    private var hideWork: DispatchWorkItem?

    init() {
        host = FirstClickHostingView(rootView: WordPillView(state: state))
        panel = SuggestionPanel(contentRect: NSRect(x: 0, y: 0, width: 140, height: 40))
        panel.contentView = host
        state.open = { [weak self] in
            guard let self, let help = self.help else { return }
            let rect = self.anchor
            self.hide()
            self.onOpen?(help, rect)
        }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    func show(_ h: WordHelp, under rect: CGRect) {
        help = h
        anchor = rect
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = CGPoint(x: rect.minX - 12, y: rect.minY + 8 - size.height)
        if origin.y < visible.minY { origin.y = rect.maxY - 8 }
        origin.x = min(max(origin.x, visible.minX + 6), visible.maxX - size.width - 6)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        state.appeared = false
        panel.orderFrontRegardless()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { state.appeared = true }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
            self.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Brings the model's order once it is ready, for when the pill is clicked.
    func update(_ h: WordHelp) {
        guard let old = help, old.range == h.range, old.word == h.word else { return }
        help = h
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        help = nil
        guard panel.isVisible else { return }
        withAnimation(.easeOut(duration: 0.12)) { state.appeared = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
            guard let self, !self.state.appeared else { return }
            self.panel.orderOut(nil)
        }
    }
}

@MainActor
final class WordPillState: ObservableObject {
    @Published var appeared = false
    var open: () -> Void = {}
}

struct WordPillView: View {
    @ObservedObject var state: WordPillState
    @State private var hover = false

    var body: some View {
        Button { state.open() } label: {
            HStack(spacing: 5) {
                Image(systemName: "book.closed").symbolRenderingMode(.hierarchical).foregroundStyle(Color.accentColor)
                Text("Other words")
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassCapsule(interactive: true)
        .shadow(color: .black.opacity(hover ? 0.2 : 0.14), radius: hover ? 10 : 8, y: 4)
        .scaleEffect(hover ? 1.04 : 1)
        .onHover { h in withAnimation(.snappy(duration: 0.16)) { hover = h } }
        .padding(12)  // room for the shadow inside the transparent panel
        .scaleEffect(state.appeared ? 1 : 0.85, anchor: .top)
        .opacity(state.appeared ? 1 : 0)
        .offset(y: state.appeared ? 0 : -3)
    }
}

/// The keys the word card listens to while it is open, taken before the app sees them: the arrows, Return, Tab
/// and Escape. Every other key closes the card and goes on to the app untouched, so typing is never held up.
/// The tap is only on while the card is open.
final class CardKeys: @unchecked Sendable {
    enum Key { case previous, next, choose, close, other }
    /// Called on the main thread.
    var onKey: (@MainActor (Key) -> Void)?

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var active = false
    /// Key codes whose key-down was taken, so their key-up is taken too.
    private var swallowed: Set<Int64> = []

    func start() {
        guard ensureTap() else { return }
        lock.lock(); active = true; swallowed.removeAll(); lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    func stop() {
        lock.lock(); active = false; lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    fileprivate func filter(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock(); let on = active; lock.unlock()
            if on, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        // Typefix's own typed keys and the keys KeyHold gives back are not the user's
        let mark = event.getIntegerValueField(.eventSourceUserData)
        if mark == KeyHold.ownMarker || mark == KeyHold.replayMarker { return Unmanaged.passUnretained(event) }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        lock.lock(); defer { lock.unlock() }
        guard active else { return Unmanaged.passUnretained(event) }
        if type == .keyUp {
            return swallowed.remove(code) != nil ? nil : Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        // with Command, Control or Option the key is a shortcut, not a choice on the card
        let flags = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        let key: Key
        switch (code, flags.isEmpty) {
        case (123, true), (126, true): key = .previous
        case (124, true), (125, true): key = .next
        case (36, true), (76, true), (48, true): key = .choose
        case (53, _): key = .close
        default: key = .other
        }
        let report = onKey
        DispatchQueue.main.async { MainActor.assumeIsolated { report?(key) } }
        if key == .other {
            active = false  // the card closes; this key and every one after it go to the app
            return Unmanaged.passUnretained(event)
        }
        swallowed.insert(code)
        return nil
    }

    private func ensureTap() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if tap != nil { return true }
        guard CGPreflightPostEventAccess() else { return false }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: cardKeysCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.debug("word card: no event tap")
            return false
        }
        CGEvent.tapEnable(tap: port, enable: false)
        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        let t = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        t.name = "dk.typefix.cardkeys"
        t.qualityOfService = .userInteractive
        t.start()
        return true
    }
}

private func cardKeysCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                              _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<CardKeys>.fromOpaque(refcon).takeUnretainedValue().filter(type, event)
}
