import SwiftUI

/// Says who a speaker is: pick someone the app knows or type a name.
struct SpeakerSheet: View {
    struct Subject: Identifiable {
        let item: LibraryItem
        let speaker: String
        /// Set when opened from a line, which can then be corrected alone.
        var line: TranscriptSegment?
        var id: String { "\(item.id)#\(speaker)#\(line?.start ?? -1)" }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let subject: Subject
    let suggestion: Person?
    let onChange: () -> Void

    @State private var name = ""
    @State private var onlyThisLine = false
    @State private var saving = false
    @State private var clips = ClipPlayer()
    @FocusState private var typing: Bool

    private var isUnnamed: Bool { SpeakerName.isUnnamed(subject.speaker) }

    private var item: LibraryItem {
        model.library.items.first { $0.id == subject.item.id } ?? subject.item
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Avatar(name: subject.speaker, size: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(subject.speaker).font(.title3.bold())
                            if let time = item.speakers.first(where: { $0.name == subject.speaker }) {
                                Text("Talks for \(time.seconds.spokenLength) here")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let clip {
                            Button {
                                clips.toggle("clip", item.audioURL, from: clip.start, to: clip.end)
                            } label: {
                                Image(systemName: clips.playing == nil ? "play.fill" : "stop.fill")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Hear this voice")
                        }
                    }
                    if subject.line != nil {
                        Picker("Change", selection: $onlyThisLine) {
                            Text("Every line").tag(false)
                            Text("Only this line").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if let suggestion, !onlyThisLine {
                    Section {
                        Button { save(suggestion.name) } label: {
                            Label("Sounds like \(suggestion.name). Is it?", systemImage: "person.fill.questionmark")
                        }
                    }
                }

                Section {
                    HStack {
                        TextField("Name", text: $name)
                            .textContentType(.name)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .focused($typing)
                            .onSubmit { save(name) }
                        if saving { ProgressView() }
                    }
                } header: {
                    Text(isUnnamed ? "Who is this?" : "Someone else?")
                } footer: {
                    if onlyThisLine {
                        Text("Only this line moves. The app doesn't learn a voice from a single line.")
                    } else if model.voices.voices(in: item.id) == nil {
                        Text("This only changes the name in this transcript. To have the app remember the voice, tap Recognize voices in the transcript first.")
                    } else {
                        Text("The app remembers this voice, on this iPhone only, and names it in your other recordings.")
                    }
                }

                if !choices.isEmpty {
                    Section("Pick someone") {
                        ForEach(choices, id: \.self) { choice in
                            Button { save(choice) } label: {
                                HStack(spacing: 12) {
                                    Avatar(name: choice)
                                    Text(choice).foregroundStyle(.primary)
                                    Spacer()
                                    if item.speakers.contains(where: { $0.name == choice }) {
                                        Text("In this recording").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if !isUnnamed && !onlyThisLine {
                    Section {
                        Button("This isn't \(subject.speaker)", role: .destructive) {
                            perform { try model.speakers.unname(subject.speaker, in: item) }
                        }
                    } footer: {
                        Text("Takes the name off in this recording, and forgets how they sounded in it.")
                    }
                }
            }
            .disabled(saving)
            .navigationTitle(isUnnamed ? "Name this speaker" : "Change speaker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(name) }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
            .onAppear { typing = isUnnamed && choices.isEmpty }
            .onDisappear { clips.stop() }
        }
        .presentationDetents([.medium, .large])
    }

    /// People the app knows, then the other speakers in this recording.
    private var choices: [String] {
        let known = model.voices.people.map(\.name)
        let here = item.speakers.map(\.name).filter { !known.contains($0) }
        return (known + here).filter { $0 != subject.speaker }
    }

    /// The line itself, or this speaker's longest one.
    private var clip: (start: Double, end: Double)? {
        let line = subject.line ?? model.library.details(for: item)?.segments
            .filter { $0.speaker == subject.speaker }
            .max { $0.end - $0.start < $1.end - $1.start }
        return line.map { ($0.start, min($0.end, $0.start + 8)) }
    }

    private func save(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !saving else { return }
        if onlyThisLine, let line = subject.line {
            perform { try model.speakers.give(line, to: model.voices.person(named: name)?.name ?? name, in: item) }
        } else {
            saving = true
            Task {
                await model.name(subject.speaker, as: name, in: item)
                onChange()
                dismiss()
            }
        }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
            onChange()
            dismiss()
        } catch {
            model.show("Couldn't change the speaker: \(error.localizedDescription)", error: true)
        }
    }
}
