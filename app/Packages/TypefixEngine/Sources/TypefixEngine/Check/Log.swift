import Foundation

/// Debug trace, off in normal use. On when TYPEFIX_DEBUG is set (to stderr), or after
/// `defaults write <bundle id> debugLog -bool YES` and a restart (to ~/Library/Logs/Typefix/debug.log, for a bug
/// that only shows in everyday use). The trace holds words that were typed, so it stays on this Mac and is
/// started over at every launch.
public enum Log {
    private static let toFile = UserDefaults.standard.bool(forKey: "debugLog")
    public static let enabled = ProcessInfo.processInfo.environment["TYPEFIX_DEBUG"] != nil || toFile
    private static let start = Date()
    private static let lock = NSLock()
    private static let file: FileHandle? = {
        guard toFile, let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
        let folder = library.appendingPathComponent("Logs/Typefix", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("debug.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    public static func debug(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let t = String(format: "%8.3f", Date().timeIntervalSince(start))
        let line = Data("[\(t)] \(message())\n".utf8)
        lock.lock(); defer { lock.unlock() }
        if let file { file.write(line) } else { FileHandle.standardError.write(line) }
    }
}
