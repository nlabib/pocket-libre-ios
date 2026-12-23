import PhotosUI
import SwiftUI

/// The gallery of voices: everyone the app can recognize.
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    @State private var clips = ClipPlayer()
    @State private var naming: SpeakerSheet.Subject?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.voices.people.isEmpty {
                        ContentUnavailableView {
                            Label("No voices yet", systemImage: "person.wave.2")
                        } description: {
                            Text("Name a speaker in any recording. The app remembers the voice and names that person in your other recordings, too.")
                        }
                        .padding(.top, unnamed.isEmpty ? 80 : 20)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                            ForEach(model.voices.people) { person in
                                NavigationLink(value: person.id) { PersonCard(person: person, clips: clips) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }

                    if !unnamed.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Who are they?").font(.title3.bold())
                            ForEach(unnamed) { subject in
                                UnnamedRow(subject: subject, clips: clips) { naming = subject }
                            }
                        }
                    }

                    Label("Voices are saved only on this iPhone and left out of iCloud backups. Ask people before you save theirs.",
                          systemImage: "lock.iphone")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("People")
            .navigationDestination(for: UUID.self) { PersonView(id: $0) }
            .navigationDestination(for: LibraryRoute.self) { RecordingDetailView(item: $0.item, initialSeek: $0.seek) }
            .sheet(item: $naming) { subject in
                SpeakerSheet(subject: subject,
                             suggestion: model.speakers.suggestions(for: subject.item)[subject.speaker]) {}
            }
            .onDisappear { clips.stop() }
        }
    }

    /// Speakers in recent recordings that nobody has named, if they said enough to matter.
    private var unnamed: [SpeakerSheet.Subject] {
        model.library.items.prefix(20).flatMap { item in
            item.speakers
                .filter { SpeakerName.isUnnamed($0.name) && $0.name != "Speaker" && $0.seconds >= 15 }
                .map { SpeakerSheet.Subject(item: item, speaker: $0.name) }
        }
        .prefix(8).map { $0 }
    }
}

private struct PersonCard: View {
    @Environment(AppModel.self) private var model
    let person: Person
    let clips: ClipPlayer

