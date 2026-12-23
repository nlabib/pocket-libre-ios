import Foundation

/// The voiceprint of a second or two of a recording.
struct VoiceWindow: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var print: [Float]
    var middle: Double { (start + end) / 2 }

    init(start: Double, end: Double, print: [Float]) {
        self.start = start
        self.end = end
        self.print = print
    }

    private enum Key: CodingKey { case start, end, print }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
        print = Voiceprint.vector(try values.decode(Data.self, forKey: .print))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(start, forKey: .start)
        try values.encode(end, forKey: .end)
        try values.encode(Voiceprint.data(print), forKey: .print)
    }
}

/// A stretch where one person talks. `speaker` counts from 0 in the order people first speak.
struct SpeakerTurn: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var speaker: Int
}

/// Works out who talks when: windows that sound alike belong to one person.
///
/// The limits were set on ten-minute stretches of real Bangla conversations
/// with two to ten people talking.
enum SpeakerGrouping {
    static let windowLength = 1.5
    static let hop = 0.75

    private static let alike: Float = 0.40          // two windows
    private static let sameVoice: Float = 0.55      // two groups of windows
    private static let sameVoiceLater: Float = 0.60 // two groups, once tidied up
    private static let neighborPull: Float = 0.5
    // When the speaker model has listened too, it takes more to overrule it.
    private static let samePerson: Float = 0.75
    private static let leastHeard = 1.5             // seconds

    /// Where to take voiceprints: overlapping windows inside each stretch of speech.
    static func windows(in ranges: [SpeechRange]) -> [SpeechRange] {
        ranges.flatMap { range -> [SpeechRange] in
            guard range.length >= VoiceprintModel.shortest else { return [] }
            guard range.length > windowLength else { return [range] }
            let steps = Int(((range.length - windowLength) / hop).rounded(.up))
            return (0...steps).map { step in
                let start = range.start + (range.length - windowLength) * Double(step) / Double(steps)
                return SpeechRange(start: start, end: start + windowLength)
            }
        }
    }

    /// Which person each window belongs to. With `people` set, exactly that
    /// many if the recording allows it; otherwise as many as it hears.
    static func groups(_ windows: [VoiceWindow], people: Int? = nil) -> [Int] {
        guard windows.count > 1, people != 1 else { return windows.map { _ in 0 } }
        var groups = Groups(windows)
        // How much speech makes a person rather than a stray sound. Told how
        // many people there are, it can believe in quieter ones.
        let total = windows.reduce(0) { $0 + $1.end - $1.start }
        let leastSpeech = people == nil ? min(24, max(3, total * 0.08)) : min(8, max(3, total * 0.04))
        groups.formFirst(limit: alike)
        if let people {
            // Voices that sound much the same can start out as one group, which
            // merging can't undo, so then start again from smaller groups.
            search: for start in [alike, 0.55, 0.7, 0.85] {
                if start > alike {
                    groups = Groups(windows)
                    groups.formFirst(limit: start)
                }
                let first = groups.labels
                for limit in [sameVoice, 0.65, 0.75, 0.9, 1.1] {
                    groups.labels = first
                    groups.merge { _, similarity in similarity >= limit }
                    groups.tidy(leastSpeech: leastSpeech, pull: neighborPull)
                    if Set(groups.labels).count >= people { break search }
                }
            }
            groups.merge { count, _ in count > people }
            groups.tidy(leastSpeech: 0, pull: neighborPull)
        } else {
            groups.merge { _, similarity in similarity >= sameVoice }
            groups.tidy(leastSpeech: leastSpeech, pull: neighborPull)
            for _ in 0..<3 {
                let before = groups.labels
                groups.merge { _, similarity in similarity >= sameVoiceLater }
                groups.tidy(leastSpeech: leastSpeech, pull: neighborPull)
                if groups.labels == before { break }
            }
        }
        return inOrderOfAppearance(groups.labels)
    }

