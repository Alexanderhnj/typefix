import SwiftUI

/// First-run window: welcome, Accessibility permission, then a field to try it in.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void

    init(model: AppModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.delegate = self
        window.contentView = NSHostingView(rootView: OnboardingView(close: { [weak self] in self?.window.close() })
            .environmentObject(model)
            .environmentObject(model.models))
        window.center()
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    let close: () -> Void
    @State private var step: Int

    init(close: @escaping () -> Void, step: Int = 0) {
        self.close = close
        _step = State(initialValue: step)
    }

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 0) {
                Spacer(minLength: 36)
                Group {
                    switch step {
                    case 0: welcome
                    case 1: permission
                    default: tryIt
                    }
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
                Spacer(minLength: 20)
                StepDots(step: step).padding(.bottom, 24)
            }
            .padding(.horizontal, 40)
        }
        .frame(width: 560, height: 600)
        .onAppear { if model.trusted && step == 1 { step = 2 } }
    }

    // MARK: steps

    private var welcome: some View {
        VStack(spacing: 22) {
            AppGlyph(size: 88)
            VStack(spacing: 8) {
                Text("Welcome to Typefix").font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Fixes your typos in every app, the moment you finish a word.\nNo autocomplete, no cloud. Just right.")
                    .font(.system(size: 14))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            TypoDemo().padding(.vertical, 6)
            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = model.trusted ? 2 : 1 }
            } label: {
                Text("Get Started").font(.system(size: 14, weight: .semibold)).frame(width: 200).padding(.vertical, 4)
            }
            .glassButton(prominent: true)
            .tint(.accentColor)
            .controlSize(.large)
        }
    }

    private var permission: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle().fill(.white.opacity(0.001)).frame(width: 96, height: 96).glassSurface(cornerRadius: 48)
                Image(systemName: model.trusted ? "checkmark" : "hand.raised.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(model.trusted ? .green : .orange)
                    .contentTransition(.symbolEffect(.replace))
            }
            VStack(spacing: 8) {
                Text(model.trusted ? "You're all set" : "Allow Accessibility access")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .contentTransition(.opacity)
                Text("Typefix uses Accessibility to read the text field you are typing in and to place its underlines. It never sends anything off your Mac and never types unless you pick a fix.")
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 420)
            }
            VStack(alignment: .leading, spacing: 10) {
                PermissionStep(n: 1, text: "Click Open Settings", done: model.trusted)
                PermissionStep(n: 2, text: "Turn on Typefix in the list", done: model.trusted)
                PermissionStep(n: 3, text: "Come back here", done: model.trusted)
            }
            .padding(16)
            .frame(width: 320)
            .glassSurface(cornerRadius: 18)
            Button {
                if model.trusted {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = 2 }
                } else {
                    model.requestTrust()
                }
            } label: {
                Text(model.trusted ? "Continue" : "Open Settings")
                    .font(.system(size: 14, weight: .semibold)).frame(width: 200).padding(.vertical, 4)
            }
            .glassButton(prominent: true)
            .tint(.accentColor)
            .controlSize(.large)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: model.trusted)
        .onAppear {
            model.watchTrust {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = 2 }
                }
            }
        }
    }

    private var tryIt: some View {
        TryItStep(close: close)
    }
}

struct TryItStep: View {
    let close: () -> Void
    @State private var text = "I hafe a meeting tomorow, it will eb fine. Thanks forthe quick reply!"

    var body: some View {
        VStack(spacing: 18) {
            Text("Try it").font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Click in the text below and press space. Rest the pointer on an underlined word to fix it.")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            TextEditor(text: $text)
                .font(.system(size: 16))
                .scrollContentBackground(.hidden)
                .padding(14)
                .frame(width: 440, height: 116)
                .glassSurface(cornerRadius: 18)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(.purple)
                    Text("Optional: smarter suggestions").font(.system(size: 12, weight: .semibold))
                }
                ModelStatusRow(compact: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: 440)
            .glassSurface(cornerRadius: 16)
            Button {
                close()
            } label: {
                Text("Done").font(.system(size: 14, weight: .semibold)).frame(width: 200).padding(.vertical, 4)
            }
            .glassButton(prominent: true)
            .tint(.accentColor)
            .controlSize(.large)
        }
    }
}

