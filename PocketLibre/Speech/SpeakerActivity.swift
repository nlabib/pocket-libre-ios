/// Turns how likely each person is to be talking, every hundredth of a second,
/// into who talks when.
struct SpeakerActivity {
    static let people = 8
    private static let framesPerStep = 10               // a tenth of a second
    private static let shortest = 0.3

    private var sums = [Float](repeating: 0, count: people)
    private var frames = 0
    /// Who talks loudest in each step; nil when nobody does.
    private var steps: [Int?] = []

    /// - probabilities: `people` values for each hundredth of a second.
    mutating func add(_ probabilities: [Float]) {
        for frame in stride(from: 0, to: probabilities.count - Self.people + 1, by: Self.people) {
            for person in 0..<Self.people { sums[person] += probabilities[frame + person] }
            frames += 1
            if frames == Self.framesPerStep { finishStep() }
        }
    }

    private mutating func finishStep() {
        let most = sums.indices.max { sums[$0] < sums[$1] }!
        steps.append(sums[most] > 0.5 * Float(frames) ? most : nil)
        sums = [Float](repeating: 0, count: Self.people)
        frames = 0
    }

    func turns() -> [SpeakerTurn] {
        var turns: [SpeakerTurn] = []
        let length = Double(Self.framesPerStep) / 100
        for (index, speaker) in steps.enumerated() {
            guard let speaker else { continue }
            let start = Double(index) * length, end = Double(index + 1) * length
            if let last = turns.last, last.speaker == speaker, start - last.end < length / 2 {
                turns[turns.count - 1].end = end
            } else {
                turns.append(SpeakerTurn(start: start, end: end, speaker: speaker))
            }
        }
        return SpeakerGrouping.joined(turns.filter { $0.end - $0.start >= Self.shortest - 0.001 })
    }
}
