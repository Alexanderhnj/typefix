import ApplicationServices
import SwiftUI
import TypefixEngine

/// The menu bar panel.
struct MenuView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var dictionary: PersonalDictionary
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !model.trusted {
                permissionBanner
            } else {
                stats
                autoFixRow
                currentApp
            }
            Divider().padding(.horizontal, 4)
            VStack(spacing: 2) {
                MenuRow(title: "Personal Dictionary", symbol: "book.closed", detail: "\(dictionary.words.count)") {
                    open(settings: true)
                }
                MenuRow(title: "Settings…", symbol: "gearshape", detail: "⌘,") { open(settings: true) }
                if updater.available {
                    MenuRow(title: "Check for Updates…", symbol: "arrow.down.circle") {
                        dismiss()
                        updater.checkNow()
                    }
                    .disabled(!updater.canCheck)
                }
                MenuRow(title: "Quit Typefix", symbol: "power", detail: "⌘Q") { NSApp.terminate(nil) }
            }
            footer
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { model.refreshTrust() }
    }

    /// Closes the menu panel first, so only the Settings window is left on screen.
    private func open(settings: Bool) {
        dismiss()
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppGlyph(size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Typefix").font(.system(size: 15, weight: .semibold))
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(.easeInOut, value: statusText)
            }
            Spacer()
            Toggle("", isOn: $model.enabled.animation(.snappy))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!model.trusted)
        }
    }

    private var statusText: String {
        if !model.trusted { return "Needs Accessibility access" }
        if !model.enabled { return "Paused" }
        switch model.engine {
        case .loading: return "Getting ready…"
        case .dictionaryReady: return "Checking English · loading AI model"
        case .ready: return "Checking English · on this Mac"
        case .failed(let m): return m
        }
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Allow Accessibility access")
            } icon: {
                Image(systemName: "hand.raised.fill").foregroundStyle(Brand.coral)
            }
            .font(.system(size: 13, weight: .semibold))
            Text("Typefix reads the text field you are typing in to find typos. Nothing leaves your Mac.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Already in the list and switched on? A new version needs to be added again: select Typefix, remove it with \u{2212}, then add it with +.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings") { model.requestTrust() }
                .glassButton(prominent: true)
                .controlSize(.regular)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 16)
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 6) {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    StatTile(value: model.stats.checked, label: "Checked today", symbol: "text.word.spacing")
                    StatTile(value: model.stats.caught, label: "Typos", symbol: "textformat.abc.dottedunderline", tint: Mark.typo)
                    StatTile(value: model.stats.fixed, label: "Fixed", symbol: "checkmark", tint: Mark.fixed)
                }
            }
            if model.speed.enough {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill")
                    Text("Checks a word in \(Int(model.speed.typical)) ms")
                    Text("· slowest \(Int(model.speed.slow)) ms").foregroundStyle(.tertiary)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .help("From reading the text field to the final underlines, over the last \(model.speed.checks.count) checks. Reading the field takes \(Int(model.speed.reading)) ms of that.")
            }
        }
    }

    private var autoFixRow: some View {
        HStack(spacing: 10) {
            MarkSymbol(width: 20)
                .foregroundStyle(model.autoFix ? Brand.coral : .secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text("Auto-fix").font(.system(size: 13, weight: .medium))
                Text(model.autoFix ? "Fixes clear typos as you type" : "Only underlines typos")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            Spacer()
            Toggle("", isOn: $model.autoFix.animation(.snappy))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .glassSurface(cornerRadius: 14)
        .disabled(!model.enabled)
    }

    @ViewBuilder
    private var currentApp: some View {
        if let app = model.frontApp {
            let mode = model.mode(of: app.bundleID)
            // the switch goes under the name when they do not fit side by side
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    appName(app, mode)
                    Spacer(minLength: 0)
                    modePicker(app, mode)
                }
                VStack(alignment: .leading, spacing: 8) {
                    appName(app, mode)
                    modePicker(app, mode)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .glassSurface(cornerRadius: 14)
        }
        if !model.recentFixes.isEmpty { RecentFixes() }
    }

    private func appName(_ app: FrontApp, _ mode: AppModel.AppMode) -> some View {
        HStack(spacing: 10) {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(mode == .fix ? (model.autoFix ? "Fixes and underlines here" : "Underlines here")
                     : mode == .underline ? "Only underlines here" : "Off in this app")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
    }

    private func modePicker(_ app: FrontApp, _ mode: AppModel.AppMode) -> some View {
        Picker("", selection: Binding(get: { mode }, set: { m in withAnimation(.snappy) { model.setMode(m, of: app.bundleID) } })) {
            ForEach(AppModel.AppMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .labelsHidden()
        .fixedSize()
        .help("Fix: clear typos are fixed as you type. Underline: only underlined. Off: Typefix leaves this app alone.")
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill")
            Text("100% on-device. Nothing you type leaves this Mac.")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 4)
    }
}

/// The fixes made since launch: put a word back, or tell Typefix to leave it alone from now on.
private struct RecentFixes: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var dictionary: PersonalDictionary
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("Recent fixes")
                        Text("\(model.recentFixes.count)").foregroundStyle(.tertiary)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if expanded {
                    Button("Clear") { expanded = false; model.onClearFixes?() }
                        .buttonStyle(.plain)
                        .help("Forget these fixes. They are only kept in memory and are gone when Typefix quits.")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.recentFixes) { row($0) }
                    }
                }
                .frame(maxHeight: 150)
            } else if let newest = model.recentFixes.first {
                row(newest)
            }
        }
        .padding(.horizontal, 4)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func row(_ fix: FixRecord<AXUIElement>) -> some View {
        let word = fix.original.lowercased()
        let leftAlone = dictionary.leavesAlone(word, fix: fix.fixed)
        return HStack(spacing: 6) {
            Text(fix.original)
                .strikethrough(fix.state == .applied, color: Mark.typo.opacity(0.7))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(.tertiary)
            Text(fix.fixed).fontWeight(.medium).lineLimit(1)
            Spacer(minLength: 6)
            switch fix.state {
            case .undone:
                Text("Changed back").font(.system(size: 11)).foregroundStyle(.tertiary)
            case .gone:
                Text("Text has changed").font(.system(size: 11)).foregroundStyle(.tertiary)
            case .applied:
                Button {
                    dismiss()  // so typed fixes reach the field, and the word coming back can be seen
                    model.onUndoFix?(fix.id)
                } label: {
                    Image(systemName: "arrow.uturn.backward").contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Put \u{201C}\(fix.original)\u{201D} back")
                .accessibilityLabel("Put \(fix.original) back")
            }
            Button {
                if leftAlone { dictionary.allowAutoFix(word, fix: fix.fixed) } else { dictionary.neverFixAutomatically(word) }
            } label: {
                Image(systemName: leftAlone ? "hand.raised.fill" : "hand.raised").contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(leftAlone ? Brand.coral : .secondary)
            .help(leftAlone ? "Typefix will not change \u{201C}\(fix.original)\u{201D} on its own. Click to allow it again."
                            : "Never change \u{201C}\(fix.original)\u{201D} on its own")
            .accessibilityLabel(leftAlone ? "Allow changing \(fix.original) again" : "Never change \(fix.original)")
        }
        .font(.system(size: 12))
    }
}

struct StatTile: View {
    let value: Int
    let label: String
    let symbol: String
    var tint: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint ?? .secondary)
            Text(value, format: .number)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .contentTransition(.numericText(value: Double(value)))
                .animation(.snappy, value: value)
            Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 14)
    }
}

struct MenuRow: View {
    let title: String
    let symbol: String
    var detail: String? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.tertiary) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
    }
}
