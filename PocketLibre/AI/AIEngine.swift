import Foundation
import FoundationModels
import HuggingFace
import LiteRTLM
import LiteRTLMFoundationModels
import MLX
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Observation
import os
import Tokenizers
import UIKit

enum EngineKind: String, CaseIterable, Identifiable {
    case apple
    case huggingFace
    var id: String { rawValue }
    var label: String {
        switch self {
        case .apple: "Apple Intelligence (built in)"
        case .huggingFace: "Downloaded model"
        }
    }
}

/// A small open model suited to summarizing and extracting from transcripts.
/// Nothing leaves the phone after the one-time download from Hugging Face.
struct HFModelOption: Identifiable {
    enum Runtime {
        /// On the GPU, so only while the app is on screen.
        case mlx(ModelConfiguration)
        /// Google's runtime: on the GPU while the app is on screen, and on the
        /// processor, in about a gigabyte of memory, while it isn't.
        case liteRT(LiteRTFile)
    }

    let id: String
    let name: String
    let detail: String
    /// How much transcript (in tokens) to send per request. Well under each
    /// model's context window, to leave memory for the KV cache on a phone.
    let inputBudgetTokens: Int
    /// Size of the language weights in memory (GiB), to check it fits before
    /// loading. Less than the download for models that can also see and hear,
    /// because those parts are never loaded.
    let approxGB: Double
    let runtime: Runtime

    /// Can carry on after the app leaves the screen.
    var worksOffScreen: Bool { if case .liteRT = runtime { true } else { false } }

    /// From the most capable to the smallest. `recommended` picks the one that
    /// suits this iPhone's memory.
    static let all: [HFModelOption] = [
        HFModelOption(id: gemmaID,
                      name: "Gemma 4 E4B",
                      detail: "Google's model for phones, a 3.5 GB download that takes 5.7 GB in use. Understood mixed Bangla and English best in our test, and keeps working while the iPhone is locked.",
                      inputBudgetTokens: 8_000,
                      approxGB: 1.3,
                      runtime: .liteRT(.gemma4E4B)),
        HFModelOption(id: qwen4B.name,
                      name: "Qwen3.5 4B",
                      detail: "Alibaba's mid-size model, a 3.1 GB download. A little less exact with Bangla than Gemma. Only works while the app is open.",
                      inputBudgetTokens: 12_000,
                      approxGB: 2.3,
                      runtime: .mlx(qwen4B)),
        HFModelOption(id: LLMRegistry.lfm3_1_7b_4bit.name,
                      name: "LFM3 1.7B",
                      detail: "Liquid AI's newest small model, built for following instructions and structured output. About 1 GB. For iPhones with less memory.",
                      inputBudgetTokens: 16_000,
                      approxGB: 1.1,
                      runtime: .mlx(LLMRegistry.lfm3_1_7b_4bit)),
        HFModelOption(id: LLMRegistry.qwen3_5_2b_4bit.name,
                      name: "Qwen3.5 2B",
                      detail: "Alibaba's small Qwen. Good all-rounder, about 1.4 GB.",
                      inputBudgetTokens: 16_000,
                      approxGB: 1.5,
                      runtime: .mlx(LLMRegistry.qwen3_5_2b_4bit)),
        HFModelOption(id: LLMRegistry.llama3_2_3B_4bit.name,
                      name: "Llama 3.2 3B Instruct",
                      detail: "Meta's dependable 3B model, about 1.8 GB.",
                      inputBudgetTokens: 12_000,
                      approxGB: 1.9,
                      runtime: .mlx(LLMRegistry.llama3_2_3B_4bit)),
        HFModelOption(id: LLMRegistry.llama3_2_1B_4bit.name,
                      name: "Llama 3.2 1B Instruct",
                      detail: "The smallest and fastest, about 0.7 GB. Simpler summaries; use it if the others won't load.",
                      inputBudgetTokens: 12_000,
                      approxGB: 0.8,
                      runtime: .mlx(LLMRegistry.llama3_2_1B_4bit)),
    ]

