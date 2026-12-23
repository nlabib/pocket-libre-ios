import Foundation
import FoundationModels
import Observation

enum ProcessingError: LocalizedError {
    case summaryFailed(String)
    case speechModelsMissing
    var errorDescription: String? {
        switch self {
        case .speechModelsMissing: "Download the English + Bangla speech models in Settings first."
        case .summaryFailed(let why): "Transcript saved, but the summary failed: \(why)"
        }
    }
}

/// Transcribes, labels speakers and summarizes recordings one at a time,
/// writing every result next to the recording as soon as it exists.
@MainActor
@Observable
final class Processor {
    struct Status: Equatable {
        var stage: String
        var progress: Double?
    }

    private(set) var queue: [String] = []
    private(set) var current: String?
    private(set) var status: Status?
    private(set) var errors: [String: String] = [:]
    /// Goes up each time a recording finishes processing (drives a success haptic).
    private(set) var finishedCount = 0
    /// Recordings whose mind map is being drawn on its own.
    private(set) var mindMapping: Set<String> = []

    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let engine: AIEngine
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let speechModels: SpeechModelStore

    init(library: Library, engine: AIEngine, settings: AppSettings, speechModels: SpeechModelStore) {
        self.speechModels = speechModels
        self.library = library
        self.engine = engine
        self.settings = settings
    }

    func isPending(_ id: String) -> Bool { current == id || queue.contains(id) }

    func enqueue(_ item: LibraryItem) {
        guard !isPending(item.id) else { return }
        errors[item.id] = nil
        queue.append(item.id)
        if worker == nil {
            worker = Task { [weak self] in await self?.run() }
        }
    }

    func cancelAll() {
        queue.removeAll()
        worker?.cancel()
    }

    private func run() async {
        while !queue.isEmpty, !Task.isCancelled {
            let id = queue.removeFirst()
            current = id
            guard let item = library.items.first(where: { $0.id == id }) else { continue }
            let activity = BackgroundActivity("Processing \(item.timestamp)")
            var cancelled = false
            do {
                try await process(item)
                finishedCount += 1
            } catch is CancellationError {
                cancelled = true
            } catch {
                errors[id] = error.localizedDescription
            }
            activity.end()
            if cancelled { break }
        }
        current = nil
        status = nil
        worker = nil
    }

    private func process(_ item: LibraryItem) async throws {
        library.ensureLocal(item.audioURL)

        // 1. Transcribe (on device).
        status = Status(stage: "Transcribing…", progress: 0)
        let raw: [TranscriptSegment]
        let localeID: String
        if settings.languageID == AppSettings.mixedLanguageID {
            guard speechModels.state == .ready,
                  let voiceDetector = Bundle.main.url(forResource: "silero-vad-v6.2.0", withExtension: "bin") else {
                throw ProcessingError.speechModelsMissing
            }
            // The speech and language models don't fit in memory together.
            engine.unloadHFModel()
            raw = try await MixedTranscriber.transcribe(item.audioURL, models: SpeechModelStore.folder,
                                                        voiceDetector: voiceDetector) { [weak self] p in
                self?.status = Status(stage: "Transcribing English and Bangla…", progress: p)
            }
            localeID = settings.languageID
        } else {
            let preferred = settings.languageID.isEmpty ? Locale.current : Locale(identifier: settings.languageID)
            let (segments, locale) = try await Transcriber.transcribe(item.audioURL, locale: preferred) { [weak self] p in
                self?.status = Status(stage: "Transcribing…", progress: p)
            }
            raw = segments
            localeID = locale.identifier
        }
        var details = library.details(for: item) ?? RecordingDetails()
        details.transcriptionLocale = localeID
        details.speakersGuessed = false
        details.segments = raw
        guard !raw.isEmpty else {
            details.title = "No speech"
            details.processedAt = Date()
            try library.write("", to: item.transcriptURL)
            try library.writeDetails(details, for: item)
            library.refresh()
            return
        }
        // Save the plain transcript straight away, so it survives a later failure.
        try library.write(TranscriptText.format(raw), to: item.transcriptURL)
        try library.writeDetails(details, for: item)
        library.refresh()
        try Task.checkCancellation()

        // 2. Speakers (a guess from the text; optional).
        var segments = raw
        if settings.labelSpeakers {
            status = Status(stage: "Working out who's speaking…", progress: nil)
            if let labeled = try? await Analysis.labelSpeakers(raw, engine: engine) {
                segments = labeled
                details.speakersGuessed = true
            }
        }
        let transcript = TranscriptText.format(segments)
        details.segments = segments
        try library.write(transcript, to: item.transcriptURL)
        try library.writeDetails(details, for: item)
        try Task.checkCancellation()

        // 3. Summary, then title and action items from it.
        status = Status(stage: "Summarizing with \(engine.engineDescription)…", progress: 0)
        let summary: String
        do {
            summary = try await Analysis.summarize(transcript, style: settings.summaryStyle, engine: engine) { [weak self] p in
                self?.status = Status(stage: "Summarizing with \(self?.engine.engineDescription ?? "")…", progress: p)
            }
        } catch {
            library.refresh()
            throw ProcessingError.summaryFailed(error.localizedDescription)
        }
        status = Status(stage: "Finding action items…", progress: nil)
        if let insights = try? await Analysis.insights(summary: summary, engine: engine) {
            details.title = insights.title.trimmingCharacters(in: .whitespacesAndNewlines)
            try? library.writeJSON(Analysis.entitiesJSON(insights), to: item.entitiesURL)
        }
        details.snippet = Analysis.snippet(from: summary)

        status = Status(stage: "Drawing the mind map…", progress: nil)
        if let map = try? await Analysis.mindMap(transcript: transcript, summary: summary, engine: engine) {
            try? library.saveMindMap(map, for: item)
        }

        details.engine = engine.engineDescription
        details.processedAt = Date()

        let document = "# \(item.timestamp) (\(Self.stamp()))\n\n\(summary)\n\n---\n\n## Full Transcript\n\n\(transcript)"
        try library.write(document, to: item.summaryURL)
        try library.writeDetails(details, for: item)
        library.refresh()
    }

