import Foundation
import UIKit

/// Transcribes conversations that switch between English and Bangla, and
/// writes the Bangla in English letters.
///
/// 1. Skip everything but speech, and start a new piece when someone else talks.
/// 2. Write every piece with the Bangla + English model.
/// 3. Listen again, with a stronger English model, to the pieces that are
///    mostly English, and take the English wording from there.
/// 4. Spell the Bangla in English letters.
enum MixedTranscriber {
    static func transcribe(_ audio: SpeechAudio, speech: [SpeechRange], turns: [SpeakerTurn], models folder: URL,
                           progress: @escaping @MainActor (Double) -> Void) async throws -> [TranscriptSegment] {
        let pieces = SpeechChunker.pieces(from: SpeakerGrouping.cut(speech, at: turns, in: audio),
                                          duration: audio.duration,
                                          speaker: { SpeakerGrouping.speaker(from: $0.start, to: $0.end, in: turns) })
        guard !pieces.isEmpty else { return [] }
        #if targetEnvironment(simulator)
        let useGPU = false
        #else
        let useGPU = true
        #endif

        var heard: [Heard?] = []
        // Each engine goes out of scope before the next loads, so only one
        // model is in memory at a time.
        do {
            let engine = try WhisperEngine(model: SpeechModelStore.mixedModel(in: folder), useGPU: useGPU)
            for (index, piece) in pieces.enumerated() {
                heard.append(try await listen(engine, to: piece, in: audio, language: "bn"))
                await progress(0.65 * Double(index + 1) / Double(pieces.count))
            }
        }

        var texts = zip(pieces, heard).map { piece, first -> String? in
            guard let first, TranscriptMerger.isReliable(first, seconds: piece.length) else { return nil }
            return first.text
        }
        let english = heard.indices.filter { heard[$0].map(TranscriptMerger.needsEnglish) ?? false }
        if !english.isEmpty {
            let engine = try WhisperEngine(model: SpeechModelStore.englishModel(in: folder), useGPU: useGPU)
            for (done, index) in english.enumerated() {
                var second = try await listen(engine, to: pieces[index], in: audio, language: "en")
                if pieces[index].length > 8, second.map({ SpeechText.isLoop($0.text) }) ?? true {
                    // A long piece that changes language can throw the English model
                    // off completely. Half at a time, it gets the English half right.
                    var halves: [Heard] = []
                    for half in pieces[index].halves {
                        if let part = try await listen(engine, to: half, in: audio, language: "en"),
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
    private static func listen(_ engine: WhisperEngine, to piece: SpeechRange, in audio: SpeechAudio,
                               language: String) async throws -> Heard? {
        let samples = audio.samples(piece)
        for attempt in 0..<3 {
            try Task.checkCancellation()
            try await waitUntilOnScreen()
            do {
                return try await engine.listen(to: samples, language: language)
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
}
