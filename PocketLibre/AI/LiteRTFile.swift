import CryptoKit
import Foundation

/// A model for Google's LiteRT-LM runtime: one file, downloaded once from
/// Hugging Face and checked.
struct LiteRTFile: Sendable {
    let remote: URL
    let sha256: String
    let bytes: Int64
    /// What the app needs to have free to run it on the GPU (GiB).
    let gpuGB: Double

    static let gemma4E4B = LiteRTFile(
        remote: URL(string: "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/b36a48015f01c40eb6f973fc4dd3b7e67d1f734e/gemma-4-E4B-it.litertlm")!,
        sha256: "5fe10535721076d52470ace26f54952b1648fbbaf5e56f707e5432a74dc5bd1d",
        bytes: 3_486_040_064,
        gpuGB: 4.5)

    private static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appendingPathComponent("LanguageModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    var url: URL { Self.folder.appendingPathComponent(remote.lastPathComponent) }
    var isDownloaded: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Where the runtime keeps the model as prepared for this iPhone.
    var cache: URL {
        let url = URL.cachesDirectory.appending(path: "LanguageModels", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    func download(progress: @escaping @MainActor (Double) -> Void) async throws {
        let free = try Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? .max
        // The runtime keeps a second copy, prepared for the processor (2.2 GB for Gemma).
        guard free > bytes + 3_000_000_000 else { throw DownloadError.noSpace }
        let activity = BackgroundActivity("Downloading a model")
        defer { activity.end() }
        try await FileDownload.fetch(remote, to: url, sha256: sha256) { received in
            progress(min(Double(received) / Double(bytes), 1))
        }
    }

    private enum DownloadError: LocalizedError {
        case noSpace
        var errorDescription: String? { "This model needs about 6.5 GB of free space." }
    }
}
