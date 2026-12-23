import AVFoundation
import CoreMedia
import Foundation
import Speech

enum TranscriptionError: LocalizedError {
    case unavailable
    case unsupportedLanguage(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "On-device transcription isn't available on this device."
        case .unsupportedLanguage(let id): "On-device transcription doesn't support \(id) yet."
        }
    }
}

/// On-device speech-to-text with Apple's SpeechAnalyzer / SpeechTranscriber
/// (the model behind Notes and Voice Memos). Runs entirely on the iPhone; the
/// language model is downloaded once by the system and shared between apps.
@MainActor
enum Transcriber {
    /// - turns: who talks when, if known; each line then has one speaker.
    static func transcribe(_ url: URL, locale preferred: Locale, turns: [SpeakerTurn] = [],
                           progress: @escaping (Double) -> Void) async throws
        -> (segments: [TranscriptSegment], locale: Locale) {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: preferred) else {
            throw TranscriptionError.unsupportedLanguage(preferred.identifier)
        }
        let transcriber = SpeechTranscriber(locale: locale,
                                            transcriptionOptions: [],
                                            reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / max(file.processingFormat.sampleRate, 1)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let collector = Task { @MainActor () throws -> [TranscriptSegment] in
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results where result.isFinal {
                segments.append(contentsOf: sentences(in: result, turns: turns))
                if duration > 0 {
                    progress(min(result.range.end.seconds / duration, 1))
                }
            }
            return segments
        }

        do {
            if let lastSample = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        let segments = try await collector.value
        progress(1)
        return (segments, locale)
    }

    /// Split a result (often a long passage) into sentences, using the
    /// per-word audio time ranges for their start and end.
    private static func sentences(in result: SpeechTranscriber.Result, turns: [SpeakerTurn]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var text = ""
        var start: Double?
        var end = result.range.end.seconds
        var talking: Int?

        func flush() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let s = start ?? result.range.start.seconds
                out.append(TranscriptSegment(start: s, end: max(end, s), speaker: "Speaker", text: trimmed))
            }
            text = ""
            start = nil
        }

        let attributed = result.text
        for run in attributed.runs {
            let piece = String(attributed[run.range].characters)
            if let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] {
                let speaker = SpeakerGrouping.speaker(from: range.start.seconds, to: range.end.seconds, in: turns)
                if speaker != talking { flush() }
                talking = speaker
                if start == nil { start = range.start.seconds }
                end = range.end.seconds
            }
            text += piece
            let lastChar = piece.trimmingCharacters(in: .whitespaces).last
            let endsSentence = lastChar.map { ".?!".contains($0) } ?? false
            let long = (start.map { end - $0 } ?? 0) > 30
            if endsSentence || long { flush() }
        }
        flush()

        if out.isEmpty {
            let whole = String(attributed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !whole.isEmpty {
                out.append(TranscriptSegment(start: result.range.start.seconds, end: result.range.end.seconds,
                                             speaker: "Speaker", text: whole))
            }
        }
        return out
    }
}