    var body: some View {
        let recordings = model.speakers.recordings(with: person.name)
        let seconds = recordings.flatMap(\.speakers).filter { $0.name == person.name }.reduce(0) { $0 + $1.seconds }
        VStack(spacing: 10) {
            Avatar(name: person.name, size: 76)
                .overlay(alignment: .bottomTrailing) {
                    if let sample = person.samples.last,
                       let item = model.library.items.first(where: { $0.id == sample.recording }) {
                        Button {
                            clips.toggle(person.id.uuidString, item.audioURL, from: sample.clipStart, to: sample.clipEnd)
                        } label: {
                            Image(systemName: clips.playing == person.id.uuidString ? "stop.fill" : "play.fill")
                                .font(.caption)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .offset(x: 8, y: 4)
                        .accessibilityLabel("Hear \(person.name)")
                    }
                }
            VStack(spacing: 2) {
                Text(person.name).font(.headline).lineLimit(1)
                Text("^[\(recordings.count) recording](inflect: true)")
                    .font(.caption).foregroundStyle(.secondary)
                if seconds > 0 {
                    Text("\(seconds.spokenLength) of talking").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
        .contentShape(RoundedRectangle(cornerRadius: 24))
    }
}

private struct UnnamedRow: View {
    @Environment(AppModel.self) private var model
    let subject: SpeakerSheet.Subject
    let clips: ClipPlayer
    let onName: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                Avatar(name: subject.speaker, size: 44)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: clips.playing == subject.id ? "stop.circle.fill" : "play.circle.fill")
                            .foregroundStyle(Color.accentColor, Color(.systemBackground))
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hear \(subject.speaker)")
            VStack(alignment: .leading, spacing: 2) {
                Text(subject.speaker).font(.body.weight(.medium))
                Text(subject.item.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Name", action: onName).buttonStyle(.glass)
        }
        .card()
    }

    private func play() {
        guard let line = model.library.details(for: subject.item)?.segments
            .filter({ $0.speaker == subject.speaker })
            .max(by: { $0.end - $0.start < $1.end - $1.start }) else { return }
        clips.toggle(subject.id, subject.item.audioURL, from: line.start, to: min(line.end, line.start + 8))
    }
}

/// One person: their photo, name, voice samples and recordings.
struct PersonView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID

    @State private var name = ""
    @State private var photo: PhotosPickerItem?
    @State private var clips = ClipPlayer()
    @State private var confirmForget = false
    @State private var mergeInto: Person?

    private var person: Person? { model.voices.people.first { $0.id == id } }

    var body: some View {
        if let person {
            List {
                Section {
                    VStack(spacing: 12) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            Avatar(name: person.name, size: 110)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "camera.fill")
                                        .font(.footnote)
                                        .padding(8)
                                        .glassEffect(.regular, in: Circle())
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Choose a photo")
                        TextField("Name", text: $name)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .onSubmit { rename(person) }
                        if model.voices.photo(of: person.id) != nil {
                            Button("Remove photo") { model.voices.setPhoto(nil, of: person.id) }
                                .font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section {
                    if person.samples.isEmpty {
                        Text("The app doesn't know this voice yet. Name \(person.name) in a recording to teach it.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(person.samples, id: \.recording) { sample in
                        SampleRow(sample: sample, clips: clips)
                            .swipeActions {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    attempt { try model.voices.removeSample(of: sample.recording, from: person.id) }
                                }
                            }
                    }
                } header: {
                    Text("What they sound like")
                } footer: {
                    Text("Naming \(person.name) in more recordings, from different rooms, makes the app surer. Remove a sample if it's someone else.")
                }

                Section("Recordings") {
                    let recordings = model.speakers.recordings(with: person.name)
                    if recordings.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(recordings) { item in
                        NavigationLink(value: LibraryRoute(item: item, seek: nil)) { LibraryRow(item: item) }
                    }
                }

                Section {
                    Button("Forget this voice", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Deletes the voice and photo. Transcripts keep the name.")
                }
            }
            .navigationTitle(person.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { name = person.name }
            .onDisappear { clips.stop() }
            .onChange(of: photo) { _, picked in
                Task { await use(picked, for: person) }
            }
            .confirmationDialog("Forget \(person.name)'s voice?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) {
                    dismiss()
                    attempt { try model.voices.forget(person.id) }
                }
            }
            .alert("Same person?", isPresented: Binding(get: { mergeInto != nil }, set: { if !$0 { mergeInto = nil } }),
                   presenting: mergeInto) { other in
                Button("Combine") {
                    dismiss()
                    attempt { try model.speakers.rename(person, to: other.name) }
                }
                Button("Cancel", role: .cancel) { name = person.name }
            } message: { other in
                Text("You already have \(other.name). Combining puts both voices and all their recordings under one person.")
            }
        } else {
            ContentUnavailableView("This voice was removed", systemImage: "person.slash")
        }
    }

    private func rename(_ person: Person) {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, !SpeakerName.isUnnamed(new) else { name = person.name; return }
        if let other = model.voices.person(named: new), other.id != person.id {
            mergeInto = other
        } else {
            attempt { try model.speakers.rename(person, to: new) }
        }
    }

    private func use(_ picked: PhotosPickerItem?, for person: Person) async {
        guard let picked else { return }
        guard let data = try? await picked.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            model.show("Couldn't open that photo.", error: true)
            return
        }
        // Small and square is all an avatar needs.
        let side: CGFloat = 400, scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        model.voices.setPhoto(small, of: person.id)
        photo = nil
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change() } catch { model.show("Couldn't save that: \(error.localizedDescription)", error: true) }
    }
}

private struct SampleRow: View {
    @Environment(AppModel.self) private var model
    let sample: Person.Sample
    let clips: ClipPlayer

    var body: some View {
        let item = model.library.items.first { $0.id == sample.recording }
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item?.displayTitle ?? "A deleted recording").lineLimit(1)
                Text("Learned from \(sample.seconds.spokenLength)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let item {
                Button {
                    clips.toggle(sample.recording, item.audioURL, from: sample.clipStart, to: sample.clipEnd)
                } label: {
                    Image(systemName: clips.playing == sample.recording ? "stop.circle.fill" : "play.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Hear this sample")
            }
        }
    }
}
