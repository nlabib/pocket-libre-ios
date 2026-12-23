import CoreML
import FluidAudio
import Foundation

/// Hears who talks when, with NVIDIA's Nemotron 3 Diarization. It follows up
/// to eight people, including quiet ones and quick back-and-forth, where
/// comparing voiceprints alone often heard only one.
///
/// It runs on the Neural Engine, which iOS 27 also allows off screen for apps
/// with the Background Inference entitlement.
enum SpeakerModel {
    /// Ten seconds at a time: the best of the small versions at counting people.
    private static let config = Nemotron3Config.preset(named: "c128-split-w8a8")!
    private static let folder = SpeechModelStore.folder.appendingPathComponent("Speakers", isDirectory: true)

    static var isDownloaded: Bool { UserDefaults.standard.bool(forKey: downloadedKey) }
    private static let downloadedKey = "speakerModel.downloaded"

    /// Gets the model from Hugging Face the first time (95 MB). Later calls do nothing.
    static func download() async throws { try await Downloader.shared.download() }

    /// Makes sure two callers don't download into the same folder.
    private actor Downloader {
        static let shared = Downloader()
        private var task: Task<Void, Error>?

        func download() async throws {
            guard !isDownloaded else { return }
            let task = task ?? Task {
                _ = try await load(.cpuOnly)
                UserDefaults.standard.set(true, forKey: downloadedKey)
            }
            self.task = task
            defer { self.task = nil }
            try await task.value
        }
    }

    /// Who talks when. `speaker` counts from 0 in the order people first speak.
    static func turns(in audio: SpeechAudio, progress: @escaping @MainActor (Double) -> Void) async throws -> [SpeakerTurn] {
        try await download()
        #if targetEnvironment(simulator)
        return try await listen(to: audio, on: .cpuOnly, progress: progress)
        #else
        do {
            return try await listen(to: audio, on: .cpuAndNeuralEngine, progress: progress)
        } catch where !(error is CancellationError) {
            return try await listen(to: audio, on: .cpuOnly, progress: progress)
        }
        #endif
    }

    private static func load(_ units: MLComputeUnits) async throws -> Nemotron3Models {
        try await Nemotron3Models.loadFromHuggingFace(config: config, cacheDirectory: folder, computeUnits: units)
    }

    private static func listen(to audio: SpeechAudio, on units: MLComputeUnits,
                               progress: @escaping @MainActor (Double) -> Void) async throws -> [SpeakerTurn] {
        let work = Task.detached(priority: .userInitiated) { () throws -> [SpeakerTurn] in
            let diarizer = Nemotron3Diarizer(config: config, models: try await load(units))
            var activity = SpeakerActivity()
            let step = config.chunkSeconds
            for start in stride(from: 0, to: audio.duration, by: step) {
                try Task.checkCancellation()
                diarizer.appendAudio(Array(audio.samples(SpeechRange(start: start, end: start + step))))
                for part in try diarizer.processBufferedAudio() { activity.add(part.probabilities) }
                await progress(start / audio.duration)
            }
            for part in try diarizer.finishStream() { activity.add(part.probabilities) }
            return activity.turns()
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}
