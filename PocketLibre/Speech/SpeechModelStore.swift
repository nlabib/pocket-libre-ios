import CryptoKit
import Foundation
import Observation

/// Downloads, checks and prepares the two speech models for mixed English and
/// Bangla. Nothing is ever uploaded; after this the transcripts are made offline.
@MainActor
@Observable
final class SpeechModelStore {
    enum State: Equatable {
        case missing
        case working(String, Double)
        case ready
        case failed(String)
    }

    private struct Remote {
        let url: URL
        let sha256: String
        let bytes: Int64
    }

    /// kayees/whisper-medium-bn-en-cs (Apache 2.0): casual Bangladeshi speech
    /// mixed with English. Pinned to one revision.
    private static let mixedSource = Remote(
        url: URL(string: "https://huggingface.co/kayees/whisper-medium-bn-en-cs/resolve/b1946029eac6604220de41cd97ae9275e9915d6b/model.safetensors")!,
        sha256: "6a0a8ad6f5ed2a0baf22609f48cf41b813e37fb0d99aa766ef24eca4b0151c2a",
        bytes: 1_527_827_760)
    private static let mixedSHA256 = "f559b0c997621a6212532525d90994bce82d5dba69c447df4a72bdd8961563b5"
    /// OpenAI's Whisper large-v3-turbo (MIT), as published by whisper.cpp.
    private static let englishSource = Remote(
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
        bytes: 574_041_195)

    private(set) var state: State = .missing
    @ObservationIgnored private var task: Task<Void, Never>?

    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appendingPathComponent("SpeechModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()
    nonisolated static func mixedModel(in folder: URL) -> URL { folder.appendingPathComponent("bangla-english-q5_0.bin") }
    nonisolated static func englishModel(in folder: URL) -> URL { folder.appendingPathComponent("large-v3-turbo-q5_0.bin") }

    init() { refresh() }

    func refresh() {
        let fm = FileManager.default
        let ready = fm.fileExists(atPath: Self.mixedModel(in: Self.folder).path)
            && fm.fileExists(atPath: Self.englishModel(in: Self.folder).path)
        state = ready ? .ready : .missing
    }

    func install() {
        guard task == nil else { return }
        state = .working("Starting…", 0)
        task = Task {
            let activity = BackgroundActivity("Downloading the speech models")
            defer { activity.end(); task = nil }
            do {
                try await prepare()
                state = .ready
            } catch is CancellationError {
                refresh()
            } catch let error as URLError where error.code == .cancelled {
                refresh()
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() { task?.cancel() }

    func remove() {
        guard task == nil else { return }
        try? FileManager.default.removeItem(at: Self.mixedModel(in: Self.folder))
        try? FileManager.default.removeItem(at: Self.englishModel(in: Self.folder))
        refresh()
    }

    private func prepare() async throws {
        let folder = Self.folder
        let fm = FileManager.default
        // The published file and the compact copy exist side by side for a moment.
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > 3_000_000_000 else { throw StoreError.noSpace }

        let english = Self.englishModel(in: folder)
        if !fm.fileExists(atPath: english.path) {
            try await fetch(Self.englishSource, to: english, label: "Downloading the English model", from: 0, to: 0.27)
        }
        let mixed = Self.mixedModel(in: folder)
        if !fm.fileExists(atPath: mixed.path) {
            let source = folder.appendingPathComponent("bangla-english.safetensors")
            if !fm.fileExists(atPath: source.path) {
                try await fetch(Self.mixedSource, to: source, label: "Downloading the Bangla model", from: 0.27, to: 0.95)
            }
            state = .working("Shrinking the Bangla model to fit your iPhone…", 0.95)
            let partial = folder.appendingPathComponent("bangla-english.part")
            guard let header = Bundle.main.url(forResource: "banglish-model-header", withExtension: "bin"),
                  let manifest = Bundle.main.url(forResource: "banglish-model-tensors", withExtension: "json") else {
                throw StoreError.damaged
            }
            let expected = Self.mixedSHA256
            try await Task.detached(priority: .userInitiated) {
                try ModelConverter.convert(source: source, header: header, manifest: manifest, to: partial, progress: { _ in })
                guard try Self.sha256(of: partial) == expected else {
                    try? FileManager.default.removeItem(at: partial)
                    throw StoreError.damaged
                }
                try FileManager.default.moveItem(at: partial, to: mixed)
                try? FileManager.default.removeItem(at: source)
            }.value
        }
    }

    private func fetch(_ remote: Remote, to destination: URL, label: String, from: Double, to: Double) async throws {
        state = .working(label + "…", from)
        let progress = DownloadProgress { [weak self] written in
            let fraction = min(Double(written) / Double(remote.bytes), 1)
            Task { @MainActor in
                guard let self, case .working = self.state else { return }
                self.state = .working("\(label)… \(Int(fraction * 100))%", from + (to - from) * fraction)
            }
        }
        let (temporary, response) = try await URLSession.shared.download(from: remote.url, delegate: progress)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StoreError.server }
        // The system deletes the temporary file soon, so claim it first.
        let partial = destination.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partial)
        try FileManager.default.moveItem(at: temporary, to: partial)
        try await Task.detached(priority: .userInitiated) {
            guard try Self.sha256(of: partial) == remote.sha256 else {
                try? FileManager.default.removeItem(at: partial)
                throw StoreError.damaged
            }
            try FileManager.default.moveItem(at: partial, to: destination)
        }.value
    }

    nonisolated private static func sha256(of url: URL) throws -> String {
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

    private enum StoreError: LocalizedError {
        case noSpace, server, damaged
        var errorDescription: String? {
            switch self {
            case .noSpace: "This needs about 3 GB of free space while it sets up (1.1 GB afterwards)."
            case .server: "The download didn't start. Check your connection and try again."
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
            guard let self, task.countOfBytesReceived - self.last > 5_000_000 else { return }
            self.last = task.countOfBytesReceived
            self.report(self.last)
        }
    }
}