    /// Combines what the speaker model heard with the voiceprints: pieces of
    /// one voice become one person, and scraps too short to be anyone go to
    /// the voice they sound most like. With `people` set, exactly that many;
    /// nil if the model didn't hear enough different people for that.
    static func groups(_ windows: [VoiceWindow], heard: [SpeakerTurn],
                       people: Int? = nil) -> (groups: [Int], turns: [SpeakerTurn])? {
        // Who talks in each window.
        var owners: [Int?] = []
        var next = 0
        for window in windows {
            while next < heard.count, heard[next].end <= window.start { next += 1 }
            var time: [Int: Double] = [:]
            for turn in heard[next...].prefix(while: { $0.start < window.end }) {
                time[turn.speaker, default: 0] += min(turn.end, window.end) - max(turn.start, window.start)
            }
            owners.append(time.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key)
        }
        var sums: [Int: [Float]] = [:]
        for (window, owner) in zip(windows, owners) {
            guard let owner else { continue }
            let weighted = window.print.map { $0 * Float(window.end - window.start) }
            sums[owner] = sums[owner].map { zip($0, weighted).map(+) } ?? weighted
        }
        guard !sums.isEmpty else { return nil }
        if let people, people > sums.count { return nil }

        var seconds: [Int: Double] = [:]
        for turn in heard where sums[turn.speaker] != nil { seconds[turn.speaker, default: 0] += turn.end - turn.start }
        var voice = Dictionary(uniqueKeysWithValues: sums.keys.map { ($0, $0) })
        func join(_ from: Int, into to: Int) {
            sums[to] = zip(sums[to]!, sums.removeValue(forKey: from)!).map(+)
            seconds[to, default: 0] += seconds.removeValue(forKey: from) ?? 0
            for (key, value) in voice where value == from { voice[key] = to }
        }
        func likeness(_ a: Int, _ b: Int) -> Float {
            Voiceprint.similarity(Voiceprint.normalized(sums[a]!), Voiceprint.normalized(sums[b]!))
        }

        while sums.count > (people ?? 1) {
            let left = sums.keys.sorted()
            let pairs = left.flatMap { a in left.filter { $0 > a }.map { (a: a, b: $0, likeness: likeness(a, $0)) } }
            guard let best = pairs.max(by: { $0.likeness < $1.likeness }),
                  people != nil || best.likeness >= samePerson else { break }
            join(best.b, into: best.a)
        }
        if people == nil {
            let least = min(leastHeard, 0.25 * seconds.values.reduce(0, +))
            for scrap in sums.keys.sorted() where seconds[scrap, default: 0] < least {
                let others = sums.keys.sorted().filter { $0 != scrap && seconds[$0, default: 0] >= least }
                if let nearest = others.max(by: { likeness($0, scrap) < likeness($1, scrap) }) { join(scrap, into: nearest) }
            }
        }

        // Numbered in the order people first speak.
        let turns = heard.compactMap { turn in
            voice[turn.speaker].map { SpeakerTurn(start: turn.start, end: turn.end, speaker: $0) }
        }
        var order: [Int: Int] = [:]
        for turn in turns where order[turn.speaker] == nil { order[turn.speaker] = order.count }
        let numbered = turns.map { SpeakerTurn(start: $0.start, end: $0.end, speaker: order[$0.speaker]!) }
        let prints = sums.mapValues(Voiceprint.normalized)
        let groups = zip(windows, owners).map { window, owner -> Int in
            if let owner, let mine = voice[owner] { return order[mine]! }
            let nearest = prints.keys.sorted().max {
                Voiceprint.similarity(prints[$0]!, window.print) < Voiceprint.similarity(prints[$1]!, window.print)
            }
            return order[nearest!]!
        }
        return (groups, joined(numbered))
    }

    /// Makes one turn of turns by the same person with only a short pause between them.
    static func joined(_ turns: [SpeakerTurn]) -> [SpeakerTurn] {
        turns.reduce(into: []) { joined, turn in
            if let last = joined.last, last.speaker == turn.speaker, turn.start - last.end < 2 {
                joined[joined.count - 1].end = turn.end
            } else {
                joined.append(turn)
            }
        }
    }

    /// Joins the windows of one person into turns. Where two people's windows
    /// meet or overlap, the change is halfway.
    static func turns(_ windows: [VoiceWindow], groups: [Int]) -> [SpeakerTurn] {
        var turns: [SpeakerTurn] = []
        for (window, speaker) in zip(windows, groups) {
            guard let last = turns.last else {
                turns.append(SpeakerTurn(start: window.start, end: window.end, speaker: speaker))
                continue
            }
            if last.speaker == speaker, window.start - last.end < 2 {
                turns[turns.count - 1].end = max(last.end, window.end)
            } else {
                var start = window.start
                if start < last.end {
                    start = (start + last.end) / 2
                    turns[turns.count - 1].end = start
                }
                turns.append(SpeakerTurn(start: start, end: max(window.end, start), speaker: speaker))
            }
        }
        return turns
    }

