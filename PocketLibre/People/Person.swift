import Foundation

/// Someone whose voice the app knows.
struct Person: Codable, Identifiable, Hashable, Sendable {
    /// How they sounded in one recording, as confirmed by the user.
    struct Sample: Codable, Hashable, Sendable {
        /// The recording ("2026-12-17/20261217143216").
        var recording: String
        var print: Data
        /// How much speech it's based on.
        var seconds: Double
        /// A few seconds worth playing back.
        var clipStart: Double
        var clipEnd: Double
    }

    var id = UUID()
    var name: String
    var addedAt = Date()
    var samples: [Sample] = []

    /// What they sound like across all samples.
    var voiceprint: [Float]? {
        Voiceprint.average(samples.map { (Voiceprint.vector($0.print), min($0.seconds, 60)) })
    }
}

/// What the app keeps about the voices in one recording, so that naming
/// someone or changing the number of people doesn't need the audio again.
struct RecordingVoices: Codable, Sendable {
    var windows: [VoiceWindow]
    /// Which voice each window belongs to.
    var groups: [Int]
    /// The name shown for each voice.
    var labels: [Int: String] = [:]
    /// Who talks when according to the speaker model, if it was used.
    private(set) var heard: [SpeakerTurn]?
    /// The same, with `speaker` matching `groups`.
    private var sorted: [SpeakerTurn]?

    init(windows: [VoiceWindow], heard: [SpeakerTurn]? = nil, people: Int? = nil) {
        self.windows = windows
        self.heard = heard
        if let heard, let found = SpeakerGrouping.groups(windows, heard: heard, people: people) {
            groups = found.groups
            sorted = found.turns
        } else {
            groups = SpeakerGrouping.groups(windows, people: people)
        }
    }

    var turns: [SpeakerTurn] { sorted ?? SpeakerGrouping.turns(windows, groups: groups) }
    /// The speaker model told these voices apart, so no two are the same person.
    var areDistinct: Bool { sorted != nil }
    var voices: [Int] { Set(groups).sorted() }

    /// What a voice (or several, if they turned out to be one person) sounds like here.
    func sample(of voices: Set<Int>, recording: String) -> Person.Sample? {
        let mine = zip(windows, groups).filter { voices.contains($0.1) }.map(\.0)
        guard let print = Voiceprint.average(mine.map { ($0.print, $0.end - $0.start) }) else { return nil }
        let theirs = turns.filter { voices.contains($0.speaker) }
        // Play the turn that sounds most like them, from those long enough to hear.
        let clip = theirs.max { score($0, print) < score($1, print) }
        return Person.Sample(recording: recording, print: Voiceprint.data(print),
                             seconds: theirs.reduce(0) { $0 + $1.end - $1.start },
                             clipStart: clip?.start ?? mine[0].start,
                             clipEnd: min(clip?.end ?? mine[0].end, (clip?.start ?? mine[0].start) + 8))
    }

    private func score(_ turn: SpeakerTurn, _ print: [Float]) -> Float {
        let inside = windows.filter { $0.middle >= turn.start && $0.middle <= turn.end }
        guard !inside.isEmpty else { return -1 }
        let likeness = inside.reduce(Float(0)) { $0 + Voiceprint.similarity($1.print, print) } / Float(inside.count)
        return likeness + Float(min(turn.end - turn.start, 5)) * 0.08
    }
}

/// Compares voices in a recording with the people the app knows.
///
/// The limits come from the same Bangla conversations as `SpeakerGrouping`:
/// two different people in different recordings scored 0.24 in the middle
/// and under 0.57 in 99 of 100 pairs.
enum VoiceMatcher {
    static let sure: Float = 0.65
    static let maybe: Float = 0.52
    /// How far ahead of the next person someone has to be.
    private static let lead: Float = 0.08
    /// What a second voice in the same recording needs to be the same person.
    private static let again: Float = 0.75

    struct Match: Equatable {
        var person: UUID
        var score: Float
        var isSure: Bool
    }

    static func best(for print: [Float], among people: [Person]) -> Match? {
        let scores = people.compactMap { person in
            person.voiceprint.map { (person.id, Voiceprint.similarity($0, print)) }
        }.sorted { $0.1 > $1.1 }
        guard let first = scores.first, first.1 >= maybe else { return nil }
        let ahead = scores.count < 2 || first.1 - scores[1].1 >= lead
        return Match(person: first.0, score: first.1, isSure: first.1 >= sure && ahead)
    }

    /// Who each voice in a recording is, leaving out the ones nobody matches.
    static func identify(_ voices: RecordingVoices, among people: [Person]) -> [Int: Match] {
        var matches: [Int: Match] = [:]
        for voice in voices.voices {
            guard let sample = voices.sample(of: [voice], recording: ""),
                  let match = best(for: Voiceprint.vector(sample.print), among: people) else { continue }
            matches[voice] = match
        }
        // Two different voices are rarely the same person. Without this, a
        // voice learned from two people at once would name them both.
        for (voice, match) in matches where match.isSure && (voices.areDistinct || match.score < again) {
            if matches.contains(where: { $0.key != voice && $0.value.person == match.person && $0.value.isSure
                && ($0.value.score, -$0.key) > (match.score, -voice) }) {
                matches[voice]?.isSure = false
            }
        }
        return matches
    }

    /// Names for all voices: known people first, "Speaker 1", "Speaker 2" for the rest.
    static func labels(_ voices: RecordingVoices, among people: [Person]) -> [Int: String] {
        let matches = identify(voices, among: people)
        var labels: [Int: String] = [:]
        var number = 0
        for voice in voices.voices {
            if let match = matches[voice], match.isSure, let person = people.first(where: { $0.id == match.person }) {
                labels[voice] = person.name
            } else {
                number += 1
                labels[voice] = SpeakerName.unnamed(number)
            }
        }
        return labels
    }
}

enum SpeakerName {
    static func unnamed(_ number: Int) -> String { "Speaker \(number)" }

    /// "Speaker", "Speaker 2": nobody has said who this is yet.
    static func isUnnamed(_ name: String) -> Bool {
        name == "Speaker" || (name.hasPrefix("Speaker ") && Int(name.dropFirst(8)) != nil)
    }

    static func initials(_ name: String) -> String {
        if isUnnamed(name) { return name == "Speaker" ? "?" : String(name.dropFirst(8)) }
        return name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}
