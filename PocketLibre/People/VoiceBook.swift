import Foundation
import Observation

/// The people whose voices the app knows, and the voices in every recording.
///
/// Voiceprints identify people, so they're kept apart from the recordings:
/// in the app's private storage, encrypted while the iPhone is locked after a
/// restart, left out of iCloud backups, and never in the folder shared with Files.
@MainActor
@Observable
final class VoiceBook {
    private(set) var people: [Person] = []
    /// Goes up when someone's photo changes, so that pictures reload.
    private(set) var photoVersion = 0

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var photos: [UUID: Data?] = [:]

    init(folder: URL? = nil) {
        let base = folder ?? URL.applicationSupportDirectory.appendingPathComponent("Voices", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = base
        try? excluded.setResourceValues(values)
        self.folder = base
        if let data = try? Data(contentsOf: base.appendingPathComponent("people.plist")),
           let saved = try? PropertyListDecoder().decode([Person].self, from: data) {
            people = saved
        }
    }

    // MARK: - Recordings

    private func file(for recording: String) -> URL {
        folder.appendingPathComponent(recording.replacingOccurrences(of: "/", with: "_") + ".voices")
    }

    func voices(in recording: String) -> RecordingVoices? {
        guard let data = try? Data(contentsOf: file(for: recording)) else { return nil }
        return try? PropertyListDecoder().decode(RecordingVoices.self, from: data)
    }

    func hasVoices(in recording: String) -> Bool {
        FileManager.default.fileExists(atPath: file(for: recording).path)
    }

    func save(_ voices: RecordingVoices, for recording: String) throws {
        try write(voices, to: file(for: recording))
    }

    /// Called when a recording is deleted. People keep what was learned from it.
    func forgetRecording(_ recording: String) {
        try? FileManager.default.removeItem(at: file(for: recording))
    }

    // MARK: - People

    func person(named name: String) -> Person? {
        people.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// Remembers how someone sounds. The same name means the same person.
    @discardableResult
    func learn(_ sample: Person.Sample, as name: String) throws -> Person {
        // A voice can only be one person, so take it away from whoever had it.
        let print = Voiceprint.vector(sample.print)
        for index in people.indices {
            let isThem = people[index].name.localizedCaseInsensitiveCompare(name) == .orderedSame
            people[index].samples.removeAll { old in
                old.recording == sample.recording
                    && (isThem || Voiceprint.similarity(Voiceprint.vector(old.print), print) > 0.95)
            }
        }
        if let index = people.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            people[index].samples.append(sample)
            try savePeople()
            return people[index]
        }
        let person = Person(name: name, samples: [sample])
        people.append(person)
        try savePeople()
        return person
    }

    func rename(_ id: UUID, to name: String) throws {
        guard let index = people.firstIndex(where: { $0.id == id }) else { return }
        people[index].name = name
        try savePeople()
    }

    func removeSample(of recording: String, from id: UUID) throws {
        guard let index = people.firstIndex(where: { $0.id == id }) else { return }
        people[index].samples.removeAll { $0.recording == recording }
        try savePeople()
    }

    /// Puts two entries for one person together.
    func merge(_ id: UUID, into other: UUID) throws {
        guard id != other, let from = people.first(where: { $0.id == id }),
              let index = people.firstIndex(where: { $0.id == other }) else { return }
        let known = Set(people[index].samples.map(\.recording))
        people[index].samples += from.samples.filter { !known.contains($0.recording) }
        if photo(of: other) == nil, let photo = photo(of: id) { setPhoto(photo, of: other) }
        try forget(id)
    }

    /// Deletes a person's voiceprints and photo. Transcripts keep the name.
    func forget(_ id: UUID) throws {
        people.removeAll { $0.id == id }
        setPhoto(nil, of: id)
        try savePeople()
    }

    private func savePeople() throws {
        people.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        try write(people, to: folder.appendingPathComponent("people.plist"))
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - Photos

    func photo(of id: UUID) -> Data? {
        if let known = photos[id] { return known }
        let data = try? Data(contentsOf: folder.appendingPathComponent("\(id.uuidString).jpg"))
        photos[id] = .some(data)
        return data
    }

    func setPhoto(_ data: Data?, of id: UUID) {
        let url = folder.appendingPathComponent("\(id.uuidString).jpg")
        if let data {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        photos[id] = .some(data)
        photoVersion += 1
    }
}
