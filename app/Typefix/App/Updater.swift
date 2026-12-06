import AppKit
import Combine
import Sparkle

/// Keeps Typefix up to date with Sparkle. The feed is `appcast.xml` on the latest GitHub release, and every
/// update must carry an EdDSA signature that matches `SUPublicEDKey` in Info.plist, on top of Apple's
/// Developer ID signature, so only builds made with the maintainer's key are ever installed.
///
/// Builds without a public key (anything built from source) switch updates off, so a local build never
/// offers to replace itself with the official one. The check sends nothing but the app's version: system
/// profiling is off in Info.plist.
@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    /// False in builds that cannot update (no public key), so the menu and Settings hide the controls.
    let available: Bool
    @Published private(set) var canCheck = false
    @Published var automatic: Bool = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != automatic else { return }
            updater.automaticallyChecksForUpdates = automatic
        }
    }

    private var controller: SPUStandardUpdaterController?
    private var watchers = Set<AnyCancellable>()

    private override init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        available = !key.trimmingCharacters(in: .whitespaces).isEmpty
        super.init()
        guard available else { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        controller = c
        automatic = c.updater.automaticallyChecksForUpdates
        c.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        // Sparkle changes this itself when the user answers its "check automatically?" prompt (second launch).
        c.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                if self?.automatic != on { self?.automatic = on }
            }
            .store(in: &watchers)
    }

    /// Checks now and shows the result, even "You're up to date". Brings Typefix forward first, because a
    /// menu bar app is never the active app when the menu closes.
    func checkNow() {
        guard let controller else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    /// Typefix lives in the menu bar, so a scheduled update shows its window gently, without stealing focus
    /// from what the user is typing.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        true
    }
}
