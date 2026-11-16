import Foundation

/// Debug trace to stderr, on only when TYPEFIX_DEBUG is set. Never logs in normal use.
public enum Log {
    public static let enabled = ProcessInfo.processInfo.environment["TYPEFIX_DEBUG"] != nil
    private static let start = Date()

    public static func debug(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let t = String(format: "%8.3f", Date().timeIntervalSince(start))
        FileHandle.standardError.write(Data("[\(t)] \(message())\n".utf8))
    }
}
