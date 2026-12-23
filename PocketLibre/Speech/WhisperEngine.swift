import Foundation
import whisper

enum SpeechEngineError: LocalizedError {
    case modelDidNotLoad
    case failed

    var errorDescription: String? {
        switch self {
        case .modelDidNotLoad: "The speech model didn't load. Close other apps and try again, or download it again in Settings."
        case .failed: "The speech model stopped working partway. Keep the app open and try again."
        }
    }
}

/// Runs a Whisper speech model on the iPhone's GPU through whisper.cpp.
/// An actor, because a whisper context can only do one thing at a time.
actor WhisperEngine {
    private let context: OpaquePointer
    private let threads: Int32
    static let sampleRate = SpeechAudio.rate

    init(model: URL, useGPU: Bool = true) throws {
        whisper_log_set({ _, _, _ in }, nil)
        threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        var params = whisper_context_default_params()
        params.use_gpu = useGPU
        params.flash_attn = true
        guard let context = whisper_init_from_file_with_params(model.path, params) else {
            throw SpeechEngineError.modelDidNotLoad
        }
        self.context = context
    }

    deinit {
        whisper_free(context)
    }

    /// The words in one piece of audio, or nil if it's most likely not speech.
    func listen(to samples: [Float], language: String) throws -> Heard? {
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = threads
        params.no_context = true
        params.no_timestamps = true
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.suppress_blank = true
        params.greedy.best_of = 1
        params.temperature_inc = 0                      // no slow second tries
        // The model normally listens to 30 seconds however short the audio is.
        // Only give it what's there, plus a margin.
        let seconds = Double(samples.count) / Double(Self.sampleRate)
        params.audio_ctx = Self.audioContext(for: seconds)

        // Whisper won't take less than a second.
        var audio = samples
        let minimum = Self.sampleRate * 11 / 10
        if audio.count < minimum { audio += [Float](repeating: 0, count: minimum - audio.count) }

        let status = language.withCString { code in
            params.language = code
            return audio.withUnsafeBufferPointer { whisper_full(context, params, $0.baseAddress, Int32($0.count)) }
        }
        guard status == 0 else { throw SpeechEngineError.failed }

        // Join bytes before decoding: one Bangla letter can span two tokens.
        var bytes: [UInt8] = []
        var logProbability = 0.0
        var tokens = 0
        var silence: Float = 0
        let end = whisper_token_eot(context)
        for segment in 0..<whisper_full_n_segments(context) {
            silence = max(silence, whisper_full_get_segment_no_speech_prob(context, segment))
            for token in 0..<whisper_full_n_tokens(context, segment)
            where whisper_full_get_token_id(context, segment, token) < end {
                if let piece = whisper_full_get_token_text(context, segment, token) {
                    bytes += UnsafeBufferPointer(start: piece, count: strlen(piece)).map { UInt8(bitPattern: $0) }
                }
                logProbability += log(Double(max(whisper_full_get_token_p(context, segment, token), 1e-6)))
                tokens += 1
            }
        }
        guard tokens > 0 else { return nil }
        let text = SpeechText.collapsingLoops(String(decoding: bytes, as: UTF8.self))
        if SpeechText.isNoise(text) { return nil }
        let confidence = logProbability / Double(tokens)
        if silence > 0.6 && confidence < -1 || confidence < -2 { return nil }
        return Heard(text: text, confidence: confidence)
    }

    /// Encoder positions (50 a second, 1500 at most) for this much audio.
    static func audioContext(for seconds: Double) -> Int32 {
        Int32(min(1500, max(512, Int((seconds + 2) * 50 / 64 + 1) * 64)))
    }
}
