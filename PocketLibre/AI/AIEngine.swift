import Foundation
import FoundationModels
import HuggingFace
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Observation
import os
import Tokenizers

enum EngineKind: String, CaseIterable, Identifiable {
    case apple
    case huggingFace
    var id: String { rawValue }
    var label: String {
        switch self {
        case .apple: "Apple Intelligence (built in)"
        case .huggingFace: "Hugging Face model (MLX)"
        }
    }
}

/// A small open model suited to summarizing and extracting from transcripts.
/// All run on the iPhone's GPU through MLX; nothing leaves the phone after
/// the one-time download from Hugging Face.
struct HFModelOption: Identifiable {
    let id: String
    let name: String
    let detail: String
    /// How much transcript (in tokens) to send per request. Well under each
    /// model's context window, to leave memory for the KV cache on a phone.
    let inputBudgetTokens: Int
    /// Rough size of the weights in memory, to check it fits before loading.
    let approxGB: Double
    let configuration: ModelConfiguration

    /// All small enough to load well inside iOS's per-app memory limit, with
    /// room left for the transcript being summarized.
    static let all: [HFModelOption] = [
        HFModelOption(id: LLMRegistry.lfm3_1_7b_4bit.name,
                      name: "LFM3 1.7B (4-bit)",
                      detail: "Liquid AI's newest small model, built for following instructions and structured output. About 1 GB. Recommended.",
                      inputBudgetTokens: 16_000,
                      approxGB: 1.1,
                      configuration: LLMRegistry.lfm3_1_7b_4bit),
        HFModelOption(id: LLMRegistry.qwen3_5_2b_4bit.name,
                      name: "Qwen3.5 2B (4-bit)",
                      detail: "Alibaba's small Qwen. Good all-rounder, about 1.4 GB.",
                      inputBudgetTokens: 16_000,
                      approxGB: 1.5,
                      configuration: LLMRegistry.qwen3_5_2b_4bit),
        HFModelOption(id: LLMRegistry.llama3_2_3B_4bit.name,
                      name: "Llama 3.2 3B Instruct (4-bit)",
                      detail: "Meta's dependable 3B model, about 1.8 GB.",
                      inputBudgetTokens: 12_000,
                      approxGB: 1.9,
                      configuration: LLMRegistry.llama3_2_3B_4bit),
        HFModelOption(id: LLMRegistry.llama3_2_1B_4bit.name,
                      name: "Llama 3.2 1B Instruct (4-bit)",
                      detail: "The smallest and fastest, about 0.7 GB. Simpler summaries; use it if the others won't load.",
                      inputBudgetTokens: 12_000,
                      approxGB: 0.8,
                      configuration: LLMRegistry.llama3_2_1B_4bit),
    ]

    static var defaultOption: HFModelOption { all[0] }
}

enum AIError: LocalizedError {
    case appleUnavailable(String)
    case modelNotReady
    case notEnoughMemory(String, Double, Double)
    case generation(String)

    var errorDescription: String? {
        switch self {
        case .appleUnavailable(let why): "Apple Intelligence isn't available: \(why)"
        case .modelNotReady: "Download the Hugging Face model in Settings first."
        case .notEnoughMemory(let name, let need, let have):
            String(format: "%@ needs about %.1f GB of memory, but iOS lets this app use about %.1f GB right now. Pick a smaller model in Settings, or close other apps and try again.", name, need, have)
        case .generation(let why): why
        }
    }
}

/// Picks and runs the language model. Both engines go through the same
/// Foundation Models `LanguageModelSession` API: Apple's on-device model
/// directly, and Hugging Face models through mlx-swift-lm's MLXLanguageModel
/// adapter, so guided generation (@Generable) works with either.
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
                hfModel = nil
                refreshHFState()
            }
        }
    }
    private(set) var hfState: HFState = .notDownloaded

    @ObservationIgnored private var hfModel: MLXLanguageModel?

    init() {
        kind = EngineKind(rawValue: UserDefaults.standard.string(forKey: "ai.kind") ?? "") ?? .apple
        hfModelID = UserDefaults.standard.string(forKey: "ai.hfModel") ?? HFModelOption.defaultOption.id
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

    private func makeHFModel(_ option: HFModelOption) -> MLXLanguageModel {
        let handlers = LoadProgressHandlers(download: { [weak self] progress in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let engine = self, case .downloading = engine.hfState else { return }
                engine.hfState = .downloading(fraction)
            }
        })
        return #huggingFaceLanguageModel(
            configuration: option.configuration,
            capabilities: [.guidedGeneration],
            progress: handlers)
    }

    func refreshHFState() {
        if hfModel != nil { hfState = .loaded; return }
        let probe = makeHFModel(hfOption)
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
    @discardableResult
    func loadHFModel() async throws -> MLXLanguageModel {
        if let hfModel { return hfModel }
        let option = hfOption
        // iOS ends an app that goes over its memory allowance; check first.
        let availableGB = Double(os_proc_available_memory()) / 1_073_741_824
        if availableGB > 0, availableGB < option.approxGB * 1.15 {
            let error = AIError.notEnoughMemory(option.name, option.approxGB, availableGB)
            hfState = .failed(error.localizedDescription)
            throw error
        }
        hfState = .downloading(0)
        let model = makeHFModel(option)
        do {
            try await model.preload()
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
        refreshHFState()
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
            let model = try await loadHFModel()
            return LanguageModelSession(model: model, instructions: instructions)
        }
    }

    /// One-shot text answer in a fresh session.
    func respond(instructions: String, prompt: String, temperature: Double = 0.3) async throws -> String {
        let session = try await session(instructions: instructions)
        do {
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: temperature))
            return Self.cleaned(response.content)
        } catch {
            throw AIError.generation(Self.describe(error))
        }
    }

    /// One-shot structured answer in a fresh session.
    func respond<T: Generable>(instructions: String, prompt: String, generating type: T.Type) async throws -> T {
        let session = try await session(instructions: instructions)
        do {
            let response = try await session.respond(to: prompt, generating: type,
                                                     options: GenerationOptions(temperature: 0.2))
            return response.content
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
            return "Apple's model declined this content (its safety guardrails). Try the Hugging Face model in Settings."
        }
        if text.localizedCaseInsensitiveContains("unsupportedLanguage") {
            return "Apple's model doesn't support a language in this recording. Try Qwen3.5 2B, under Hugging Face model in Settings."
        }
        return error.localizedDescription
    }
}