    /// Make (or remake) just the mind map of a processed recording.
    func makeMindMap(for item: LibraryItem) async {
        guard !mindMapping.contains(item.id) else { return }
        mindMapping.insert(item.id)
        defer { mindMapping.remove(item.id) }
        let transcript = library.text(at: item.transcriptURL) ?? ""
        let summary = library.text(at: item.summaryURL).map(Self.summaryBody) ?? ""
        guard !transcript.isEmpty || !summary.isEmpty else { return }
        do {
            let map = try await Analysis.mindMap(transcript: transcript, summary: summary, engine: engine)
            try library.saveMindMap(map, for: item)
            errors[item.id] = nil
        } catch {
            errors[item.id] = "The mind map failed: \(error.localizedDescription)"
        }
    }

    /// Local time with its UTC offset, e.g. "2026-10-06 17:05 -06:00", as the desktop tool writes it.
    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm xxx"
        return f.string(from: date)
    }

    /// The summary part of a `_summary.md` file, without the header line and appended transcript.
    static func summaryBody(_ document: String) -> String {
        var body = document
        if let range = body.range(of: "\n---\n\n## Full Transcript") {
            body = String(body[..<range.lowerBound])
        }
        if body.hasPrefix("# "), let newline = body.firstIndex(of: "\n") {
            body = String(body[newline...])
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Questions and answers about one recording.
@MainActor
@Observable
final class RecordingChat {
    struct Message: Identifiable, Equatable {
        enum Role { case user, assistant }
        let id = UUID()
        let role: Role
        let text: String
    }

    private(set) var messages: [Message] = []
    private(set) var thinking = false
    private(set) var error: String?

    @ObservationIgnored private var session: LanguageModelSession?
    @ObservationIgnored private let item: LibraryItem
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let engine: AIEngine

    init(item: LibraryItem, library: Library, engine: AIEngine) {
        self.item = item
        self.library = library
        self.engine = engine
    }

    func ask(_ question: String) async {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !thinking else { return }
        messages.append(Message(role: .user, text: question))
        thinking = true
        error = nil
        defer { thinking = false }
        for attempt in 0..<2 {
            do {
                if session == nil || attempt > 0 {
                    session = try await engine.session(instructions: instructions(for: question))
                }
                guard let session else { return }
                let response = try await session.respond(to: question, options: GenerationOptions(temperature: 0.3))
                messages.append(Message(role: .assistant, text: AIEngine.cleaned(response.content)))
                return
            } catch {
                // Most likely a full context window: start a fresh session once.
                if attempt == 1 { self.error = AIEngine.describe(error) }
            }
        }
    }

    private func instructions(for question: String) -> String {
        let transcript = library.text(at: item.transcriptURL) ?? ""
        let summary = library.text(at: item.summaryURL).map(Processor.summaryBody) ?? ""
        let budget = engine.inputBudgetCharacters * 2 / 3
        var material: String
        if transcript.count <= budget {
            material = "Transcript:\n" + transcript
        } else {
            // Too long to include whole: the summary plus the parts that match the question best.
            let words = Set(question.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 })
            let chunks = TranscriptText.chunks(transcript, limit: 2_000)
            let ranked = chunks.enumerated().sorted { a, b in
                score(a.element, words) > score(b.element, words)
            }
            material = "Summary:\n" + summary + "\n\nRelevant transcript excerpts:\n"
            var used = material.count
            for (_, chunk) in ranked where used + chunk.count < budget {
                material += chunk + "\n…\n"
                used += chunk.count + 3
            }
        }
        return """
            You answer questions about one recorded conversation, using only the material below. \
            If the answer isn't there, say so plainly. Mention timestamps like [12:34] when they help. \
            Keep answers short.

            \(material)
            """
    }

    private func score(_ text: String, _ words: Set<String>) -> Int {
        let lower = text.lowercased()
        return words.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
    }
}