    /// The person who talks most between two times; the nearest one if nobody does.
    static func speaker(from start: Double, to end: Double, in turns: [SpeakerTurn]) -> Int? {
        var time: [Int: Double] = [:]
        for turn in turns where turn.end > start && turn.start < end {
            time[turn.speaker, default: 0] += min(turn.end, end) - max(turn.start, start)
        }
        if let most = time.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) { return most.key }
        return turns.min { distance($0, start, end) < distance($1, start, end) }?.speaker
    }

    /// Cuts speech where the speaker changes, at the quietest moment nearby
    /// so that no word is split.
    static func cut(_ ranges: [SpeechRange], at turns: [SpeakerTurn], in audio: SpeechAudio) -> [SpeechRange] {
        let changes = zip(turns, turns.dropFirst()).compactMap { a, b in a.speaker == b.speaker ? nil : (a.end + b.start) / 2 }
        guard !changes.isEmpty else { return ranges }
        return ranges.flatMap { range -> [SpeechRange] in
            var out: [SpeechRange] = []
            var start = range.start
            for change in changes where change > range.start + 0.3 && change < range.end - 0.3 {
                let cut = quietest(near: change, within: 0.4, in: audio)
                guard cut - start > 0.3, range.end - cut > 0.3 else { continue }
                out.append(SpeechRange(start: start, end: cut))
                start = cut
            }
            out.append(SpeechRange(start: start, end: range.end))
            return out
        }
    }

    private static func quietest(near time: Double, within reach: Double, in audio: SpeechAudio) -> Double {
        let from = max(time - reach, 0)
        let samples = audio.samples(SpeechRange(start: from, end: time + reach))
        let step = SpeechAudio.rate / 50, width = step * 4
        var best = (time: time, energy: Float.infinity)
        for start in stride(from: 0, through: samples.count - width, by: step) {
            let energy = samples[start..<start + width].reduce(Float(0)) { $0 + $1 * $1 }
            if energy < best.energy { best = (from + Double(start + width / 2) / Double(SpeechAudio.rate), energy) }
        }
        return best.time
    }

    private static func distance(_ turn: SpeakerTurn, _ start: Double, _ end: Double) -> Double {
        max(turn.start - end, start - turn.end, 0)
    }

    static func inOrderOfAppearance(_ labels: [Int]) -> [Int] {
        var order: [Int: Int] = [:]
        return labels.map { label in
            if let known = order[label] { return known }
            order[label] = order.count
            return order.count - 1
        }
    }
}

private struct Groups {
    let windows: [VoiceWindow]
    let seconds: [Double]
    var labels: [Int]

    init(_ windows: [VoiceWindow]) {
        self.windows = windows
        seconds = windows.map { $0.end - $0.start }
        labels = Array(windows.indices)
    }

    /// Average-linkage clustering, a thousand windows at a time so that a
    /// long recording doesn't need a huge table. `merge` joins the parts.
    mutating func formFirst(limit: Float) {
        for start in stride(from: 0, to: windows.count, by: 1_000) {
            formFirst(in: start..<min(start + 1_000, windows.count), limit: limit)
        }
    }

    private mutating func formFirst(in range: Range<Int>, limit: Float) {
        let n = range.count, base = range.lowerBound
        var similarity = [Float](repeating: -9, count: n * n)
        for i in 0..<n {
            for j in 0..<i {
                let value = Voiceprint.similarity(windows[base + i].print, windows[base + j].print)
                similarity[i * n + j] = value
                similarity[j * n + i] = value
            }
        }
        var size = [Float](repeating: 1, count: n)
        var active = Set(0..<n)
        var parent = Array(0..<n)
        var chain: [Int] = []
        // Follow each group to its nearest one until two are nearest to each other.
        while !active.isEmpty {
            if chain.isEmpty { chain.append(active.min()!) }
            let current = chain[chain.count - 1]
            let previous = chain.count > 1 ? chain[chain.count - 2] : nil
            var nearest = previous
            var best = previous.map { similarity[current * n + $0] } ?? -8
            for other in active where other != current {
                let value = similarity[current * n + other]
                if value > best || (value == best && nearest != previous && other < nearest ?? n) { best = value; nearest = other }
            }
            guard let nearest, best >= limit else {
                // Nothing is close enough, and merging others never brings them closer.
                active.remove(current)
                chain.removeLast()
                continue
            }
            guard nearest == previous else { chain.append(nearest); continue }
            chain.removeLast(2)
            let (a, b) = (min(current, nearest), max(current, nearest))
            for other in active where other != a && other != b {
                let value = (size[a] * similarity[a * n + other] + size[b] * similarity[b * n + other]) / (size[a] + size[b])
                similarity[a * n + other] = value
                similarity[other * n + a] = value
            }
            size[a] += size[b]
            active.remove(b)
            parent[b] = a
        }
        for i in 0..<n {
            var root = i
            while parent[root] != root { root = parent[root] }
            labels[base + i] = base + root
        }
    }

