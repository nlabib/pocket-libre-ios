import Foundation

/// A recording as the speech models want it: 16 kHz mono. The samples sit in
/// a temporary file that the system pages in and out, so that a recording of
/// several hours doesn't fill the memory the models need.
final class SpeechAudio: @unchecked Sendable {
    static let rate = 16_000

    let count: Int
    private let data: Data
    private let file: URL?

    var duration: Double { Double(count) / Double(Self.rate) }

    init(samples: [Float]) {
        data = samples.map(Self.int16).withUnsafeBytes { Data($0) }
        count = samples.count
        file = nil
    }

    /// Takes over a file of 16-bit samples and deletes it when done.
    init(rawFile: URL) throws {
        data = try Data(contentsOf: rawFile, options: .alwaysMapped)
        count = data.count / 2
        file = rawFile
    }

    deinit {
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    static func int16(_ value: Float) -> Int16 { Int16(max(-1, min(1, value)) * 32_767) }

    func samples(_ range: SpeechRange) -> [Float] {
        let from = min(max(Int(range.start * Double(Self.rate)), 0), count)
        let to = min(max(Int(range.end * Double(Self.rate)), from), count)
        guard to > from else { return [] }
        return data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self)[from..<to].map { Float($0) / 32_767 }
        }
    }
}
