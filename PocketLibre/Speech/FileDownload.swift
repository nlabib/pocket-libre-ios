import CryptoKit
import Foundation

/// Downloads one big file and checks that it arrived whole.
enum FileDownload {
    static func fetch(_ remote: URL, to destination: URL, sha256 expected: String,
                      progress: @escaping @MainActor (Int64) -> Void) async throws {
        let report = DownloadProgress { received in Task { @MainActor in progress(received) } }
        let (temporary, response) = try await download(remote, delegate: report)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || status == 206 else {
            throw Failure.server
        }
        // The system deletes the temporary file soon, so claim it first.
        let partial = destination.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partial)
        try FileManager.default.moveItem(at: temporary, to: partial)
        try await Task.detached(priority: .userInitiated) {
            guard try sha256(of: partial) == expected else {
                try? FileManager.default.removeItem(at: partial)
                throw Failure.damaged
            }
            try FileManager.default.moveItem(at: partial, to: destination)
        }.value
    }

    /// Picks up where it was when the connection drops or iOS pauses the app.
    private static func download(_ remote: URL, delegate: DownloadProgress) async throws -> (URL, URLResponse) {
        var resume: Data?
        for attempt in 0... {
            do {
                if let resume { return try await URLSession.shared.download(resumeFrom: resume, delegate: delegate) }
                return try await URLSession.shared.download(from: remote, delegate: delegate)
            } catch let error as URLError where error.code != .cancelled && attempt < 8 {
                resume = error.downloadTaskResumeData ?? resume
                try await Task.sleep(for: .seconds(min(2 << attempt, 30)))
            }
        }
        throw Failure.server
    }

    static func sha256(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try file.read(upToCount: 8 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) { try Task.checkCancellation() }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    enum Failure: LocalizedError {
        case server, damaged
        var errorDescription: String? {
            switch self {
            case .server: "The download didn't finish. Check your connection and try again."
            case .damaged: "The download arrived damaged. Try again."
            }
        }
    }
}

/// Reports how much of a download has arrived. The async download call doesn't
/// pass byte counts to a delegate, so this watches the task's own progress.
private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Int64) -> Void
    private var observation: NSKeyValueObservation?
    private var last: Int64 = 0

    init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
            guard let self, abs(task.countOfBytesReceived - self.last) > 5_000_000 else { return }
            self.last = task.countOfBytesReceived
            self.report(self.last)
        }
    }
}
