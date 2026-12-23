import Foundation

/// Everything the user can do about who is speaking, across the recordings
/// and the voices the app knows.
@MainActor
final class Speakers {
    let library: Library
    let book: VoiceBook

    init(library: Library, book: VoiceBook) {
        self.library = library
        self.book = book
    }

    /// Puts a name to a speaker in a recording and learns the voice.
    /// Returns how many other recordings the person was found in.
    @discardableResult
    func name(_ label: String, as name: String, in item: LibraryItem) async throws -> Int {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return 0 }
        // Keep the spelling of someone who's already known.
        let known = book.person(named: name)?.name ?? name
        guard !SpeakerName.isUnnamed(known), var voices = book.voices(in: item.id) else {
            try library.renameSpeaker(label, to: known, in: item)
            return 0
        }
        for (voice, old) in voices.labels where old == label { voices.labels[voice] = known }
        let theirs = Set(voices.labels.filter { $0.value == known }.keys)
        try library.renameSpeaker(label, to: known, in: item)
        try book.save(voices, for: item.id)
        guard !theirs.isEmpty, let sample = voices.sample(of: theirs, recording: item.id) else { return 0 }
        let person = try book.learn(sample, as: known)
        return await find(person, except: item.id)
    }

    /// Looks for someone among the unnamed speakers of all other recordings.
    private func find(_ person: Person, except recording: String) async -> Int {
        let candidates = library.items.filter { item in
            item.id != recording && item.speakers.contains { SpeakerName.isUnnamed($0.name) } && book.hasVoices(in: item.id)
        }
        let people = book.people
        var found = 0
        for item in candidates {
            guard var voices = book.voices(in: item.id) else { continue }
            let matches = await Task.detached { [voices] in VoiceMatcher.identify(voices, among: people) }.value
            var labels: Set<String> = []
            for (voice, match) in matches where match.isSure && match.person == person.id {
                guard let label = voices.labels[voice], SpeakerName.isUnnamed(label) else { continue }
                labels.insert(label)
                voices.labels[voice] = person.name
            }
            guard !labels.isEmpty else { continue }
            do {
                for label in labels { try library.renameSpeaker(label, to: person.name, in: item) }
                try book.save(voices, for: item.id)
                found += 1
            } catch { continue }
        }
        return found
    }

    /// People that unnamed speakers might be, when it's not certain enough to say so.
    func suggestions(for item: LibraryItem) -> [String: Person] {
        guard !book.people.isEmpty, item.speakers.contains(where: { SpeakerName.isUnnamed($0.name) }),
              let voices = book.voices(in: item.id) else { return [:] }
        var suggestions: [String: Person] = [:]
        for (voice, match) in VoiceMatcher.identify(voices, among: book.people) {
            guard let label = voices.labels[voice], SpeakerName.isUnnamed(label),
                  let person = book.people.first(where: { $0.id == match.person }),
                  !item.speakers.contains(where: { $0.name == person.name }) else { continue }
            suggestions[label] = person
        }
        return suggestions
    }

    /// Takes a wrong name off a speaker, and unlearns the voice from this recording.
    func unname(_ label: String, in item: LibraryItem) throws {
        let taken = Set(item.speakers.map(\.name))
        let free = (1...).lazy.map(SpeakerName.unnamed).first { !taken.contains($0) } ?? "Speaker"
        try library.renameSpeaker(label, to: free, in: item)
        if var voices = book.voices(in: item.id) {
            for (voice, old) in voices.labels where old == label { voices.labels[voice] = free }
            try book.save(voices, for: item.id)
        }
        if let person = book.person(named: label) { try book.removeSample(of: item.id, from: person.id) }
    }

    /// Gives one line to someone else, without touching their other lines.
    func give(_ segment: TranscriptSegment, to name: String, in item: LibraryItem) throws {
        try library.relabel(item) { $0.id == segment.id ? name : $0.speaker }
    }

    /// Sorts the voices again for a known number of people; nil lets the app decide.
    func regroup(_ item: LibraryItem, people: Int?) async throws {
        guard let old = book.voices(in: item.id) else { return }
        let known = book.people
        let voices = await Task.detached {
            var voices = RecordingVoices(windows: old.windows, heard: old.heard, people: people)
            voices.labels = VoiceMatcher.labels(voices, among: known)
            return voices
        }.value
        try apply(voices, to: item)
    }

    /// Saves the voices of a recording and labels its transcript with them.
    func apply(_ voices: RecordingVoices, to item: LibraryItem) throws {
        try book.save(voices, for: item.id)
        let label = Self.labeler(voices)
        try library.relabel(item) { label($0) ?? $0.speaker }
    }

    /// Someone learned from this recording may have been learned together with
    /// someone else. Now that the voices are sorted again, learn them properly.
    func relearn(_ voices: RecordingVoices, in item: LibraryItem) throws {
        for person in book.people where person.samples.contains(where: { $0.recording == item.id }) {
            let theirs = Set(voices.labels.filter { $0.value == person.name }.keys)
            guard !theirs.isEmpty, let sample = voices.sample(of: theirs, recording: item.id) else { continue }
            _ = try book.learn(sample, as: person.name)
        }
    }

    static func labeler(_ voices: RecordingVoices) -> (TranscriptSegment) -> String? {
        let turns = voices.turns
        return { segment in
            SpeakerGrouping.speaker(from: segment.start, to: segment.end, in: turns).flatMap { voices.labels[$0] }
        }
    }

    // MARK: - People

    /// Renames someone everywhere. If the name belongs to someone else, the two become one.
    func rename(_ person: Person, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != person.name, !SpeakerName.isUnnamed(name) else { return }
        let other = book.person(named: name).flatMap { $0.id == person.id ? nil : $0 }
        let final = other?.name ?? name
        for item in library.items where item.speakers.contains(where: { $0.name == person.name }) {
            try library.renameSpeaker(person.name, to: final, in: item)
            if var voices = book.voices(in: item.id) {
                for (voice, label) in voices.labels where label == person.name { voices.labels[voice] = final }
                try book.save(voices, for: item.id)
            }
        }
        if let other { try book.merge(person.id, into: other.id) } else { try book.rename(person.id, to: name) }
    }

    func recordings(with name: String) -> [LibraryItem] {
        library.items.filter { $0.speakers.contains { $0.name == name } }
    }
}
