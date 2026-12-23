import Foundation
import Observation

/// One line of a transcript.
struct TranscriptSegment: Codable, Hashable, Identifiable {
    var start: Double
    var end: Double
    var speaker: String
    var text: String
    /// The line with its Bangla in Bangla script, when `text` spells it in English letters.
    var original: String?
    var id: Double { start }
}

/// What the app adds next to a recording, for tap-to-seek and the title.
/// Saved as `<timestamp>.pocket.json`; the desktop tool ignores it.
struct RecordingDetails: Codable {
    var version = 1
    var title: String?
    var segments: [TranscriptSegment] = []
    var transcriptionLocale: String?
    var engine: String?
    /// The names came from the words alone (versions before voice recognition).
    var speakersGuessed = false
    var processedAt: Date?
    /// First line of the summary, for list previews.
    var snippet: String?
    /// Action items ticked off in the app (by task text).
    var completedActions: [String]?
    /// The user wrote the title, so processing again leaves it alone.
    var titleIsMine: Bool?
}

/// An action item from `<timestamp>_entities.json`.
struct ActionEntry: Identifiable, Hashable {
    let owner: String
    let task: String
    let deadline: String?
    var id: String { task }
}

/// A recording saved on this iPhone.
struct LibraryItem: Identifiable, Hashable {
    let date: String
    let timestamp: String
    let folder: URL
    var title: String?
    var durationSeconds: Int?
    var hasTranscript = false
    var hasSummary = false
    var hasMindMap = false
    var snippet: String?
    /// Who talks, and for how long; the most talkative first.
    var speakers: [SpeakerTime] = []

    var id: String { "\(date)/\(timestamp)" }
    var audioURL: URL { folder.appendingPathComponent("\(timestamp).mp3") }
    var transcriptURL: URL { folder.appendingPathComponent("\(timestamp)_transcript.txt") }
    var summaryURL: URL { folder.appendingPathComponent("\(timestamp)_summary.md") }
    var entitiesURL: URL { folder.appendingPathComponent("\(timestamp)_entities.json") }
    var detailsURL: URL { folder.appendingPathComponent("\(timestamp).pocket.json") }
    var mindMapURL: URL { folder.appendingPathComponent("\(timestamp)_mind_map.json") }
    var startDate: Date? { RecordingName.date(from: timestamp) }

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let startDate { return startDate.formatted(date: .omitted, time: .shortened) }
        return timestamp
    }
}

struct SpeakerTime: Hashable, Identifiable {
    let name: String
    let seconds: Double
    var id: String { name }

    static func all(in segments: [TranscriptSegment]) -> [SpeakerTime] {
        var time: [String: Double] = [:]
        for segment in segments { time[segment.speaker, default: 0] += max(segment.end - segment.start, 0) }
        return time.map { SpeakerTime(name: $0.key, seconds: $0.value) }
            .sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }
    }
}

struct SearchHit: Identifiable, Hashable {
    let item: LibraryItem
    let line: String
    let seconds: Double?
    var id: String { item.id + "#" + line }
}

/// The recordings folder. Files are the only source of truth, laid out exactly
/// like pocket-libre on the desktop:
///
///     <folder>/<date>/<timestamp>.mp3
///     <folder>/<date>/<timestamp>_transcript.txt
///     <folder>/<date>/<timestamp>_summary.md
///     <folder>/<date>/<timestamp>_entities.json
///     <folder>/<date>/.downloads.json
///
/// When the folder is one the user picked in Files (iCloud Drive or On My
/// iPhone), reinstalling or deleting the app leaves everything in place, and
/// pointing a fresh install at the same folder picks it all up again.
@MainActor
@Observable
final class Library {
    private(set) var items: [LibraryItem] = []
    private(set) var rootURL: URL
    private(set) var usesPickedFolder = false
    private(set) var folderProblem: String?

    @ObservationIgnored private var accessedURL: URL?
    private static let bookmarkKey = "library.folderBookmark"

