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
    @State private var suggestions: [String: Person] = [:]
    @State private var chat: RecordingChat?
    @State private var naming: SpeakerSheet.Subject?
    @State private var confirmDelete = false
    @State private var renaming = false
    @State private var title = ""
    @State private var loaded = false
    @Environment(\.dismiss) private var dismiss

    /// The current copy of the item (title and flags change as it's processed).
    private var current: LibraryItem {
        model.library.items.first { $0.id == item.id } ?? item
    }

    private var isPending: Bool { model.processor.isPending(item.id) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if isPending || model.processor.errors[item.id] != nil, current.hasTranscript { progress }

            Group {
                switch pane {
                case .summary: summaryPane
                case .transcript: transcriptPane
                case .mindMap: MindMapPane(item: current) { player.play(from: $0) }
                case .ask: askPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pane != .ask, player.duration > 0 { PlayerBar(player: player) }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(current.displayTitle)
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { menu } }
        .confirmationDialog("Delete this recording and its transcript from this iPhone?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete from iPhone", role: .destructive) {
                player.stop()
                model.delete(current)
                dismiss()
            }
        } message: {
            Text("The copy on the Pocket, if it's still there, isn't touched.")
        }
        .alert("Rename recording", isPresented: $renaming) {
            TextField("Title", text: $title)
            Button("Rename") {
                let new = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !new.isEmpty { try? model.library.rename(current, to: new) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $naming) { subject in
            SpeakerSheet(subject: subject, suggestion: suggestions[subject.speaker], onChange: reload)
        }
        .task {
            guard !loaded else { return }
            loaded = true
            model.library.ensureLocal(item.audioURL)
            player.load(item.audioURL)
            reload()
            if let initialSeek {
                pane = .transcript
                player.seek(to: initialSeek)
            } else if summary == nil && details?.segments.isEmpty == false {
                pane = .transcript
            }
            chat = RecordingChat(item: item, library: model.library, engine: model.engine)
        }
        .onChange(of: current) { _, _ in reload() }
        .onDisappear { player.pause() }
    }

    private func reload() {
        details = model.library.details(for: item)
        player.segments = details?.segments ?? []
        summary = model.library.text(at: item.summaryURL).map(Processor.summaryBody)
        actions = model.library.actionItems(for: item)
        suggestions = model.speakers.suggestions(for: current)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let start = current.startDate { parts.append(start.formatted(date: .abbreviated, time: .shortened)) }
        if player.duration > 0 { parts.append(player.duration.spokenLength) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Menu

    private var menu: some View {
        Menu {
            Button("Rename", systemImage: "pencil") {
                title = current.displayTitle
                renaming = true
            }
            if model.voices.hasVoices(in: item.id) {
                Menu("How many people?", systemImage: "person.2") {
                    Button("Let the app decide") { regroup(nil) }
                    Button("Listen again") {
                        Task {
                            await model.processor.recognizeVoices(in: current)
                            pane = .transcript
                            reload()
                        }
                    }
                    .disabled(model.processor.current != nil)
                    ForEach(1...6, id: \.self) { count in
                        Button(count == 1 ? "Just one" : "\(count) people") { regroup(count) }
                    }
                }
            }
            Button(current.hasTranscript ? "Process again" : "Transcribe and summarize", systemImage: "sparkles") {
                model.processor.enqueue(current)
            }
            .disabled(isPending)
            Section {
                if let summary, !summary.isEmpty {
                    ShareLink(item: "\(current.displayTitle)\n\n\(summary)") { Label("Share summary", systemImage: "text.quote") }
                }
                ShareLink(items: shareURLs) { Label("Share files", systemImage: "square.and.arrow.up") }
            }
            Button("Delete from iPhone…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                .disabled(isPending)
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    private func regroup(_ people: Int?) {
        Task {
            do {
                try await model.speakers.regroup(current, people: people)
                pane = .transcript
                reload()
            } catch {
                model.show("Couldn't sort the voices: \(error.localizedDescription)", error: true)
            }
        }
    }

    private var shareURLs: [URL] {
        [current.audioURL, current.transcriptURL, current.summaryURL]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Panes

    /// Shown above results that already exist while the recording is worked on again.
    @ViewBuilder private var progress: some View {
        Group {
            if model.processor.current == item.id, let status = model.processor.status {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.stage)
                    ProgressView(value: status.progress ?? 0).opacity(status.progress == nil ? 0.3 : 1)
                }
            } else if isPending {
                Label("Waiting for its turn", systemImage: "hourglass")
            } else if let error = model.processor.errors[item.id] {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var summaryPane: some View {
        if let summary, !summary.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !actions.isEmpty {
                        ActionChecklist(actions: actions, completed: Set(details?.completedActions ?? [])) { action, done in
                            model.library.setAction(action, done: done, for: current)
                            reload()
                        }
                    }
                    MarkdownText(summary)
                        .textSelection(.enabled)
                        .card()
                    if let engine = details?.engine {
                        Label("Made on this iPhone with \(engine). Nothing was uploaded.", systemImage: "lock.iphone")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        } else {
            placeholder
        }
    }

    @ViewBuilder private var transcriptPane: some View {
        if let details, !details.segments.isEmpty {
            TranscriptView(item: current, details: details, player: player, suggestions: suggestions,
                           onSpeaker: { naming = $0 }, onChange: reload)
        } else if let text = model.library.text(at: item.transcriptURL), !text.isEmpty {
            ScrollView { Text(text).padding().textSelection(.enabled) }
        } else {
            placeholder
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

    @ViewBuilder private var placeholder: some View {
        if isPending {
            VStack(spacing: 12) {
                if model.processor.current == item.id, let status = model.processor.status {
                    Text(status.stage)
                    if let p = status.progress { ProgressView(value: p).padding(.horizontal, 40) } else { ProgressView() }
                } else {
                    ProgressView()
                    Text("Waiting to be processed…")
                }
            }
        } else if let error = model.processor.errors[item.id] {
            ContentUnavailableView {
                Label("Couldn't finish", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { model.processor.enqueue(current) }
            }
        } else if details?.processedAt != nil, details?.segments.isEmpty == true {
            ContentUnavailableView("No speech found", systemImage: "waveform.slash",
                                   description: Text("If someone does talk in it, check the transcription language in Settings and process it again."))
        } else {
            ContentUnavailableView {
                Label("Not processed yet", systemImage: "sparkles")
            } description: {
                Text("Transcribe, recognize voices, summarize and draw a mind map, all on this iPhone.")
            } actions: {
                Button("Transcribe and summarize") { model.processor.enqueue(current) }
                    .buttonStyle(.glassProminent)
            }
        }
    }
}