    static let gemmaID = "litert-community/gemma-4-E4B-it-litert-lm"
    private static let qwen4B = ModelConfiguration(id: "mlx-community/Qwen3.5-4B-4bit",
                                                   extraEOSTokens: ["<|im_end|>"])

    /// iPhones sold as 12 GB report a little less than that.
    static var defaultOption: HFModelOption {
        let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let id = memoryGB > 7 ? gemmaID : LLMRegistry.lfm3_1_7b_4bit.name
        return all.first { $0.id == id } ?? all[0]
    }
}

enum AIError: LocalizedError {
    case appleUnavailable(String)
    case modelNotReady
    case notEnoughMemory(String, Double, Double)
    case generation(String)
    /// The app left the screen, where a downloaded model can't run.
    case leftScreen
    /// iOS closed the app the last time this model ran.
    case closedApp(String)

    var errorDescription: String? {
        switch self {
        case .appleUnavailable(let why): "Apple Intelligence isn't available: \(why)"
        case .modelNotReady: "Download the summary model in Settings first, under Summaries and AI."
        case .notEnoughMemory(let name, let need, let have):
            String(format: "%@ needs about %.1f GB of memory, but iOS lets this app use about %.1f GB right now. Pick a smaller model in Settings, or close other apps and try again.", name, need, have)
        case .generation(let why): why
        case .closedApp(let name): "\(name) used more memory than iOS allows and the app was closed. Pick a smaller model in Settings."
        case .leftScreen: "This model only runs while the app is open. Come back to the app and try again."
        }
    }
}

private final class Flag: @unchecked Sendable { var isSet = false }          // only touched on the main thread

/// Picks and runs the language model. Both engines go through the same
/// Foundation Models `LanguageModelSession` API: Apple's on-device model
/// directly, and downloaded models through the adapters that come with
/// mlx-swift-lm and LiteRT-LM, so guided generation (@Generable) works with all.
@MainActor
@Observable
final class AIEngine {
    enum HFState: Equatable {
        case notDownloaded
        case downloading(Double)
        case downloaded
        case loaded
        case failed(String)
    }

