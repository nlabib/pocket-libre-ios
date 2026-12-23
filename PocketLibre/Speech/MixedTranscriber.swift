import Foundation

/// Transcribes conversations that switch between English and Bangla, and
/// writes the Bangla in English letters.
///
/// 1. Skip everything but speech, and start a new piece when someone else talks.
/// 2. Write every piece with the Bangla + English model.
/// 3. Listen again, with a stronger English model, to the pieces that are
///    mostly English, and take the English wording from there.
/// 4. Spell the Bangla in English letters.
enum MixedTranscriber {
    /// - saved: where to keep the work so far, to carry on after an interruption.
    static func transcribe(_ audio: SpeechAudio, speech: [SpeechRange], turns: [SpeakerTurn], models folder: URL,
                           saved: URL? = nil,
                           progress: @escaping @MainActor (Double) -> Void) async throws -> [TranscriptSegment] {
        let pieces = SpeechChunker.pieces(from: SpeakerGrouping.cut(speech, at: turns, in: audio),
                                          duration: audio.duration,
                                          speaker: { SpeakerGrouping.speaker(from: $0.start, to: $0.end, in: turns) })
        guard !pieces.isEmpty else { return [] }

        var done = ListeningProgress.load(saved, pieces: pieces)
        // Each listener goes out of scope before the next one loads, so only
        // one model is in memory at a time.
        if done.first.count < pieces.count {
            let listener = Listener(model: SpeechModelStore.mixedModel(in: folder))
            for index in done.first.count..<pieces.count {
                done.first.append(try await listener.listen(to: audio.samples(pieces[index]), language: "bn"))
                done.save(saved)
                await progress(0.65 * Double(index + 1) / Double(pieces.count))
            }
        }

        let heard = done.first
        var texts = zip(pieces, heard).map { piece, first -> String? in
            guard let first, TranscriptMerger.isReliable(first, seconds: piece.length) else { return nil }
            return first.text
        }
        let unsure = heard.indices.filter { heard[$0].map(TranscriptMerger.needsEnglish) ?? false }
        if !unsure.isEmpty {
            let listener = Listener(model: SpeechModelStore.englishModel(in: folder))
            for (position, index) in unsure.enumerated() {
                let second: Heard?
                if let earlier = done.second.first(where: { $0.index == index }) {
                    second = earlier.heard
                } else {
                    second = try await english(pieces[index], in: audio, with: listener)
                    done.second.append(.init(index: index, heard: second))
                    done.save(saved)
                }
                if let first = heard[index] {
                    texts[index] = TranscriptMerger.choose(mixed: first, english: second, seconds: pieces[index].length)
                }
                await progress(0.65 + 0.35 * Double(position + 1) / Double(unsure.count))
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

    private static func english(_ piece: SpeechRange, in audio: SpeechAudio, with listener: Listener) async throws -> Heard? {
        let whole = try await listener.listen(to: audio.samples(piece), language: "en")
        guard piece.length > 8, whole.map({ SpeechText.isLoop($0.text) }) ?? true else { return whole }
        // A long piece that changes language can throw the English model off
        // completely. Half at a time, it gets the English half right.
        var halves: [Heard] = []
        for half in piece.halves {
            if let part = try await listener.listen(to: audio.samples(half), language: "en"),
               !SpeechText.isLoop(part.text) { halves.append(part) }
        }
        return Heard.joined(halves)
    }
}

/// One speech model, on the GPU while the app is on screen and on the
/// processor while it isn't, because iOS stops GPU work off screen.
@MainActor
private final class Listener {
    private let model: URL
    private var engine: WhisperEngine?
    private var onGPU = false

    nonisolated init(model: URL) { self.model = model }

    func listen(to samples: [Float], language: String) async throws -> Heard? {
        for attempt in 0..<4 {
            try Task.checkCancellation()
            try await BackgroundWork.shared.waitForTurn()
            do {
                return try await current().listen(to: samples, language: language)
            } catch where attempt < 3 {
                // Most likely the app left the screen halfway. Start over with a
                // fresh engine, because a failed GPU context stays failed.
                engine = nil
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        return nil
    }

    private func current() async throws -> WhisperEngine {
        #if targetEnvironment(simulator)
        let gpu = false
        #else
        let gpu = BackgroundWork.shared.onScreen
        #endif
        if let engine, onGPU == gpu { return engine }
        engine = nil                                    // free it before loading the other
        let model = model
        let fresh = try await Task.detached { try WhisperEngine(model: model, useGPU: gpu) }.value
        engine = fresh
        onGPU = gpu
        return fresh
    }
}
