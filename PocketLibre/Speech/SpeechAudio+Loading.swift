import AVFoundation
import Foundation

extension SpeechAudio {
    /// Converts any recording iOS can read.
    static func load(_ url: URL) async throws -> SpeechAudio {
        try await Task.detached(priority: .userInitiated) { try convert(url) }.value
    }

    private static func convert(_ url: URL) throws -> SpeechAudio {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 65_536),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 65_536) else {
            throw SpeechEngineError.failed
        }
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pcm")
        guard FileManager.default.createFile(atPath: raw.path, contents: nil) else { throw SpeechEngineError.failed }
        do {
            let handle = try FileHandle(forWritingTo: raw)
            defer { try? handle.close() }
            var readError: Error?
            while true {
                try Task.checkCancellation()
                output.frameLength = 0
                var conversionError: NSError?
                let status = converter.convert(to: output, error: &conversionError) { _, state in
                    guard file.framePosition < file.length else {
                        state.pointee = .endOfStream
                        return nil
                    }
                    do {
                        try file.read(into: input)
                    } catch {
                        readError = error
                        state.pointee = .endOfStream
                        return nil
                    }
                    state.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                    return input.frameLength > 0 ? input : nil
                }
                if let error = readError ?? conversionError { throw error }
                if let channel = output.floatChannelData?[0], output.frameLength > 0 {
                    let values = UnsafeBufferPointer(start: channel, count: Int(output.frameLength)).map(int16)
                    try handle.write(contentsOf: values.withUnsafeBytes { Data($0) })
                }
                if status == .endOfStream || status == .error || (status == .inputRanDry && output.frameLength == 0) { break }
            }
        } catch {
            try? FileManager.default.removeItem(at: raw)
            throw error
        }
        return try SpeechAudio(rawFile: raw)
    }
}