    var kind: EngineKind {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "ai.kind") }
    }
    var hfModelID: String {
        didSet {
            UserDefaults.standard.set(hfModelID, forKey: "ai.hfModel")
            if oldValue != hfModelID {
                UserDefaults.standard.removeObject(forKey: Self.closedAppKey)
                unloadHFModel()
            }
        }
    }
    private(set) var hfState: HFState = .notDownloaded

    /// Set while a downloaded model is at work. Still set at the next launch
    /// means iOS closed the app meanwhile, almost always for lack of memory.
    private nonisolated static let runningKey = "ai.running"
    private static let closedAppKey = "ai.closedApp"

    @ObservationIgnored private var hfModel: MLXLanguageModel?
    @ObservationIgnored private var liteRT: (model: LiteRTLanguageModel, onGPU: Bool)?
    private var isLoaded: Bool { hfModel != nil || liteRT != nil }

    init() {
        let savedKind = EngineKind(rawValue: UserDefaults.standard.string(forKey: "ai.kind") ?? "") ?? .apple
        kind = savedKind
        // Someone already using a downloaded model without having picked one has
        // the old default. Keep it, rather than fetch gigabytes unasked.
        let old = savedKind == .huggingFace ? LLMRegistry.lfm3_1_7b_4bit.name : HFModelOption.defaultOption.id
        var id = UserDefaults.standard.string(forKey: "ai.hfModel") ?? old
        if id == LLMRegistry.gemma4_e4b_it_4bit.name { id = HFModelOption.gemmaID }     // the old, heavier version
        hfModelID = id
        let defaults = UserDefaults.standard
        if let model = defaults.string(forKey: Self.runningKey) {
            defaults.set(model, forKey: Self.closedAppKey)
            defaults.removeObject(forKey: Self.runningKey)
        }
        // Being closed after the app has left the screen is normal.
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: nil) { _ in
            UserDefaults.standard.removeObject(forKey: Self.runningKey)
        }
        refreshHFState()
    }

    var hfOption: HFModelOption {
        HFModelOption.all.first { $0.id == hfModelID } ?? HFModelOption.defaultOption
    }

    var engineDescription: String {
        kind == .apple ? "Apple Intelligence" : hfOption.name
    }

    // MARK: - Apple

    var appleStatus: (available: Bool, message: String) {
        switch SystemLanguageModel.default.availability {
        case .available:
            return (true, "Ready on this iPhone.")
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return (false, "This device doesn't support Apple Intelligence.")
            case .appleIntelligenceNotEnabled:
                return (false, "Turn on Apple Intelligence in Settings › Apple Intelligence & Siri.")
            case .modelNotReady:
                return (false, "The model is still downloading. Keep the iPhone on WiFi and power.")
            @unknown default:
                return (false, String(describing: reason))
            }
        @unknown default:
            return (false, "Unknown status.")
        }
    }

    // MARK: - Hugging Face

    private func makeHFModel(_ option: HFModelOption, _ configuration: ModelConfiguration) -> MLXLanguageModel {
        let handlers = LoadProgressHandlers(download: { [weak self] progress in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let engine = self, case .downloading = engine.hfState else { return }
                engine.hfState = .downloading(fraction)
                // Everything is here, so now it goes into memory.
                if fraction >= 1 { UserDefaults.standard.set(engine.hfModelID, forKey: Self.runningKey) }
            }
        })
        return #huggingFaceLanguageModel(
            configuration: configuration,
            capabilities: [.guidedGeneration],
            progress: handlers)
    }

    func refreshHFState(force: Bool = false) {
        if isLoaded { hfState = .loaded; return }
        if force { hfState = .notDownloaded }
        let configuration: ModelConfiguration
        switch hfOption.runtime {
        case .liteRT(let file):
            if case .downloading = hfState { return }
            hfState = file.isDownloaded ? .downloaded : .notDownloaded
            return
        case .mlx(let found):
            configuration = found
        }
        let probe = makeHFModel(hfOption, configuration)
        let id = hfModelID
        Task { @MainActor [weak self] in
            let availability = await probe.availability
            guard let self, self.hfModelID == id, self.hfModel == nil else { return }
            if case .downloading = self.hfState { return }
            switch availability {
            case .available: self.hfState = .downloaded
            default: self.hfState = .notDownloaded
            }
        }
    }

    /// Download (first time) and load the selected Hugging Face model.
    /// - anyway: try even if this model got the app closed last time.
    func loadHFModel(anyway: Bool = false) async throws {
        switch hfOption.runtime {
        case .mlx(let configuration): _ = try await mlxModel(configuration, anyway: anyway)
        case .liteRT(let file):
            if anyway { UserDefaults.standard.removeObject(forKey: Self.closedAppKey) }
            try await download(file)
            _ = try await liteRTModel(file)
        }
    }

    private func download(_ file: LiteRTFile) async throws {
        guard !file.isDownloaded else { return }
        let id = hfModelID
        hfState = .downloading(0)
        do {
            try await file.download { [weak self] fraction in
                if case .downloading = self?.hfState { self?.hfState = .downloading(fraction) }
            }
        } catch {
            hfState = error is CancellationError ? .notDownloaded : .failed(error.localizedDescription)
            throw error
        }
        guard id == hfModelID else { throw CancellationError() }
    }

    /// Loads for where the app is now: the GPU on screen if there's memory for
    /// it, the processor otherwise.
    private func liteRTModel(_ file: LiteRTFile) async throws -> LiteRTLanguageModel {
        guard file.isDownloaded else { throw AIError.modelNotReady }
        let option = hfOption
        let onGPU = canUseGPU(file)
        if let liteRT, liteRT.onGPU == onGPU { return liteRT.model }
        if liteRT != nil {
            liteRT = nil
            await LiteRTLanguageModel.releaseCachedEngines()
        }
        let availableGB = Double(os_proc_available_memory()) / 1_073_741_824
        if availableGB > 0, availableGB < option.approxGB {
            let error = AIError.notEnoughMemory(option.name, option.approxGB, availableGB)
            hfState = .failed(error.localizedDescription)
            throw error
        }
        // Room for the transcript, the instructions and the answer.
        let model = try LiteRTLanguageModel(modelPath: file.url.path, backend: onGPU ? .gpu : .cpu(),
                                            maxTokens: option.inputBudgetTokens + 4_000, cacheDir: file.cache.path)
        liteRT = (model, onGPU)
        hfState = .loaded
        return model
    }

    private func canUseGPU(_ file: LiteRTFile) -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard UIApplication.shared.applicationState == .active,
              UserDefaults.standard.string(forKey: Self.closedAppKey) != hfModelID else { return false }
        if liteRT?.onGPU == true { return true }        // its memory is already taken
        return Double(os_proc_available_memory()) / 1_073_741_824 > file.gpuGB
        #endif
    }

    private func mlxModel(_ configuration: ModelConfiguration, anyway: Bool = false) async throws -> MLXLanguageModel {
        if let hfModel { return hfModel }
        let option = hfOption
        let defaults = UserDefaults.standard
        if anyway { defaults.removeObject(forKey: Self.closedAppKey) }
        if defaults.string(forKey: Self.closedAppKey) == option.id {
            let error = AIError.closedApp(option.name)
            hfState = .failed(error.localizedDescription)
            throw error
        }
        // iOS ends an app that goes over its memory allowance; check first.
        let availableGB = Double(os_proc_available_memory()) / 1_073_741_824
        if availableGB > 0, availableGB < option.approxGB * 1.15 {
            let error = AIError.notEnoughMemory(option.name, option.approxGB, availableGB)
            hfState = .failed(error.localizedDescription)
            throw error
        }
        if hfState == .downloaded { defaults.set(option.id, forKey: Self.runningKey) }
        defer { defaults.removeObject(forKey: Self.runningKey) }
        hfState = .downloading(0)
        // Buffers MLX keeps for reuse count towards the memory limit too. Set
        // here and not at launch, because it starts up the GPU.
        Memory.cacheLimit = 128 * 1024 * 1024
        let model = makeHFModel(option, configuration)
        do {
            try await model.preload()
        } catch is CancellationError {
            refreshHFState(force: true)
            throw CancellationError()
        } catch {
            hfState = .failed(error.localizedDescription)
            throw error
        }
        guard option.id == hfModelID else { throw CancellationError() }
        hfModel = model
        hfState = .loaded
        return model
    }

    func unloadHFModel() {
        hfModel = nil
        if liteRT != nil {
            liteRT = nil
            Task { await LiteRTLanguageModel.releaseCachedEngines() }
        }
        refreshHFState()
    }

    /// Frees what can't be used off screen.
    func leftScreen() {
        if liteRT?.onGPU != false { unloadHFModel() }
    }

    // MARK: - Sessions

    /// Tokens of input to send per request with the current engine.
    var inputBudgetTokens: Int {
        switch kind {
        case .apple: max(2_000, SystemLanguageModel.default.contextSize - 2_000)
        case .huggingFace: hfOption.inputBudgetTokens
        }
    }

    /// Conservative character budget (English is roughly 3–4 characters per token).
    var inputBudgetCharacters: Int { inputBudgetTokens * 3 }

    /// A fresh session (fresh context window) with the current engine.
    func session(instructions: String) async throws -> LanguageModelSession {
        switch kind {
        case .apple:
            let status = appleStatus
            guard status.available else { throw AIError.appleUnavailable(status.message) }
            return LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        case .huggingFace:
            // The mark is cleared by whileAllowed.
            switch hfOption.runtime {
            case .mlx(let configuration):
                let model = try await mlxModel(configuration)
                UserDefaults.standard.set(hfModelID, forKey: Self.runningKey)
                return LanguageModelSession(model: model, instructions: instructions)
            case .liteRT(let file):
                let model = try await liteRTModel(file)
                if liteRT?.onGPU == true { UserDefaults.standard.set(hfModelID, forKey: Self.runningKey) }
                return LanguageModelSession(model: model, instructions: instructions)
            }
        }
    }

    /// Models that only run on the GPU, which iOS only allows on screen.
    var needsScreen: Bool { kind == .huggingFace && !hfOption.worksOffScreen }

    /// Runs a downloaded model where iOS allows it. GPU work that is still going
    /// when the app leaves the screen would close the app, so it is stopped as
    /// the app starts to leave. It's done again if the app is back right away
    /// (after a look at Control Center, say), or on the processor if the model can.
    func whileAllowed<T>(again: Bool = true, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        guard kind == .huggingFace else { return try await work() }
        while true {
            while UIApplication.shared.applicationState == .inactive {
                try await Task.sleep(for: .milliseconds(200))
            }
            guard UIApplication.shared.applicationState == .active else {
                guard !needsScreen, again else { throw AIError.leftScreen }
                try await BackgroundWork.shared.waitForTurn()
                return try await work()
            }
            let leaving = Flag()
            if hfModel != nil || liteRT?.onGPU == true { UserDefaults.standard.set(hfModelID, forKey: Self.runningKey) }
            let task = Task { @MainActor in try await work() }
            let observer = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated {
                        // On the processor it can simply carry on.
                        if self?.liteRT?.onGPU == false { return }
                        leaving.isSet = true
                        task.cancel()
                    }
                }
            defer {
                NotificationCenter.default.removeObserver(observer)
                UserDefaults.standard.removeObject(forKey: Self.runningKey)
            }
            do {
                return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            } catch {
                try Task.checkCancellation()
                guard leaving.isSet else { throw error }
                guard again else { throw AIError.leftScreen }
            }
        }
    }

    /// One-shot text answer in a fresh session.
    func respond(instructions: String, prompt: String, temperature: Double = 0.3) async throws -> String {
        try await answer {
            let session = try await self.session(instructions: instructions)
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: temperature))
            return Self.cleaned(response.content)
        }
    }

    /// One-shot structured answer in a fresh session.
    func respond<T: Generable>(instructions: String, prompt: String, generating type: T.Type) async throws -> T {
        try await answer {
            let session = try await self.session(instructions: instructions)
            return try await session.respond(to: prompt, generating: type,
                                             options: GenerationOptions(temperature: 0.2)).content
        }
    }

    private func answer<T>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        do {
            return try await whileAllowed(work)
        } catch let error as AIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AIError.generation(Self.describe(error))
        }
    }

    /// Strip a leaked <think>…</think> block from small open models.
    static func cleaned(_ text: String) -> String {
        var result = text
        while let open = result.range(of: "<think>"), let close = result.range(of: "</think>"),
              open.lowerBound < close.upperBound {
            result.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func describe(_ error: Error) -> String {
        let text = String(describing: error)
        if text.localizedCaseInsensitiveContains("context") {
            return "The recording is too long for the model in one go."
        }
        if text.localizedCaseInsensitiveContains("guardrail") || text.localizedCaseInsensitiveContains("unsafe") {
            return "Apple's model declined this content (its safety guardrails). Try a downloaded model in Settings."
        }
        if text.localizedCaseInsensitiveContains("unsupportedLanguage") {
            return "Apple's model doesn't support a language in this recording. Try Gemma 4 E4B or Qwen3.5 4B, under Downloaded model in Settings."
        }
        return error.localizedDescription
    }
}
