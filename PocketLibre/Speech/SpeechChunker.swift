import Foundation

/// A stretch of speech, in seconds from the start of the recording.
struct SpeechRange: Equatable, Sendable {
    var start: Double
    var end: Double
    var length: Double { end - start }
    var halves: [SpeechRange] {
        let middle = (start + end) / 2
        return [SpeechRange(start: start, end: middle), SpeechRange(start: middle, end: end)]
    }
}

/// What a model heard in one piece of audio.
struct Heard: Codable, Sendable {
    var text: String
    /// Average log-probability per word piece: near 0 is sure, below -1 is guessing.
    var confidence: Double

    static func joined(_ parts: [Heard]) -> Heard? {
        guard !parts.isEmpty else { return nil }
        return Heard(text: parts.map(\.text).joined(separator: " "),
                     confidence: parts.map(\.confidence).reduce(0, +) / Double(parts.count))
    }
}

/// Turns the raw speech ranges from the voice detector into pieces to
/// transcribe. Silence between pieces is never sent to the model, which is
/// most of the speed-up on real recordings, and each piece becomes one
/// transcript line, so its time comes from the audio rather than a guess.
enum SpeechChunker {
    /// - maxGap: a pause longer than this starts a new piece.
    /// - speaker: who talks in a range; a different person starts a new piece.
    /// - maxLength: the model only writes about 220 tokens at a time, so longer
    ///   pieces lose their ending.
    static func pieces(from ranges: [SpeechRange], duration: Double,
                       maxGap: Double = 0.9, maxLength: Double = 18, padding: Double = 0.2,
                       speaker: (SpeechRange) -> Int? = { _ in nil }) -> [SpeechRange] {
        var joined: [SpeechRange] = []
        var talking: Int?
        for range in ranges.sorted(by: { $0.start < $1.start }) where range.length > 0.05 {
            let next = speaker(range)
            if let last = joined.last, range.start - last.end <= maxGap, range.end - last.start <= maxLength, next == talking {
                joined[joined.count - 1].end = max(last.end, range.end)
            } else {
                joined.append(range)
            }
            talking = next
        }
        var out: [SpeechRange] = []
        for range in joined {
            // Someone talking without a pause: split evenly.
            let parts = max(1, Int((range.length / maxLength).rounded(.up)))
            let step = range.length / Double(parts)
            for part in 0..<parts {
                out.append(SpeechRange(start: range.start + step * Double(part),
                                       end: range.start + step * Double(part + 1)))
            }
        }
        // Keep a little audio around each piece, without running into its neighbors.
        return out.indices.map { i in
            let before = i > 0 ? (out[i - 1].end + out[i].start) / 2 : 0
            let after = i < out.count - 1 ? (out[i].end + out[i + 1].start) / 2 : duration
            return SpeechRange(start: max(out[i].start - padding, min(before, out[i].start), 0),
                               end: min(out[i].end + padding, max(after, out[i].end), duration))
        }
    }
}

/// Clean-up of what the speech model wrote.
enum SpeechText {
    /// Collapses the loops speech models fall into on noise ("no no no no no…"):
    /// a phrase of up to six words said more than three times in a row is kept three times.
    static func collapsingLoops(_ text: String) -> String {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        for size in 1...6 {
            var i = 0
            var out: [String] = []
            while i < words.count {
                let phrase = Array(words[i..<min(i + size, words.count)])
                var count = 1
                while phrase.count == size, i + (count + 1) * size <= words.count,
                      Array(words[(i + count * size)..<(i + (count + 1) * size)]) == phrase { count += 1 }
                if count > 3 {
                    for _ in 0..<3 { out += phrase }
                    i += count * size
                } else {
                    out.append(words[i])
                    i += 1
                }
            }
            words = out
        }
        return words.joined(separator: " ")
    }

    /// True if the text is mostly one thing said over and over, which is what a
    /// model writes when it can't make anything out.
    static func isLoop(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map { $0.filter(\.isLetter) }.filter { !$0.isEmpty }
        // One endless "word": hahahahahaha.
        if words.contains(where: { $0.count >= 12 && Set($0).count <= 3 }) { return true }
        if words.count >= 3, Set(words).count == 1 { return true }
        guard words.count >= 6 else { return false }
        return Double(Set(words).count) / Double(words.count) <= 0.4
    }

    /// True for output that isn't speech: empty, only punctuation, or a
    /// bracketed sound note such as "[music]".
    static func isNoise(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains(where: { $0.isLetter || $0.isNumber }) { return true }
        return (t.hasPrefix("[") && t.hasSuffix("]")) || (t.hasPrefix("(") && t.hasSuffix(")"))
    }
}
