import SwiftUI

@main
struct TypefixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(delegate.model)
                .environmentObject(delegate.model.dictionary)
                .environmentObject(delegate.model.models)
        } label: {
            MenuBarIcon(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(delegate.model)
                .environmentObject(delegate.model.dictionary)
                .environmentObject(delegate.model.models)
        }
    }
}

struct MenuBarIcon: View {
    @ObservedObject var model: AppModel
    var body: some View {
        // while Typefix is paused or has no access, the squiggle loses its tick
        Image(model.enabled && model.trusted ? "MenuBarIcon" : "MenuBarIconOff")
            .renderingMode(.template)
            .opacity(model.isActiveHere && model.trusted ? 1 : 0.55)
            .accessibilityLabel("Typefix")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var coordinator: Coordinator?
    private var onboarding: OnboardingWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if Gallery.open(model: model) { return }
        #endif
        _ = Updater.shared  // starts the scheduled update checks
        let c = Coordinator(model: model)
        coordinator = c
        c.boot()
        if !model.trusted || !UserDefaults.standard.bool(forKey: "onboarded") { showOnboarding() }
        NotificationCenter.default.addObserver(forName: .showOnboarding, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showOnboarding() }
        }
    }

    func showOnboarding() {
        if onboarding == nil {
            onboarding = OnboardingWindowController(model: model) { [weak self] in
                UserDefaults.standard.set(true, forKey: "onboarded")
                self?.onboarding = nil
            }
        }
        onboarding?.present()
    }
}

extension Notification.Name {
    static let showOnboarding = Notification.Name("dk.typefix.showOnboarding")
}