    init() {
        #if targetEnvironment(simulator)
        DemoContent.seedIfNeeded()
        #endif
        rootURL = Library.appFolder()
        restorePickedFolder()
        refresh()
    }

    /// Documents/Pocket Libre, visible in Files under On My iPhone › Pocket Pal › Pocket Libre.
    /// Deleted with the app, so a picked folder is safer.
    static func appFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Pocket Libre", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var folderDescription: String {
        usesPickedFolder ? rootURL.lastPathComponent : "On My iPhone › Pocket Pal › Pocket Libre"
    }

    // MARK: - Folder choice

    private func restorePickedFolder() {
        guard let data = UserDefaults.standard.data(forKey: Library.bookmarkKey) else { return }
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                              bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else {
                folderProblem = "Lost access to the folder you picked. Pick it again in Settings."
                return
            }
            accessedURL = url
            rootURL = url
            usesPickedFolder = true
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil,
                                                        relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: Library.bookmarkKey)
            }
        } catch {
            folderProblem = "Couldn't open the folder you picked (\(error.localizedDescription)). Pick it again in Settings."
        }
    }

    /// Use a folder picked with the Files folder picker from now on.
    func usePickedFolder(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: Library.bookmarkKey)
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = url
        rootURL = url
        usesPickedFolder = true
        folderProblem = nil
        refresh()
    }

    func useAppFolder() {
        UserDefaults.standard.removeObject(forKey: Library.bookmarkKey)
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
        rootURL = Library.appFolder()
        usesPickedFolder = false
        folderProblem = nil
        refresh()
    }

    // MARK: - Reading

    func refresh() {
        let fm = FileManager.default
        var found: [LibraryItem] = []
        let dates = (try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        for dir in dates {
            let date = dir.lastPathComponent
            guard PocketMessages.isSafeID(date),
                  (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let manifest = Self.readManifest(in: dir)
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            var timestamps = Set<String>()
            for name in names {
                if name.hasSuffix(".mp3"), !name.hasPrefix(".") {
                    timestamps.insert(String(name.dropLast(4)))
                } else if name.hasPrefix("."), name.hasSuffix(".mp3.icloud") {
                    // Evicted from this iPhone by iCloud Drive; still a recording.
                    timestamps.insert(String(name.dropFirst().dropLast(".mp3.icloud".count)))
                }
            }
            for ts in timestamps where PocketMessages.isSafeID(ts) {
                var item = LibraryItem(date: date, timestamp: ts, folder: dir)
                item.hasTranscript = names.contains("\(ts)_transcript.txt")
                item.hasSummary = names.contains("\(ts)_summary.md")
                item.hasMindMap = names.contains("\(ts)_mind_map.json")
                if let entry = manifest["\(ts).mp3"] as? [String: Any], let d = entry["duration_s"] as? Int {
                    item.durationSeconds = d
                }
                if names.contains("\(ts).pocket.json"), let details = Self.details(at: item.detailsURL) {
                    item.title = details.title
                    item.snippet = details.snippet
                    item.speakers = SpeakerTime.all(in: details.segments)
                    if item.durationSeconds == nil, let last = details.segments.last {
                        item.durationSeconds = Int(last.end.rounded())
                    }
                }
                found.append(item)
            }
        }
        items = found.sorted { ($0.date, $0.timestamp) > ($1.date, $1.timestamp) }
    }

    func item(for recording: DeviceRecording) -> LibraryItem? {
        items.first { $0.date == recording.date && $0.timestamp == recording.timestamp }
    }

    static func details(at url: URL) -> RecordingDetails? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RecordingDetails.self, from: data)
    }

    func details(for item: LibraryItem) -> RecordingDetails? { Self.details(at: item.detailsURL) }

    func text(at url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    /// Ask iCloud Drive to bring an evicted file back.
    func ensureLocal(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }

    // MARK: - Download bookkeeping (pocket-libre's .downloads.json)

    private static let manifestName = ".downloads.json"

    private static func readManifest(in dir: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(manifestName)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func writeManifestEntry(_ entry: [String: Any], for filename: String, in dir: URL) throws {
        var manifest = readManifest(in: dir)
        manifest[filename] = entry
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dir.appendingPathComponent(manifestName), options: .atomic)
    }

    private func fileExists(_ url: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return true }
        let placeholder = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).icloud")
        return fm.fileExists(atPath: placeholder.path)
    }

    /// True if the recording is missing here, or its copy is marked unverified.
    func needsDownload(_ recording: DeviceRecording) -> Bool {
        let dir = rootURL.appendingPathComponent(recording.date, isDirectory: true)
        guard fileExists(dir.appendingPathComponent(recording.filename)) else { return true }
        let entry = Self.readManifest(in: dir)[recording.filename] as? [String: Any]
        return (entry?["verified"] as? Bool) == false
    }

    /// True only for a verified download of exactly the recording the device
    /// lists now (same duration, same size on disk). Deleting from the device
    /// can't be undone, so this errs towards keeping recordings.
    func hasCompleteCopy(_ recording: DeviceRecording) -> Bool {
        let dir = rootURL.appendingPathComponent(recording.date, isDirectory: true)
        guard let entry = Self.readManifest(in: dir)[recording.filename] as? [String: Any],
              let size = entry["size"] as? Int, size > 0,
              let duration = entry["duration_s"] as? Int, duration > 0,
              duration == recording.durationSeconds else { return false }
        let path = dir.appendingPathComponent(recording.filename).path
        let onDisk = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
        return onDisk == size
    }

    /// Write a download: marked unverified first, written through a .part
    /// file, then recorded if verified, so a crash at any point leaves either
    /// that mark (downloaded again next time) or a complete, recorded copy.
    @discardableResult
    func save(_ data: Data, verified: Bool, for recording: DeviceRecording) throws -> LibraryItem {
        let dir = rootURL.appendingPathComponent(recording.date, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let final = dir.appendingPathComponent(recording.filename)
        let partial = dir.appendingPathComponent(recording.filename + ".part")
        try Self.writeManifestEntry(["verified": false], for: recording.filename, in: dir)
        do {
            try data.write(to: partial, options: .atomic)
            if FileManager.default.fileExists(atPath: final.path) {
                _ = try FileManager.default.replaceItemAt(final, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: final)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        if verified {
            try Self.writeManifestEntry(["size": data.count, "duration_s": recording.durationSeconds],
                                        for: recording.filename, in: dir)
        }
        refresh()
        return item(for: recording) ?? LibraryItem(date: recording.date, timestamp: recording.timestamp, folder: dir)
    }

    // MARK: - Writing results

    func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    func writeDetails(_ details: RecordingDetails, for item: LibraryItem) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(details).write(to: item.detailsURL, options: .atomic)
    }

    func writeJSON(_ object: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    /// Remove a recording and everything made from it from this iPhone (not from the Pocket).
    func deleteLocal(_ item: LibraryItem) throws {
        let fm = FileManager.default
        for url in [item.audioURL, item.transcriptURL, item.summaryURL, item.entitiesURL, item.detailsURL, item.mindMapURL]
        where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        var manifest = Self.readManifest(in: item.folder)
        if manifest.removeValue(forKey: "\(item.timestamp).mp3") != nil {
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: item.folder.appendingPathComponent(Self.manifestName), options: .atomic)
        }
        refresh()
    }

    // MARK: - Mind maps, action items, speakers

    func mindMap(for item: LibraryItem) -> MindMap? {
        guard let data = try? Data(contentsOf: item.mindMapURL) else { return nil }
        return try? JSONDecoder().decode(MindMap.self, from: data)
    }

    func saveMindMap(_ map: MindMap, for item: LibraryItem) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(map).write(to: item.mindMapURL, options: .atomic)
        refresh()
    }

    func actionItems(for item: LibraryItem) -> [ActionEntry] {
        guard let data = try? Data(contentsOf: item.entitiesURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["action_items"] as? [[String: Any]] else { return [] }
        return items.compactMap { entry in
            guard let task = entry["task"] as? String, !task.isEmpty else { return nil }
            return ActionEntry(owner: entry["owner"] as? String ?? "",
                               task: task,
                               deadline: (entry["deadline"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    func setAction(_ action: ActionEntry, done: Bool, for item: LibraryItem) {
        guard var details = details(for: item) else { return }
        var completed = Set(details.completedActions ?? [])
        if done { completed.insert(action.task) } else { completed.remove(action.task) }
        details.completedActions = completed.sorted()
        try? writeDetails(details, for: item)
    }

    /// Changes who says what, in the app's details, the transcript and the
    /// transcript copy inside the summary file.
    func relabel(_ item: LibraryItem, speaker: (TranscriptSegment) -> String) throws {
        guard var details = details(for: item) else { return }
        for index in details.segments.indices { details.segments[index].speaker = speaker(details.segments[index]) }
        details.speakersGuessed = false
        try save(details, transcriptOf: item)
    }

    /// Gives a speaker a name. "Speaker 2" is also replaced in the summary,
    /// action items and mind map; a real name isn't, as it could be part of a sentence.
    func renameSpeaker(_ old: String, to new: String, in item: LibraryItem) throws {
        guard old != new else { return }
        try relabel(item) { $0.speaker == old ? new : $0.speaker }
        guard SpeakerName.isUnnamed(old), old != "Speaker" else { return }
        for url in [item.summaryURL, item.entitiesURL, item.mindMapURL] {
            guard let document = text(at: url) else { continue }
            let name = url.pathExtension == "json" ? Self.jsonEscaped(new) : new
            let changed = document.replacing(try Regex("\\b\(old)\\b"), with: name)
            if changed != document { try write(changed, to: url) }
        }
        refresh()
    }

    private static func jsonEscaped(_ text: String) -> String {
        guard let data = try? JSONEncoder().encode(text) else { return text }
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// Corrects the words of one line.
    func editLine(_ segment: TranscriptSegment, text: String, in item: LibraryItem) throws {
        guard var details = details(for: item),
              let index = details.segments.firstIndex(where: { $0.id == segment.id }) else { return }
        details.segments[index].text = text
        details.segments[index].original = nil
        try save(details, transcriptOf: item)
    }

    func rename(_ item: LibraryItem, to title: String) throws {
        var details = details(for: item) ?? RecordingDetails()
        details.title = title
        details.titleIsMine = true
        try writeDetails(details, for: item)
        refresh()
    }

    private func save(_ details: RecordingDetails, transcriptOf item: LibraryItem) throws {
        try writeDetails(details, for: item)
        let transcript = TranscriptText.format(details.segments)
        try write(transcript, to: item.transcriptURL)
        if let document = text(at: item.summaryURL),
           let marker = document.range(of: "## Full Transcript\n\n") {
            try write(String(document[..<marker.upperBound]) + transcript, to: item.summaryURL)
        }
        refresh()
    }

    // MARK: - Search

    /// Transcript lines containing every word of the query, newest first.
    func search(_ query: String) -> [SearchHit] {
        let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        var hits: [SearchHit] = []
        for item in items where item.hasTranscript {
            guard let text = text(at: item.transcriptURL) else { continue }
            let titleMatch = words.allSatisfy { (item.title ?? "").lowercased().contains($0) }
            for line in text.split(separator: "\n") {
                let lower = line.lowercased()
                if words.allSatisfy({ lower.contains($0) }) {
                    hits.append(SearchHit(item: item, line: String(line), seconds: Self.seconds(inLine: String(line))))
                }
            }
            if titleMatch && !hits.contains(where: { $0.item.id == item.id }) {
                hits.append(SearchHit(item: item, line: item.displayTitle, seconds: nil))
            }
            if hits.count > 300 { break }
        }
        return hits
    }

    /// "[MM:SS] Speaker: text" → seconds.
    static func seconds(inLine line: String) -> Double? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let parts = line[line.index(after: line.startIndex)..<close].split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
        return m * 60 + s
    }
}