struct PermissionStep: View {
    let n: Int
    let text: String
    let done: Bool
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(done ? Color.green : Color.primary.opacity(0.1)).frame(width: 22, height: 22)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Text("\(n)").font(.system(size: 11, weight: .semibold))
                }
            }
            Text(text).font(.system(size: 13))
            Spacer()
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7).delay(Double(n) * 0.08), value: done)
    }
}

struct StepDots: View {
    let step: Int
    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<3) { i in
                Capsule()
                    .fill(i == step ? Color.primary.opacity(0.75) : Color.primary.opacity(0.18))
                    .frame(width: i == step ? 20 : 7, height: 7)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
    }
}

/// "teh" with a red wave, which then morphs into "the" and the wave wipes away. Loops.
struct TypoDemo: View {
    @State private var fixed = false
    @State private var wave: CGFloat = 0
    private let timer = Timer.publish(every: 2.6, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("I'll send")
            Text(fixed ? "the" : "teh")
                .contentTransition(.interpolate)
                .foregroundStyle(fixed ? Color.green : Color.primary)
                .overlay(alignment: .bottom) {
                    WaveLine(progress: wave)
                        .stroke(Color.red, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        .frame(height: 3)
                        .offset(y: 3)
                        .opacity(fixed ? 0 : 1)
                }
            Text("report today.")
        }
        .font(.system(size: 22, weight: .medium, design: .rounded))
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .glassSurface(cornerRadius: 20)
        .onAppear(perform: cycle)
        .onReceive(timer) { _ in cycle() }
    }

    private func cycle() {
        fixed = false
        wave = 0
        withAnimation(.easeOut(duration: 0.45).delay(0.35)) { wave = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { fixed = true }
        }
    }
}

/// Slowly drifting soft colour field behind the glass.
struct AuroraBackground: View {
    @Environment(\.colorScheme) private var scheme

    private var palette: [Color] {
        scheme == .dark ? [
            Color(red: 0.16, green: 0.18, blue: 0.52), Color(red: 0.30, green: 0.16, blue: 0.55), Color(red: 0.45, green: 0.16, blue: 0.42),
            Color(red: 0.10, green: 0.26, blue: 0.55), Color(red: 0.26, green: 0.22, blue: 0.62), Color(red: 0.50, green: 0.22, blue: 0.40),
            Color(red: 0.08, green: 0.34, blue: 0.50), Color(red: 0.22, green: 0.18, blue: 0.52), Color(red: 0.42, green: 0.18, blue: 0.48),
        ] : [
            Color(red: 0.42, green: 0.48, blue: 1.0), Color(red: 0.62, green: 0.42, blue: 0.98), Color(red: 0.98, green: 0.55, blue: 0.62),
            Color(red: 0.36, green: 0.66, blue: 1.0), Color(red: 0.78, green: 0.70, blue: 1.0), Color(red: 1.0, green: 0.74, blue: 0.62),
            Color(red: 0.55, green: 0.85, blue: 0.95), Color(red: 0.72, green: 0.62, blue: 1.0), Color(red: 0.95, green: 0.62, blue: 0.85),
        ]
    }

    var body: some View {
        if #available(macOS 15.0, *) {
            TimelineView(.animation(minimumInterval: 1 / 24)) { context in
                let s = Float(context.date.timeIntervalSinceReferenceDate)
                MeshGradient(width: 3, height: 3, points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.5 + 0.08 * sin(s * 0.4), 0.5 + 0.08 * cos(s * 0.33)], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1],
                ], colors: palette)
                .opacity(scheme == .dark ? 0.9 : 0.55)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .ignoresSafeArea()
        } else {
            LinearGradient(colors: [.indigo.opacity(0.4), .purple.opacity(0.3), .pink.opacity(0.25)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(Color(nsColor: .windowBackgroundColor))
                .ignoresSafeArea()
        }
    }
}
