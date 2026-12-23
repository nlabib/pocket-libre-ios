import Foundation

/// What the speech models have written so far for one recording, kept on disk
/// so that a long recording can be transcribed in several sittings. Lives in
/// the app's private caches and is deleted once the transcript is saved.
struct ListeningProgress: Codable {
    struct Second: Codable { var index: Int; var heard: Heard? }

    /// Which pieces these results belong to.
    private(set) var pieces: [Double]
    var first: [Heard?] = []
    var second: [Second] = []

    init(pieces: [SpeechRange]) {
        self.pieces = pieces.flatMap { [$0.start, $0.end] }
    }

    static func load(_ url: URL?, pieces: [SpeechRange]) -> ListeningProgress {
        let fresh = ListeningProgress(pieces: pieces)
        guard let url, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(ListeningProgress.self, from: data),
              saved.pieces == fresh.pieces, saved.first.count <= pieces.count else { return fresh }
        return saved
    }

    func save(_ url: URL?) {
        if let url { Self.write(self, to: url) }
    }

    static func write(_ value: some Encodable, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Files

    private static let folder = URL.cachesDirectory.appending(path: "Listening", directoryHint: .isDirectory)

    static func file(for id: String) -> URL {
        folder.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    /// Who talks when in the recording, once that's known.
    static func voices(for id: String) -> URL {
        file(for: id).deletingPathExtension().appendingPathExtension("voices.json")
    }

    static func removeAll(except ids: [String]) {
        let keep = Set(ids.flatMap { [file(for: $0), voices(for: $0)] }.map(\.lastPathComponent))
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
