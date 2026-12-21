import Cocoa
import SwiftUI
import TypefixEngine

/// The glass card that appears under an underlined word: fixes, Add to Dictionary, Ignore.
/// It never takes focus from the app you are typing in.
@MainActor
final class SuggestionPanelController {
    var onPick: ((Finding, String) -> Void)?
    var onAdd: ((Finding) -> Void)?
    var onIgnore: ((Finding) -> Void)?
    var onUndo: ((AutoMark) -> Void)?
    var onKeepOriginal: ((AutoMark) -> Void)?

    private let panel: SuggestionPanel
    private let host: FirstClickHostingView<SuggestionCard>
    private let state = SuggestionState()
    private(set) var finding: Finding?
    private(set) var mark: AutoMark?
    private var hideWork: DispatchWorkItem?

    init() {
        host = FirstClickHostingView(rootView: SuggestionCard(state: state))
        panel = SuggestionPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120))
        panel.contentView = host
        state.pick = { [weak self] s in guard let self, let f = self.finding else { return }; self.onPick?(f, s) }
        state.add = { [weak self] in guard let self, let f = self.finding else { return }; self.onAdd?(f) }
        state.ignore = { [weak self] in guard let self, let f = self.finding else { return }; self.onIgnore?(f) }
        state.undo = { [weak self] in guard let self, let m = self.mark else { return }; self.onUndo?(m) }
        state.keepOriginal = { [weak self] in guard let self, let m = self.mark else { return }; self.onKeepOriginal?(m) }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    func show(_ f: Finding) {
        let same = finding?.id == f.id && panel.isVisible
        finding = f
        mark = nil
        state.mark = nil
        state.finding = f
        present(under: f.rect, same: same)
    }

    /// The card for a word Typefix fixed by itself: what it was, and Undo.
    func show(mark m: AutoMark) {
        let same = mark?.id == m.id && panel.isVisible
        mark = m
        finding = nil
        state.finding = nil
        state.mark = m
        present(under: m.rect, same: same)
    }

    private func present(under rect: CGRect, same: Bool) {
        cancelHide()
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        // the card sits 16 pt inside the panel (room for its shadow)
        var origin = CGPoint(x: rect.minX - 28, y: rect.minY + 12 - size.height)
        if origin.y < visible.minY { origin.y = rect.maxY - 12 }  // no room below: show above the word
        origin.x = min(max(origin.x, visible.minX + 6), visible.maxX - size.width - 6)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        if !same {
            state.appeared = false
            panel.orderFrontRegardless()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { state.appeared = true }
        }
    }

    /// Refreshes the suggestions when the LM's ranking arrives while the card is open.
    func refresh(_ f: Finding) {
        guard finding?.id == f.id, panel.isVisible, f.suggestions != state.finding?.suggestions else { return }
        withAnimation(.snappy(duration: 0.22)) { state.finding = f }
        finding = f
    }

    func scheduleHide(after delay: Double = 0.35) {
        guard hideWork == nil, panel.isVisible else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelHide() { hideWork?.cancel(); hideWork = nil }

    func hide() {
        cancelHide()
        guard panel.isVisible else { return }
        withAnimation(.easeOut(duration: 0.14)) { state.appeared = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.state.appeared else { return }
            self.panel.orderOut(nil)
            self.finding = nil
            self.mark = nil
        }
    }
}

final class SuggestionPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Clicks work on the first click even though the panel never becomes key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class SuggestionState: ObservableObject {
    @Published var finding: Finding?
    @Published var mark: AutoMark?
    @Published var appeared = false
    var pick: (String) -> Void = { _ in }
    var add: () -> Void = {}
    var ignore: () -> Void = {}
    var undo: () -> Void = {}
    var keepOriginal: () -> Void = {}
}

struct SuggestionCard: View {
    @ObservedObject var state: SuggestionState

    var body: some View {
        Group {
            if let m = state.mark { markCard(m) } else { findingCard }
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

    private func markCard(_ m: AutoMark) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                MarkSymbol(width: 14).foregroundStyle(Mark.fixed)
                Text("Fixed automatically")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text(m.original)
                    .strikethrough(color: Mark.typo.opacity(0.7))
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                Text(m.fixed).fontWeight(.semibold)
            }
            .font(.system(size: 14))
            .padding(.vertical, 2)

            Divider().opacity(0.5)

            HStack(spacing: 4) {
                ActionRow(title: "Undo", symbol: "arrow.uturn.backward") { state.undo() }
                ActionRow(title: "Keep \u{201C}\(m.original)\u{201D}", symbol: "book.closed") { state.keepOriginal() }
            }
        }
    }

    private var findingCard: some View {
        let f = state.finding
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: f?.symbol ?? (f?.flag == .suspicious ? "questionmark.circle"
                      : f?.flag == .grammar ? "textformat.size" : "textformat.abc.dottedunderline"))
                    .symbolRenderingMode(.hierarchical)
                Text(f?.title ?? (f?.flag == .suspicious ? "Did you mean" : f?.flag == .grammar ? "Capital letter" : "Spelling"))
                Spacer(minLength: 12)
                Text(f?.word ?? "")
                    .foregroundStyle(.secondary)
                    .overlay(alignment: .bottom) {
                        if f?.flag == .suspicious {
                            DottedLine().stroke(Mark.wrongWord, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.01, 3]))
                                .frame(height: 2).offset(y: 2)
                        } else {
                            WaveLine().stroke((f?.flag == .grammar ? Mark.grammar : Mark.typo).opacity(0.85),
                                              style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                                .frame(height: 2.5).offset(y: 2.5)
                        }
                    }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)

            if let f, !f.suggestions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(f.suggestions.enumerated()), id: \.element) { i, s in
                        SuggestionChip(text: s, primary: i == 0) { state.pick(s) }
                            .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
            } else {
                Text("No suggestions").font(.system(size: 13)).foregroundStyle(.secondary).padding(.vertical, 4)
            }

            Divider().opacity(0.5)

            HStack(spacing: 4) {
                ActionRow(title: "Add to Dictionary", symbol: "book.closed") { state.add() }
                ActionRow(title: "Ignore", symbol: "eye.slash") { state.ignore() }
            }
        }
    }
}

/// One fix on the card. The best one is filled with the blue of a fixed word, not the brand's coral.
struct SuggestionChip: View {
    let text: String
    let primary: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 14, weight: primary ? .semibold : .regular))
                .foregroundStyle(primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background {
                    Capsule().fill(primary ? AnyShapeStyle(Mark.fixedFill)
                                   : AnyShapeStyle(Color.primary.opacity(hover ? 0.12 : 0.06)))
                }
                .contentShape(Capsule())
                .scaleEffect(hover ? 1.04 : 1)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy(duration: 0.16)) { hover = h } }
    }
}

struct ActionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12))
                .foregroundStyle(hover ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(hover ? 0.09 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

struct DottedLine: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.minX + 1, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX - 1, y: r.midY)) }
    }
}
