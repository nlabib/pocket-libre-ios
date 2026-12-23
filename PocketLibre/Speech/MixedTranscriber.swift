import AVFoundation
import Foundation
import UIKit

/// Transcribes conversations that switch between English and Bangla, and
/// writes the Bangla in English letters.
///
/// 1. Find where people are talking; skip the rest.
/// 2. Write every piece with the Bangla + English model.
/// 3. Listen again, with a stronger English model, to the pieces that are
///    mostly English, and take the English wording from there.
/// 4. Spell the Bangla in English letters.
enum MixedTranscriber {
    static func transcribe(_ url: URL, models folder: URL, voiceDetector: URL,
                           progress: @escaping @MainActor (Double) -> Void) async throws -> [TranscriptSegment] {
        let samples = try await Task.detached(priority: .userInitiated) { try load(url) }.value
        guard !samples.isEmpty else { return [] }
        #if targetEnvironment(simulator)
        let useGPU = false
        #else
        let useGPU = true
        #endif

        var pieces: [SpeechRange] = []
        var heard: [Heard?] = []
        // Each engine goes out of scope before the next loads, so only one
        // model is in memory at a time.
        do {
            let engine = try WhisperEngine(model: SpeechModelStore.mixedModel(in: folder),
                                           voiceDetector: voiceDetector, useGPU: useGPU)
            pieces = SpeechChunker.pieces(from: try await engine.speechRanges(in: samples),
                                          duration: Double(samples.count) / Double(WhisperEngine.sampleRate))
            for (index, piece) in pieces.enumerated() {
                heard.append(try await listen(engine, to: piece, in: samples, language: "bn"))
                await progress(0.65 * Double(index + 1) / Double(pieces.count))
            }
        }

        var texts = zip(pieces, heard).map { piece, first -> String? in
            guard let first, TranscriptMerger.isReliable(first, seconds: piece.length) else { return nil }
            return first.text
        }
        let english = heard.indices.filter { heard[$0].map(TranscriptMerger.needsEnglish) ?? false }
        if !english.isEmpty {
            let engine = try WhisperEngine(model: SpeechModelStore.englishModel(in: folder),
                                           voiceDetector: voiceDetector, useGPU: useGPU)
            for (done, index) in english.enumerated() {
                var second = try await listen(engine, to: pieces[index], in: samples, language: "en")
                if pieces[index].length > 8, second.map({ SpeechText.isLoop($0.text) }) ?? true {
                    // A long piece that changes language can throw the English model
                    // off completely. Half at a time, it gets the English half right.
                    var halves: [Heard] = []
                    for half in pieces[index].halves {
                        if let part = try await listen(engine, to: half, in: samples, language: "en"),
                           !SpeechText.isLoop(part.text) { halves.append(part) }
                    }
                    second = Heard.joined(halves)
                }
                if let first = heard[index] {
                    texts[index] = TranscriptMerger.choose(mixed: first, english: second, seconds: pieces[index].length)
                }
                await progress(0.65 + 0.35 * Double(done + 1) / Double(english.count))
            }
        }
        await progress(1)

        return zip(pieces, texts).compactMap { piece, text in
            guard let text else { return nil }
            return TranscriptSegment(start: piece.start, end: piece.end, speaker: "Speaker",
                                     text: Banglish.romanize(text),
                                     original: Banglish.containsBangla(text) ? text : nil)
        }
    }

    /// iOS stops GPU work when the app leaves the screen, so wait for it to
    /// come back and do that piece again instead of losing the whole job.
    private static func listen(_ engine: WhisperEngine, to piece: SpeechRange, in samples: [Float],
                               language: String) async throws -> Heard? {
        let rate = Double(WhisperEngine.sampleRate)
        let from = min(max(Int(piece.start * rate), 0), samples.count)
        let to = min(max(Int(piece.end * rate), from), samples.count)
        for attempt in 0..<3 {
            try Task.checkCancellation()
            try await waitUntilOnScreen()
            do {
                return try await engine.listen(to: samples[from..<to], language: language)
            } catch where attempt < 2 {
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        return nil
    }

    @MainActor
    private static func waitUntilOnScreen() async throws {
        while UIApplication.shared.applicationState == .background {
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The whole recording as 16 kHz mono samples.
    private static func load(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(WhisperEngine.sampleRate),
                                         channels: 1, interleaved: false) else { throw SpeechEngineError.failed }
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * target.sampleRate / source.sampleRate) + 16_000)
        guard let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 65_536),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 65_536) else {
            throw SpeechEngineError.failed
        }
        var readError: Error?
        while true {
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
            if let channel = output.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
            if status == .endOfStream || status == .error || (status == .inputRanDry && output.frameLength == 0) { break }
        }
        return samples
    }
}