    private func sums() -> [Int: [Float]] {
        var sums: [Int: [Float]] = [:]
        for (index, label) in labels.enumerated() {
            let weight = Float(seconds[index]), print = windows[index].print
            var sum = sums.removeValue(forKey: label) ?? [Float](repeating: 0, count: print.count)
            for i in sum.indices { sum[i] += weight * print[i] }
            sums[label] = sum
        }
        return sums
    }

    /// Joins the two most alike groups for as long as `condition` (given how
    /// many are left and how alike those two are) holds.
    mutating func merge(while condition: (Int, Float) -> Bool) {
        var sums = sums()
        var keys = sums.keys.sorted()
        var prints = sums.mapValues(Voiceprint.normalized)
        var similarity: [Int: [Int: Float]] = [:]
        for a in keys {
            for b in keys where b > a { similarity[a, default: [:]][b] = Voiceprint.similarity(prints[a]!, prints[b]!) }
        }
        var joined: [Int: Int] = [:]
        while keys.count > 1 {
            var best = (a: 0, b: 0, value: -Float.infinity)
            for a in keys {
                for b in keys where b > a {
                    if let value = similarity[a]?[b], value > best.value { best = (a, b, value) }
                }
            }
            guard condition(keys.count, best.value) else { break }
            joined[best.b] = best.a
            sums[best.a] = zip(sums[best.a]!, sums[best.b]!).map(+)
            prints[best.a] = Voiceprint.normalized(sums[best.a]!)
            keys.removeAll { $0 == best.b }
            for other in keys where other != best.a {
                similarity[min(best.a, other), default: [:]][max(best.a, other)] =
                    Voiceprint.similarity(prints[best.a]!, prints[other]!)
            }
        }
        labels = labels.map { label in
            var label = label
            while let next = joined[label] { label = next }
            return label
        }
    }

    /// Drops groups with too little speech to be a person, then gives every
    /// window to the group it sounds most like, leaning towards its neighbors.
    mutating func tidy(leastSpeech: Double, pull: Float) {
        var time: [Int: Double] = [:]
        for (index, label) in labels.enumerated() { time[label, default: 0] += seconds[index] }
        var least = leastSpeech
        var keep = time.filter { $0.value >= least }.keys.sorted()
        // A noisy recording can leave everyone in small pieces. That's not one person.
        while keep.isEmpty, least > 3 {
            least /= 2
            keep = time.filter { $0.value >= least }.keys.sorted()
        }
        if keep.isEmpty { keep = [time.max { ($0.value, $1.key) < ($1.value, $0.key) }!.key] }
        for _ in 0..<8 {
            let sums = sums()
            let prints = keep.map { Voiceprint.normalized(sums[$0]!) }
            let scores = windows.map { window in prints.map { Voiceprint.similarity(window.print, $0) } }
            var next = labels
            for index in windows.indices {
                var total = scores[index]
                for neighbor in [index - 1, index + 1] where windows.indices.contains(neighbor) {
                    let gap = windows[max(index, neighbor)].start - windows[min(index, neighbor)].end
                    guard gap < 0.3 else { continue }
                    for i in total.indices { total[i] += pull * scores[neighbor][i] }
                }
                next[index] = keep[total.indices.max { total[$0] < total[$1] }!]
            }
            if next == labels { break }
            labels = next
            let used = Set(labels)
            keep.removeAll { !used.contains($0) }
        }
    }
}
