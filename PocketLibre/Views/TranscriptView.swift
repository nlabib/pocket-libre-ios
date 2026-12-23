import SwiftUI

/// The transcript as a conversation: who said what, tap a line to hear it.
struct TranscriptView: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    let details: RecordingDetails
    let player: AudioPlayer
    /// People unnamed speakers might be.
    let suggestions: [String: Person]
    let onSpeaker: (SpeakerSheet.Subject) -> Void
    let onChange: () -> Void

    @State private var query = ""
    @State private var editing: TranscriptSegment?
    @State private var dismissed: Set<String> = []

    var body: some View {
        let segments = details.segments
        let colors = Palette.colors(for: item.speakers.map(\.name))
        let shown = query.isEmpty ? segments : segments.filter {
            $0.text.localizedCaseInsensitiveContains(query) || $0.speaker.localizedCaseInsensitiveContains(query)
        }
        let first = Set(zip(shown, [nil] + shown.map(Optional.some)).filter { $0.speaker != $1?.speaker }.map(\.0.id))

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if query.isEmpty {
                        header(colors: colors).padding(.bottom, 8)
                    }
                    findField(count: shown.count).padding(.bottom, 8)
                    ForEach(shown) { segment in
                        TranscriptRow(segment: segment,
                                      color: colors[segment.speaker] ?? .secondary,
                                      showsSpeaker: first.contains(segment.id),
                                      active: player.isActive(segment),
                                      onSeek: { player.play(from: segment.start) },
                                      onSpeaker: { onSpeaker(.init(item: item, speaker: segment.speaker, line: segment)) },
                                      onEdit: { editing = segment })
                            .id(segment.id)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: player.activeSegmentStart(in: segments)) { _, start in
                guard let start, player.isPlaying, query.isEmpty else { return }
                withAnimation { proxy.scrollTo(start, anchor: .center) }
            }
        }
        .sheet(item: $editing) { segment in
            LineEditor(segment: segment) { text in
                do {
                    try model.library.editLine(segment, text: text, in: item)
                    onChange()
                } catch {
                    model.show("Couldn't save the line: \(error.localizedDescription)", error: true)
                }
            }
        }
    }

    // MARK: - Speakers

    @ViewBuilder private func header(colors: [String: Color]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.voices.hasVoices(in: item.id) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(details.speakersGuessed ? "These speakers were guessed from the words. The app can now tell people apart by voice."
                         : "The app can tell who's speaking by voice.")
                        .font(.subheadline)
                    Button("Recognize voices", systemImage: "person.wave.2") {
                        Task {
                            await model.processor.recognizeVoices(in: item)
                            onChange()
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(model.processor.current != nil)
                }
                .card()
            }
            if item.speakers.count > 1 || item.speakers.first?.name != "Speaker" {
                TalkBar(speakers: item.speakers, colors: colors)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(item.speakers) { speaker in
                            Button { onSpeaker(.init(item: item, speaker: speaker.name)) } label: {
                                HStack(spacing: 8) {
                                    Avatar(name: speaker.name, color: colors[speaker.name], size: 30)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(speaker.name).font(.subheadline.weight(.semibold))
                                        Text(speaker.seconds.spokenLength).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    if SpeakerName.isUnnamed(speaker.name) {
                                        Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.leading, 6)
                                .padding(.trailing, 14)
                                .padding(.vertical, 6)
                                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Names this speaker")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            ForEach(suggestions.keys.sorted().filter { !dismissed.contains($0) }, id: \.self) { label in
                if let person = suggestions[label] {
                    HStack(spacing: 10) {
                        Avatar(name: person.name, size: 30)
                        Text("Is \(label) \(person.name)?").font(.subheadline)
                        Spacer()
                        Button("No") { withAnimation { _ = dismissed.insert(label) } }.buttonStyle(.glass)
                        Button("Yes") {
                            Task {
                                await model.name(label, as: person.name, in: item)
                                onChange()
                            }
                        }
                        .buttonStyle(.glassProminent)
                    }
                    .card()
                }
            }
        }
    }

    private func findField(count: Int) -> some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in transcript", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }
}

/// How the talking was shared, at a glance.
private struct TalkBar: View {
    let speakers: [SpeakerTime]
    let colors: [String: Color]

    var body: some View {
        let total = max(speakers.reduce(0) { $0 + $1.seconds }, 1)
        GeometryReader { space in
            HStack(spacing: 2) {
                ForEach(speakers) { speaker in
                    Capsule()
                        .fill(colors[speaker.name] ?? .secondary)
                        .frame(width: max(4, (space.size.width - 2 * Double(speakers.count)) * speaker.seconds / total))
                }
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel(speakers.map { "\($0.name) \(Int($0.seconds / total * 100)) percent" }.joined(separator: ", "))
    }
}

private struct TranscriptRow: View {
    let segment: TranscriptSegment
    let color: Color
    let showsSpeaker: Bool
    let active: Bool
    let onSeek: () -> Void
    let onSpeaker: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onSpeaker) { Avatar(name: segment.speaker, color: color, size: 34) }
                .buttonStyle(.plain)
                .opacity(showsSpeaker ? 1 : 0)
                .disabled(!showsSpeaker)
                .accessibilityHidden(!showsSpeaker)
                .accessibilityLabel("Change speaker, \(segment.speaker)")
                .frame(height: showsSpeaker ? 34 : 1, alignment: .top)
            VStack(alignment: .leading, spacing: 3) {
                if showsSpeaker {
                    HStack(spacing: 8) {
                        Button(action: onSpeaker) {
                            Text(segment.speaker).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                        }
                        .buttonStyle(.plain)
                        Text(TranscriptText.time(segment.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(segment.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, showsSpeaker ? 10 : 4)
        .padding(.bottom, 6)
        .background(active ? color.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSeek)
        .contextMenu {
            Button("Play from here", systemImage: "play", action: onSeek)
            Button("Change speaker", systemImage: "person.crop.circle", action: onSpeaker)
            Button("Edit words", systemImage: "pencil", action: onEdit)
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = segment.text }
            if let original = segment.original {
                Button("Copy in Bangla script", systemImage: "character.book.closed") {
                    UIPasteboard.general.string = original
                }
            }
        }
        .accessibilityAction(named: "Play from here", onSeek)
        .animation(.easeInOut(duration: 0.2), value: active)
    }
}

private struct LineEditor: View {
    @Environment(\.dismiss) private var dismiss
    let segment: TranscriptSegment
    let onSave: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .padding(.horizontal)
                .navigationTitle("\(segment.speaker), \(TranscriptText.time(segment.start))")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            onSave(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            text = segment.text
            focused = true
        }
    }
}
