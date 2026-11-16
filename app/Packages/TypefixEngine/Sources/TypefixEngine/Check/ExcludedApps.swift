import Foundation

/// Apps where checking is off until the user turns it on: what is typed there is not prose, or not for reading.
public enum ExcludedApps {
    public static let defaults: Set<String> = firstDefaults.union([
        // password managers
        "com.apple.Passwords", "org.keepassxc.keepassxc", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass",
        "com.nordpass.macos.NordPass", "com.keepersecurity.passwordmanager",
        // terminals
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
        // code editors
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf", "dev.zed.Zed", "com.sublimetext.4", "com.sublimetext.3", "com.panic.Nova",
        "org.vim.MacVim", "com.neovide.neovide", "com.google.android.studio", "com.jetbrains.intellij",
        "com.jetbrains.intellij.ce", "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce", "com.jetbrains.WebStorm",
        "com.jetbrains.goland", "com.jetbrains.rider", "com.jetbrains.CLion", "com.jetbrains.rubymine",
    ])

    /// What the first versions excluded, for a user who has no record of what was offered.
    private static let firstDefaults: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "com.1password.1password", "com.agilebits.onepassword7", "com.apple.keychainaccess", "com.bitwarden.desktop",
    ]

    /// The apps to exclude and the defaults to remember as offered. A default is added once: an app the user
    /// turned back on stays on.
    public static func merged(stored: [String]?, offered: [String]?) -> (excluded: Set<String>, offered: Set<String>) {
        guard let stored else { return (defaults, defaults) }
        let seen = offered.map(Set.init) ?? firstDefaults
        return (Set(stored).union(defaults.subtracting(seen)), defaults.union(seen))
    }
}
