import AVFoundation
import Observation
import SwiftUI

struct RecordingDetailView: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    let initialSeek: Double?

    enum Pane: String, CaseIterable, Identifiable {
        case summary = "Summary", transcript = "Transcript", mindMap = "Mind Map", ask = "Ask"
        var id: String { rawValue }
    }

    @State private var pane: Pane = .summary
    @State private var player = AudioPlayer()
    @State private var details: RecordingDetails?
    @State private var summary: String?
    @State private var actions: [ActionEntry] = []
    @State private var chat: RecordingChat?
    @State private var confirmDelete = false
    @State private var transcriptQuery = ""
    @State private var renaming: String?
    @State private var newSpeakerName = ""
    @Environment(\.dismiss) private var dismiss

    /// The current copy of the item (title and flags change as it's processed).
    private var current: LibraryItem {
        model.library.items.first { $0.id == item.id } ?? item
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal)
                .padding(.top, 4)
            PlayerBar(player: player)
                .padding(.horizontal)
                .padding(.vertical, 8)
            Picker("View", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)

            Group {
                switch pane {
                case .summary: summaryPane
                case .transcript: transcriptPane
                case .mindMap:
                    MindMapPane(item: current) { seconds in
                        player.seek(to: seconds)
                        player.play()
                    }
                case .ask: askPane
                }
            }
            .frame(maxHeight: .infinity)
        }
        .navigationTitle(current.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        model.processor.enqueue(current)
                    } label: {
                        Label(current.hasTranscript ? "Process again" : "Transcribe and summarize",
                              systemImage: "sparkles")
                    }
                    .disabled(model.processor.isPending(item.id))
                    if let summary, !summary.isEmpty {
                        ShareLink(item: "\(current.displayTitle)\n\n\(summary)") {
                            Label("Share summary", systemImage: "text.quote")
                        }
                    }
                    ShareLink(items: shareURLs) {
                        Label("Share files", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label("Delete from iPhone…", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Delete this recording and its transcript from this iPhone?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete from iPhone", role: .destructive) {
                player.stop()
                try? model.library.deleteLocal(current)
                dismiss()
            }
        } message: {
            Text("The copy on the Pocket, if it's still there, isn't touched.")
        }
        .alert("Rename speaker", isPresented: Binding(get: { renaming != nil },
                                                      set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newSpeakerName)
            Button("Rename") {
                if let old = renaming {
                    try? model.library.renameSpeaker(old, to: newSpeakerName, in: current)
                    reload()
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Every line by \(renaming ?? "") gets the new name.")
        }
        .task {
            model.library.ensureLocal(item.audioURL)
            player.load(item.audioURL)
            reload()
            if let initialSeek {
                pane = .transcript
                player.seek(to: initialSeek)
            } else if summary == nil && details?.segments.isEmpty == false {
                pane = .transcript
            }
            if chat == nil {
                chat = RecordingChat(item: item, library: model.library, engine: model.engine)
            }
        }
        .onChange(of: current) { _, _ in reload() }
        .onDisappear { player.pause() }
    }

    private func reload() {
        details = model.library.details(for: item)
        summary = model.library.text(at: item.summaryURL).map(Processor.summaryBody)
        actions = model.library.actionItems(for: item)
    }

    private var shareURLs: [URL] {
        [current.audioURL, current.transcriptURL, current.summaryURL]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private var speakers: [String] {
        var seen: [String] = []
        for segment in details?.segments ?? [] where !seen.contains(segment.speaker) {
            seen.append(segment.speaker)
        }
        return seen
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(current.displayTitle)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 10) {
                    if let start = current.startDate {
                        Label(start.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                    }
                    if player.duration > 0 {
                        Label(Duration.seconds(Int(player.duration))
                                .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow)),
                              systemImage: "clock")
                    }
                    if speakers.count > 1 {
                        Label("\(speakers.count)", systemImage: "person.2")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
            if model.processor.isPending(item.id) {
                ProgressView()
            }
        }
    }

    // MARK: - Panes

    @ViewBuilder private var summaryPane: some View {
        if let summary, !summary.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !actions.isEmpty {
                        ActionChecklist(actions: actions,
                                        completed: Set(details?.completedActions ?? [])) { action, done in
                            model.library.setAction(action, done: done, for: current)
                            reload()
                        }
                    }
                    MarkdownText(summary)
                        .textSelection(.enabled)
                    if let engine = details?.engine {
                        Label("Made on this iPhone with \(engine). Nothing was uploaded.", systemImage: "lock.iphone")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
        } else {
            processingPlaceholder
        }
    }

    @ViewBuilder private var transcriptPane: some View {
        if let segments = details?.segments, !segments.isEmpty {
            let shown = transcriptQuery.isEmpty ? segments : segments.filter {
                $0.text.localizedCaseInsensitiveContains(transcriptQuery)
                    || $0.speaker.localizedCaseInsensitiveContains(transcriptQuery)
            }
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find in transcript", text: $transcriptQuery)
                        .textInputAutocapitalization(.never)
                    if !transcriptQuery.isEmpty {
                        Text("\(shown.count)").font(.caption).foregroundStyle(.secondary)
                        Button { transcriptQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.bottom, 4)

                ScrollViewReader { proxy in
                    List {
                        if details?.speakersGuessed == true && transcriptQuery.isEmpty {
                            Text("Speaker names are guessed from the words alone. Tap a name to rename that speaker.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(shown) { segment in
                            TranscriptRow(segment: segment,
                                          active: player.isActive(segment),
                                          onSeek: {
                                              player.seek(to: segment.start)
                                              player.play()
                                          },
                                          onRename: {
                                              newSpeakerName = segment.speaker
                                              renaming = segment.speaker
                                          })
                                .id(segment.id)
                        }
                    }
                    .listStyle(.plain)
                    .onChange(of: player.activeSegmentStart(in: segments)) { _, start in
                        guard let start, player.isPlaying, transcriptQuery.isEmpty else { return }
                        withAnimation { proxy.scrollTo(start, anchor: .center) }
                    }
                }
            }
        } else if let text = model.library.text(at: item.transcriptURL), !text.isEmpty {
            ScrollView { Text(text).padding().textSelection(.enabled) }
        } else {
            processingPlaceholder
        }
    }

    @ViewBuilder private var askPane: some View {
        if current.hasTranscript, let chat {
            ChatView(chat: chat)
        } else {
            ContentUnavailableView("Nothing to ask about yet", systemImage: "bubble.left.and.text.bubble.right",
                                   description: Text("Transcribe the recording first."))
        }
    }

    @ViewBuilder private var processingPlaceholder: some View {
        if model.processor.isPending(item.id) {
            VStack(spacing: 12) {
                if model.processor.current == item.id, let status = model.processor.status {
                    Text(status.stage)
                    if let p = status.progress { ProgressView(value: p).padding(.horizontal, 40) } else { ProgressView() }
                } else {
                    ProgressView()
                    Text("Waiting to be processed…")
                }
            }
            .frame(maxHeight: .infinity)
        } else if let error = model.processor.errors[item.id] {
            ContentUnavailableView {
                Label("Couldn't finish", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { model.processor.enqueue(current) }
            }
        } else {
            ContentUnavailableView {
                Label("Not processed yet", systemImage: "sparkles")
            } description: {
                Text("Transcribe, find speakers, summarize and draw a mind map, all on this iPhone.")
            } actions: {
                Button("Transcribe and summarize") { model.processor.enqueue(current) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct ActionChecklist: View {
    let actions: [ActionEntry]
    let completed: Set<String>
    let toggle: (ActionEntry, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Action items", systemImage: "checklist")
                .font(.headline)
            ForEach(actions) { action in
                let done = completed.contains(action.task)
                Button {
                    toggle(action, !done)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? Color.green : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.task)
                                .strikethrough(done)
                                .foregroundStyle(done ? .secondary : .primary)
                            let meta = [action.owner, action.deadline ?? ""].filter { !$0.isEmpty }
                            if !meta.isEmpty {
                                Text(meta.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: done)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct TranscriptRow: View {
    let segment: TranscriptSegment
    let active: Bool
    let onSeek: () -> Void
    let onRename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: onRename) {
                    Text(segment.speaker)
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.color(for: segment.speaker).opacity(0.2), in: Capsule())
                        .foregroundStyle(Palette.color(for: segment.speaker))
                }
                .buttonStyle(.borderless)
                Text(TranscriptText.time(segment.start))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(segment.text)
                .foregroundStyle(active ? Color.accentColor : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSeek)
                .contextMenu {
                    Button { UIPasteboard.general.string = segment.text } label: { Label("Copy", systemImage: "doc.on.doc") }
                    if let original = segment.original {
                        Button { UIPasteboard.general.string = original } label: {
                            Label("Copy in Bangla script", systemImage: "character.book.closed")
                        }
                    }
                }
        }
        .padding(.vertical, 3)
        .listRowBackground(active ? Color.accentColor.opacity(0.08) : Color.clear)
    }
}

// MARK: - Chat

private struct ChatView: View {
    let chat: RecordingChat
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if chat.messages.isEmpty {
                            Text("Ask anything about this recording: “What did we decide about the budget?”, “Who owns the follow-up?”")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding()
                        }
                        ForEach(chat.messages) { message in
                            HStack {
                                if message.role == .user { Spacer(minLength: 40) }
                                MarkdownText(message.text)
                                    .padding(10)
                                    .background(message.role == .user ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground),
                                                in: RoundedRectangle(cornerRadius: 12))
                                    .textSelection(.enabled)
                                if message.role == .assistant { Spacer(minLength: 40) }
                            }
                            .id(message.id)
                        }
                        if chat.thinking {
                            ProgressView().padding(.horizontal)
                        }
                        if let error = chat.error {
                            Text(error).font(.footnote).foregroundStyle(.orange).padding(.horizontal)
                        }
                    }
                    .padding()
                }
                .onChange(of: chat.messages.count) { _, _ in
                    if let last = chat.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            HStack {
                TextField("Ask about this recording", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || chat.thinking)
            }
            .padding()
        }
    }

    private func send() {
        let question = draft
        draft = ""
        Task { await chat.ask(question) }
    }
}

// MARK: - Audio

@MainActor
@Observable
final class AudioPlayer {
    private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?

    func load(_ url: URL) {
        guard player == nil else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.enableRate = true
        player?.prepareToPlay()
        duration = player?.duration ?? 0
    }

    func play() {
        guard let player else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        timer?.invalidate()
        tick()
    }

    func stop() {
        pause()
        player = nil
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to seconds: Double) {
        guard let player else { return }
        player.currentTime = max(0, min(seconds, player.duration))
        currentTime = player.currentTime
    }

    func skip(_ delta: Double) { seek(to: currentTime + delta) }

    var rate: Float {
        get { player?.rate ?? 1 }
        set { player?.rate = newValue }
    }

    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime
        if !player.isPlaying && isPlaying {
            isPlaying = false
            timer?.invalidate()
        }
    }

    func activeSegmentStart(in segments: [TranscriptSegment]) -> Double? {
        segments.last { $0.start <= currentTime + 0.1 }?.start
    }

    func isActive(_ segment: TranscriptSegment) -> Bool {
        isPlaying || currentTime > 0 ? (segment.start <= currentTime && currentTime < segment.end) : false
    }
}

private struct PlayerBar: View {
    let player: AudioPlayer
    @State private var scrubbing: Double?
    @State private var rateIndex = 0
    private let rates: [Float] = [1, 1.25, 1.5, 2]

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { scrubbing ?? player.currentTime },
                                  set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 1)) { editing in
                if !editing, let value = scrubbing {
                    player.seek(to: value)
                    scrubbing = nil
                }
            }
            HStack {
                Text(TranscriptText.time(scrubbing ?? player.currentTime))
                Spacer()
                Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 40))
                }
                Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                Spacer()
                Button {
                    rateIndex = (rateIndex + 1) % rates.count
                    player.rate = rates[rateIndex]
                } label: {
                    Text(rates[rateIndex] == 1 ? "1×" : String(format: "%g×", rates[rateIndex]))
                        .font(.caption.bold())
                        .frame(width: 44)
                }
                Text(TranscriptText.time(player.duration))
            }
            .font(.caption.monospacedDigit())
            .buttonStyle(.borderless)
        }
    }
}

// MARK: - Markdown

/// Renders the summaries' Markdown: headings, bullets and inline styling.
struct MarkdownText: View {
    let source: String
    init(_ source: String) { self.source = source }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(source.components(separatedBy: "\n").enumerated()), id: \.offset) { _, rawLine in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("### ") {
                    inline(String(line.dropFirst(4))).font(.subheadline.bold()).padding(.top, 4)
                } else if line.hasPrefix("## ") {
                    inline(String(line.dropFirst(3))).font(.headline).padding(.top, 8)
                } else if line.hasPrefix("# ") {
                    inline(String(line.dropFirst(2))).font(.title3.bold()).padding(.top, 8)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        inline(String(line.dropFirst(2)))
                    }
                } else if !line.isEmpty {
                    inline(line)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> Text {
        if let attributed = try? AttributedString(markdown: text,
                                                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(text)
    }
}
