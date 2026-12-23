import Foundation
import FoundationModels
import Observation
import os
import UIKit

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

/// Transcribes, recognizes voices and summarizes recordings one at a time,
/// writing every result next to the recording as soon as it exists.
@MainActor
@Observable
final class Processor {
    struct Status: Equatable {
        var stage: String
        var progress: Double?
    }

    /// A recording that isn't finished. Kept across launches, so nothing is
    /// lost when iOS closes the app.
    private struct Job: Codable {
        let id: String
        /// The transcript is saved; the summary is next.
        var transcribed = false
        /// It got stuck off screen, and carries on once the app is open.
        var needsScreen = false
        /// Times it was started without getting any further.
        var starts = 0
    }

    private var jobs: [Job] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(jobs), forKey: Self.jobsKey) }
    }
    private static let jobsKey = "processing.jobs"

    /// Recordings waiting for their turn.
    var queue: [String] { jobs.map(\.id).filter { $0 != current } }
    private(set) var current: String?
    private(set) var status: Status? {
        didSet {
            guard let status, status != oldValue else { return }
            BackgroundWork.shared.report(status.stage, fraction: overall(status))
        }
    }
    private(set) var errors: [String: String] = [:]
    /// Something to tell about a recording once it's done.
    @ObservationIgnored private var notes: [String: String] = [:]
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PocketLibre", category: "Processor")
    /// Goes up each time a recording finishes processing (drives a success haptic).
    private(set) var finishedCount = 0
    /// Recordings whose mind map is being drawn on its own.
    private(set) var mindMapping: Set<String> = []

    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let engine: AIEngine
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let speechModels: SpeechModelStore
    @ObservationIgnored private let speakers: Speakers

    init(library: Library, engine: AIEngine, settings: AppSettings, speechModels: SpeechModelStore, speakers: Speakers) {
        self.speakers = speakers
        self.speechModels = speechModels
        self.library = library
        self.engine = engine
        self.settings = settings
        if let data = UserDefaults.standard.data(forKey: Self.jobsKey),
           let saved = try? JSONDecoder().decode([Job].self, from: data) {
            jobs = saved
        }
        ListeningProgress.removeAll(except: jobs.map(\.id))

        BackgroundWork.shared.onTurn = { [weak self] in self?.carryOn() }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBack() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.jobs.isEmpty { BackgroundWork.shared.planForCharging() }
                // iOS closes big apps first.
                self.engine.leftScreen()
            }
        }
    }

    func isPending(_ id: String) -> Bool { current == id || jobs.contains { $0.id == id } }

    func enqueue(_ item: LibraryItem) {
        guard !isPending(item.id) else { return }
        errors[item.id] = nil
        jobs.append(Job(id: item.id))
        carryOn()
    }

    func cancelAll() {
        jobs.removeAll()
        worker?.cancel()
    }

    private func cameBack() {
        for index in jobs.indices { jobs[index].needsScreen = false }
        carryOn()
    }

    /// Starts on what's waiting, if there's anything to do and we're allowed to.
    private func carryOn() {
        guard worker == nil, current == nil else { return }
        guard nextJob != nil else { return BackgroundWork.shared.finish() }
        guard BackgroundWork.shared.mayWork else { return BackgroundWork.shared.planForCharging() }
        worker = Task { [weak self] in await self?.run() }
    }

    /// The first recording that can move forward right now.
    private var nextJob: Job? {
        let onScreen = BackgroundWork.shared.onScreen
        return jobs.first { onScreen || !($0.needsScreen || ($0.transcribed && engine.needsScreen)) }
    }

    private func change(_ id: String, _ edit: (inout Job) -> Void) {
        if let index = jobs.firstIndex(where: { $0.id == id }) { edit(&jobs[index]) }
    }

    private func run() async {
        BackgroundWork.shared.begin("Working on your recordings")
        while !Task.isCancelled, BackgroundWork.shared.mayWork, let job = nextJob {
            guard let item = library.items.first(where: { $0.id == job.id }) else {
                jobs.removeAll { $0.id == job.id }
                continue
            }
            // Something about this one keeps closing the app: don't try forever.
            guard job.starts < 5 else {
                jobs.removeAll { $0.id == job.id }
                errors[job.id] = "This recording stopped partway several times. Tap Process again to retry."
                continue
            }
            current = job.id
            change(job.id) { $0.starts += 1 }
            status = Status(stage: "Starting…", progress: nil)
            let activity = BackgroundActivity("Processing \(item.timestamp)")
            do {
                try await process(item, transcribed: job.transcribed)
                finishedCount += 1
                jobs.removeAll { $0.id == job.id }
                errors[job.id] = notes.removeValue(forKey: job.id)
                if !BackgroundWork.shared.onScreen { Notifier.recordingDone() }
            } catch is CancellationError {
                // Cancelled by the user: the list is already empty.
            } catch {
                if case AIError.leftScreen = error {
                    change(job.id) { $0.needsScreen = true; $0.starts = 0 }
                } else if !BackgroundWork.shared.onScreen {
                    // Most things that fail off screen work once the app is open.
                    change(job.id) { $0.needsScreen = true }
                } else {
                    errors[job.id] = error.localizedDescription
                    jobs.removeAll { $0.id == job.id }
                }
            }
            activity.end()
        }
        current = nil
        status = nil
        worker = nil
        if !BackgroundWork.shared.onScreen { engine.unloadHFModel() }
        BackgroundWork.shared.finish()
        if !jobs.isEmpty {
            // Came back, or got something new, while this was winding down.
            if BackgroundWork.shared.onScreen { cameBack() } else { BackgroundWork.shared.planForCharging() }
        }
    }

    private func process(_ item: LibraryItem, transcribed: Bool) async throws {
        var voices: RecordingVoices?
        if !transcribed || library.details(for: item)?.segments.isEmpty != false {
            voices = try await transcribe(item)
            ListeningProgress.removeAll(except: jobs.map(\.id).filter { $0 != item.id })
            change(item.id) { $0.transcribed = true; $0.starts = 0 }
            try Task.checkCancellation()
        }
        guard library.details(for: item)?.segments.isEmpty == false else { return }
        try await summarize(item, voices: voices)
    }

    /// Writes the transcript, with everyone's name in it as far as the app knows them.
    private func transcribe(_ item: LibraryItem) async throws -> RecordingVoices? {
        library.ensureLocal(item.audioURL)

        // 1. Who talks when, by the sound of their voice.
        let mixed = settings.languageID == AppSettings.mixedLanguageID
        if mixed, speechModels.state != .ready { throw ProcessingError.speechModelsMissing }
        var audio: SpeechAudio?
        var speech: [SpeechRange] = []
        var voices: RecordingVoices?
        if settings.recognizeVoices || mixed {
            status = Status(stage: "Finding the talking…", progress: nil)
            let loaded = try await SpeechAudio.load(item.audioURL)
            speech = try await VoiceAnalyzer.speech(in: loaded, detector: try Self.model("silero-vad-v6.2.0"))
            audio = loaded
            if settings.recognizeVoices {
                do {
                    voices = try await listen(to: loaded, speech: speech, saved: ListeningProgress.voices(for: item.id))
                } catch where !(error is CancellationError) {
                    voices = nil                        // a transcript without names beats none
                    notes[item.id] = "The app couldn't tell the voices apart this time. Open the transcript and tap Recognize voices to try again."
                }
            }
        }
        let turns = voices?.turns ?? []

        // 2. Transcribe (on device).
        status = Status(stage: "Transcribing…", progress: 0)
        var segments: [TranscriptSegment]
        let localeID: String
        if mixed, let audio {
            // The speech and language models don't fit in memory together.
            engine.unloadHFModel()
            segments = try await MixedTranscriber.transcribe(audio, speech: speech, turns: turns,
                                                             models: SpeechModelStore.folder,
                                                             saved: ListeningProgress.file(for: item.id)) { [weak self] p in
                self?.status = Status(stage: "Transcribing English and Bangla…", progress: p)
            }
            localeID = settings.languageID
        } else {
            let preferred = settings.languageID.isEmpty ? Locale.current : Locale(identifier: settings.languageID)
            let (lines, locale) = try await Transcriber.transcribe(item.audioURL, locale: preferred, turns: turns) { [weak self] p in
                self?.status = Status(stage: "Transcribing…", progress: p)
            }
            segments = lines
            localeID = locale.identifier
        }
        audio = nil
        if let voices {
            let label = Speakers.labeler(voices)
            for index in segments.indices { segments[index].speaker = label(segments[index]) ?? segments[index].speaker }
            segments = Analysis.mergeConsecutive(segments)
            try speakers.book.save(voices, for: item.id)
        }
        var details = library.details(for: item) ?? RecordingDetails()
        details.transcriptionLocale = localeID
        details.speakersGuessed = false
        details.segments = segments
        guard !segments.isEmpty else {
            if details.titleIsMine != true { details.title = "No speech" }
            details.processedAt = Date()
            try library.write("", to: item.transcriptURL)
            try library.writeDetails(details, for: item)
            library.refresh()
            return nil
        }
        // Save the transcript straight away, so it survives a later failure.
        try library.write(TranscriptText.format(segments), to: item.transcriptURL)
        try library.writeDetails(details, for: item)
        library.refresh()
        return voices
    }

    /// The summary, then the title, action items and mind map.
    private func summarize(_ item: LibraryItem, voices: RecordingVoices?) async throws {
        var details = library.details(for: item) ?? RecordingDetails()
        let transcript = TranscriptText.forModel(details.segments, engine.kind)
        status = Status(stage: "Summarizing with \(engine.engineDescription)…", progress: 0)
        let summary: String
        do {
            summary = try await Analysis.summarize(transcript, style: settings.summaryStyle, engine: engine) { [weak self] p in
                self?.status = Status(stage: "Summarizing with \(self?.engine.engineDescription ?? "")…", progress: p)
            }
        } catch AIError.leftScreen {
            throw AIError.leftScreen
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            library.refresh()
            throw ProcessingError.summaryFailed(error.localizedDescription)
        }
        status = Status(stage: "Finding action items…", progress: nil)
        if let insights = try await optional({ try await Analysis.insights(summary: summary, engine: self.engine) }) {
            if details.titleIsMine != true {
                details.title = insights.title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try? library.writeJSON(Analysis.entitiesJSON(insights), to: item.entitiesURL)
        }
        details.snippet = Analysis.snippet(from: summary)

        status = Status(stage: "Drawing the mind map…", progress: nil)
        if let map = try await optional({
            try await Analysis.mindMap(transcript: transcript, summary: summary, engine: self.engine)
        }) {
            try? library.saveMindMap(map, for: item)
        }

        details.engine = engine.engineDescription
        details.processedAt = Date()

        // Names, words and the title may have been corrected while this ran.
        if let edited = library.details(for: item) {
            details.segments = edited.segments
            details.completedActions = edited.completedActions
            if edited.titleIsMine == true {
                details.title = edited.title
                details.titleIsMine = true
            }
        }
        let document = "# \(item.timestamp) (\(Self.stamp()))\n\n\(summary)\n\n---\n\n## Full Transcript\n\n"
            + TranscriptText.format(details.segments)
        try library.write(document, to: item.summaryURL)
        try library.writeDetails(details, for: item)
        library.refresh()
        if let voices, let named = speakers.book.voices(in: item.id) {
            for (voice, label) in voices.labels {
                if let name = named.labels[voice], name != label { try library.renameSpeaker(label, to: name, in: item) }
            }
        }
    }

    /// Roughly how far along the current recording is, for the Live Activity.
    private func overall(_ status: Status) -> Double {
        let within = status.progress ?? 0
        return switch status.stage {
        case let stage where stage.hasPrefix("Recognizing"): 0.02 + 0.13 * within
        case let stage where stage.hasPrefix("Transcribing"): 0.15 + 0.6 * within
        case let stage where stage.hasPrefix("Summarizing"): 0.75 + 0.1 * within
        case let stage where stage.hasPrefix("Finding action"): 0.87
        case let stage where stage.hasPrefix("Drawing"): 0.92
        default: 0
        }
    }

    /// Nil if it fails, but leaving the screen isn't failing: that's done again later.
    private func optional<T>(_ work: () async throws -> T) async throws -> T? {
        do {
            return try await work()
        } catch AIError.leftScreen {
            throw AIError.leftScreen
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func model(_ name: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: "bin") else { throw SpeechEngineError.modelDidNotLoad }
        return url
    }

    /// - saved: where to keep the result, so that an interruption later on doesn't cost it.
    private func listen(to audio: SpeechAudio, speech: [SpeechRange], saved: URL? = nil) async throws -> RecordingVoices {
        let people = speakers.book.people
        if let saved, let data = try? Data(contentsOf: saved),
           var voices = try? JSONDecoder().decode(RecordingVoices.self, from: data) {
            voices.labels = VoiceMatcher.labels(voices, among: people)
            return voices
        }
        status = Status(stage: "Recognizing voices…", progress: 0)
        // Without the speaker model (no internet the first time, say), the
        // voiceprints alone still tell most people apart.
        var heard: [SpeakerTurn]?
        do {
            heard = try await SpeakerModel.turns(in: audio) { [weak self] p in
                self?.status = Status(stage: "Recognizing voices…", progress: 0.5 * p)
            }
        } catch where !(error is CancellationError) {
            Self.log.error("Speaker model: \(error)")
        }
        let windows = try await VoiceAnalyzer.windows(in: audio, speech: speech,
                                                      model: try Self.model("voiceprint-campplus")) { [weak self] p in
            self?.status = Status(stage: "Recognizing voices…", progress: 0.5 + 0.5 * p)
        }
        return await Task.detached { [heard] in
            var voices = RecordingVoices(windows: windows, heard: heard)
            voices.labels = VoiceMatcher.labels(voices, among: people)
            if let saved { ListeningProgress.write(voices, to: saved) }
            return voices
        }.value
    }

    /// Recognizes the voices in a recording that was transcribed before the
    /// app could do that, keeping its transcript and summary.
    func recognizeVoices(in item: LibraryItem) async {
        guard current == nil, queue.isEmpty else {
            errors[item.id] = "Wait for the other recordings to finish first."
            return
        }
        current = item.id
        errors[item.id] = nil
        let activity = BackgroundActivity("Recognizing voices in \(item.timestamp)")
        do {
            status = Status(stage: "Finding the talking…", progress: nil)
            library.ensureLocal(item.audioURL)
            let audio = try await SpeechAudio.load(item.audioURL)
            let speech = try await VoiceAnalyzer.speech(in: audio, detector: try Self.model("silero-vad-v6.2.0"))
            let voices = try await listen(to: audio, speech: speech)
            try speakers.apply(voices, to: item)
            try speakers.relearn(voices, in: item)
            finishedCount += 1
        } catch {
            errors[item.id] = error.localizedDescription
        }
        activity.end()
        current = nil
        status = nil
        carryOn()                                       // anything added in the meantime
    }

    /// Make (or remake) just the mind map of a processed recording.
    func makeMindMap(for item: LibraryItem) async {
        guard !mindMapping.contains(item.id) else { return }
        mindMapping.insert(item.id)
        defer { mindMapping.remove(item.id) }
        let transcript = library.details(for: item).map { TranscriptText.forModel($0.segments, engine.kind) } ?? ""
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
                    let instructions = instructions(for: question)
                    session = try await engine.whileAllowed { try await self.engine.session(instructions: instructions) }
                }
                guard let session else { return }
                let response = try await engine.whileAllowed(again: false) {
                    try await session.respond(to: question, options: GenerationOptions(temperature: 0.3))
                }
                messages.append(Message(role: .assistant, text: AIEngine.cleaned(response.content)))
                return
            } catch {
                // Most likely a full context window: start a fresh session once.
                if attempt == 1 { self.error = AIEngine.describe(error) }
            }
        }
    }

    private func instructions(for question: String) -> String {
        let transcript = library.details(for: item).map { TranscriptText.forModel($0.segments, engine.kind) } ?? ""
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
