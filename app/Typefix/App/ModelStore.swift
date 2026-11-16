import CryptoKit
import Foundation

/// The optional AI model (Qwen3 0.6B, 4-bit MLX, about 330 MB). It is downloaded only when the user asks,
/// into Application Support, checked file by file against fixed SHA-256 fingerprints, and can be removed
/// again from Settings. Without it Typefix ranks suggestions with its dictionaries alone.
@MainActor
final class ModelStore: ObservableObject {
    enum State: Equatable {
        case notInstalled
        case downloading(Double)   // 0...1
        case verifying
        case installed
        case failed(String)
    }

    struct File: Sendable { let name: String; let size: Int64; let sha256: String }

    /// Pinned to one revision, so the files never change under us.
    nonisolated static let source = "mlx-community/Qwen3-0.6B-Base-4bit"
    nonisolated static let revision = "f493c65c2f0ff5a5fe37cc435cf8e2f1b6e72cf7"
    nonisolated static let baseURL = URL(string: "https://huggingface.co/\(source)/resolve/\(revision)/")!
    nonisolated static let files: [File] = [
        File(name: "config.json", size: 989,
             sha256: "c9eb23ab3f80b863d3309ce862a0dd193b139d3f0250ed496c1b07589d8ec1e7"),
        File(name: "model.safetensors.index.json", size: 49_770,
             sha256: "5ee67e4efeb75dfacb8dd3892dd6208473771264fdeff6b9eba4a79db5b1435e"),
        File(name: "tokenizer_config.json", size: 5_407,
             sha256: "67e5a0a11cd35f9c00ee52e0af4cdc0baa75fea0cb5fce7d1beb251b4621d15c"),
        File(name: "tokenizer.json", size: 11_422_654,
             sha256: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
        File(name: "model.safetensors", size: 335_450_548,
             sha256: "df1aeafa086693e0db298ae84a3dac272c021f82d2a446772e0d8e05b00bcaae"),
    ]
    nonisolated static let totalBytes: Int64 = files.reduce(0) { $0 + $1.size }

    @Published private(set) var state: State = .notInstalled
    /// Called with the model folder once it is installed, and with nil when it is removed.
    var onChange: ((URL?) -> Void)?

    let directory: URL
    private let staging: URL
    private var job: Task<Void, Never>?
    private var lastPermille = -1

    init() {
        // TYPEFIX_MODELS_DIR: a different folder, for tests
        let models = ProcessInfo.processInfo.environment["TYPEFIX_MODELS_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Typefix/Models", isDirectory: true)
        directory = models.appendingPathComponent("qwen3-0.6b-base-4bit", isDirectory: true)
        staging = models.appendingPathComponent("qwen3-0.6b-base-4bit.download", isDirectory: true)
        if Self.complete(directory) { state = .installed }
    }

    var installedURL: URL? { state == .installed ? directory : nil }
    var isBusy: Bool {
        switch state { case .downloading, .verifying: return true; default: return false }
    }

    /// Every file present with the right size (the full fingerprint check runs once, after downloading).
    private static func complete(_ dir: URL) -> Bool {
        files.allSatisfy { f in
            let attrs = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(f.name).path)
            return (attrs?[.size] as? NSNumber)?.int64Value == f.size
        }
    }

    func download() {
        guard !isBusy, state != .installed else { return }
        state = .downloading(0)
        job = Task { await run() }
    }

    func cancel() {
        job?.cancel()
    }

    func remove() {
        guard !isBusy else { return }
        try? FileManager.default.removeItem(at: directory)
        state = .notInstalled
        onChange?(nil)
    }

    private func run() async {
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            var done: Int64 = 0
            lastPermille = -1
            for file in Self.files {
                let before = done
                let downloader = FileDownloader { [weak self] written in
                    let fraction = Double(before + written) / Double(Self.totalBytes)
                    let permille = Int(fraction * 1000)
                    Task { @MainActor in
                        guard let self, permille != self.lastPermille, case .downloading = self.state else { return }
                        self.lastPermille = permille
                        self.state = .downloading(fraction)
                    }
                }
                try await downloader.fetch(Self.baseURL.appendingPathComponent(file.name),
                                           to: staging.appendingPathComponent(file.name))
                try Task.checkCancellation()
                done += file.size
            }
            state = .verifying
            let staging = self.staging
            let ok = await Task.detached(priority: .utility) {
                Self.files.allSatisfy { Self.sha256(of: staging.appendingPathComponent($0.name)) == $0.sha256 }
            }.value
            guard ok else { throw DownloadError.fingerprint }
            try? fm.removeItem(at: directory)
            try fm.moveItem(at: staging, to: directory)
            state = .installed
            onChange?(directory)
        } catch {
            try? fm.removeItem(at: staging)
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                state = .notInstalled
            } else if let e = error as? DownloadError {
                state = .failed(e.message)
            } else {
                state = .failed("The download stopped. Check your internet connection and try again.")
            }
        }
    }

    private enum DownloadError: Error {
        case server(Int), fingerprint
        var message: String {
            switch self {
            case .server(let code): return "The download server answered \(code). Try again later."
            case .fingerprint: return "The downloaded files did not match. Nothing was installed."
            }
        }
    }

    nonisolated private static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let chunk = autoreleasepool { handle.readData(ofLength: 4 << 20) }
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads one file, reporting bytes as they arrive. Cancelling the surrounding task stops it.
    private final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let onBytes: @Sendable (Int64) -> Void
        private var session: URLSession!
        private var continuation: CheckedContinuation<Void, Error>?
        private var destination: URL!
        private let lock = NSLock()

        init(onBytes: @escaping @Sendable (Int64) -> Void) {
            self.onBytes = onBytes
            super.init()
            session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        }

        func fetch(_ url: URL, to destination: URL) async throws {
            self.destination = destination
            defer { session.finishTasksAndInvalidate() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    lock.lock(); continuation = c; lock.unlock()
                    session.downloadTask(with: url).resume()
                }
            } onCancel: { [session] in
                session?.invalidateAndCancel()
            }
        }

        private func finish(_ result: Result<Void, Error>) {
            lock.lock(); let c = continuation; continuation = nil; lock.unlock()
            c?.resume(with: result)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
            onBytes(totalBytesWritten)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { finish(.failure(DownloadError.server(status))); return }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                finish(.success(()))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { finish(.failure(error)) }
        }
    }
}
