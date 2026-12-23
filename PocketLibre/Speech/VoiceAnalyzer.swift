import Foundation
import whisper

/// Finds where someone is talking, with Silero's voice detector.
final class VoiceDetector {
    private let vad: OpaquePointer

    init(model: URL) throws {
        var params = whisper_vad_default_context_params()
        params.n_threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.use_gpu = false                          // tiny; the CPU is quicker
        guard let vad = whisper_vad_init_from_file_with_params(model.path, params) else {
            throw SpeechEngineError.modelDidNotLoad
        }
        self.vad = vad
    }

    deinit { whisper_vad_free(vad) }

    func speechRanges(in samples: [Float]) throws -> [SpeechRange] {
        var params = whisper_vad_default_params()
        params.threshold = 0.35                         // a recorder across the room is quiet
        params.min_speech_duration_ms = 150
        params.min_silence_duration_ms = 300
        params.max_speech_duration_s = 18
        params.speech_pad_ms = 60
        let segments = samples.withUnsafeBufferPointer {
            whisper_vad_segments_from_samples(vad, params, $0.baseAddress, Int32($0.count))
        }
        guard let segments else { throw SpeechEngineError.failed }
        defer { whisper_vad_free_segments(segments) }
        return (0..<whisper_vad_segments_n_segments(segments)).map { i in
            // Times are in hundredths of a second.
            SpeechRange(start: Double(whisper_vad_segments_get_segment_t0(segments, i)) / 100,
                        end: Double(whisper_vad_segments_get_segment_t1(segments, i)) / 100)
        }
    }
}

/// Listens through a recording for who is talking when.
enum VoiceAnalyzer {
    /// Where someone is talking, looking at ten minutes at a time.
    static func speech(in audio: SpeechAudio, detector: URL) async throws -> [SpeechRange] {
        let work = Task.detached(priority: .userInitiated) { () throws -> [SpeechRange] in
            whisper_log_set({ _, _, _ in }, nil)
            let detector = try VoiceDetector(model: detector)
            var ranges: [SpeechRange] = []
            for start in stride(from: 0, to: audio.duration, by: 600) {
                try Task.checkCancellation()
                let found = try detector.speechRanges(in: audio.samples(SpeechRange(start: start, end: start + 600)))
                ranges += found.map { SpeechRange(start: start + $0.start, end: start + $0.end) }
            }
            return ranges
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// A voiceprint of every second or so of speech.
    static func windows(in audio: SpeechAudio, speech: [SpeechRange], model: URL,
                        progress: @escaping @MainActor (Double) -> Void) async throws -> [VoiceWindow] {
        let work = Task.detached(priority: .userInitiated) { () throws -> [VoiceWindow] in
            let model = try VoiceprintModel(model: model)
            let ranges = SpeakerGrouping.windows(in: speech)
            var windows: [VoiceWindow] = []
            for (index, range) in ranges.enumerated() {
                try Task.checkCancellation()
                if let print = model.print(of: audio.samples(range)) {
                    windows.append(VoiceWindow(start: range.start, end: range.end, print: print))
                }
                if index % 20 == 0 { await progress(Double(index) / Double(ranges.count)) }
            }
            return windows
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}
