import Foundation

/// Combines two transcripts of the same few seconds.
///
/// The Bangla + English model hears both languages and writes each in its own
/// script, but spells English by ear ("gonno", "amerikan"). The multilingual
/// model writes excellent English and garbles Bangla. So: keep the first
/// model's Bangla words, and take the English around them from the second.
enum TranscriptMerger {
    /// How much of the text is in Latin letters, by words. Decides whether a
    /// piece is worth a second listen for its English.
    static func englishShare(_ text: String) -> Double {
        let words = tokens(text)
        guard !words.isEmpty else { return 0 }
        return Double(words.filter { !Banglish.containsBangla($0) }.count) / Double(words.count)
    }

    /// Whether a piece is worth a second listen by the English model: it's at
    /// least half English, or the first model wasn't sure what it heard.
    static func needsEnglish(_ heard: Heard) -> Bool {
        englishShare(heard.text) >= 0.5 || heard.confidence < -0.45
    }

    /// The final text for a piece both models listened to, or nil to leave it out.
    static func choose(mixed: Heard, english: Heard?, seconds: Double) -> String? {
        guard let english, !SpeechText.isLoop(english.text) else {
            return isReliable(mixed, seconds: seconds) ? mixed.text : nil
        }
        // Sure English over an unsure first model: English that it wrote as Bangla sounds.
        let words = tokens(english.text).count
        if english.confidence > -0.35, mixed.confidence < -0.45, words >= 3 || english.confidence > -0.2 {
            return english.text
        }
        if let merged = merge(mixed: mixed.text, english: english.text) {
            return english.confidence > -0.9 || isReliable(mixed, seconds: seconds) ? merged : nil
        }
        // They disagree completely: believe the surer one, if either is sure.
        if english.confidence > -0.45, words >= 3 { return keepingBangla(of: mixed, with: english.text) }
        return isReliable(mixed, seconds: seconds) ? mixed.text : nil
    }

    /// The English, plus any sure stretch of Bangla from the first model, in the
    /// order they were said.
    private static func keepingBangla(of mixed: Heard, with english: String) -> String {
        let words = tokens(mixed.text)
        let bangla = words.indices.filter { Banglish.containsBangla(words[$0]) }
        guard mixed.confidence > -0.3, bangla.count >= 3, let first = bangla.first, let last = bangla.last else { return english }
        let stretch = words[first...last].joined(separator: " ")
        return first + last < words.count ? stretch + " " + english : english + " " + stretch
    }

    /// Whether to keep the first model's words with nothing to back them up.
    /// A click or a cough makes it write a word or two it isn't sure of.
    static func isReliable(_ heard: Heard, seconds: Double) -> Bool {
        !SpeechText.isLoop(heard.text) && heard.confidence > (seconds < 1.5 ? -0.35 : -0.6)
    }

    /// nil if the two have too little in common to combine.
    static func merge(mixed: String, english: String) -> String? {
        let a = tokens(mixed), b = tokens(english)
        guard !b.isEmpty else { return nil }
        // One Bangla word alone in an English sentence is nearly always the first
        // model writing an English word it heard ("আমি sorry" for "I am sorry").
        let isBangla = a.indices.map { i in
            Banglish.containsBangla(a[i])
                && ((i > 0 && Banglish.containsBangla(a[i - 1])) || (i + 1 < a.count && Banglish.containsBangla(a[i + 1])))
        }
        // The second model wrote something unrelated (it can, on Bangla): keep the first.
        let pairs = align(a, b)
        let latin = a.indices.filter { !Banglish.containsBangla(a[$0]) }
        let matched = pairs.filter { pair in
            guard let i = pair.a, let j = pair.b, !Banglish.containsBangla(a[i]) else { return false }
            return distance(skeleton(a[i]), skeleton(b[j])) < 0.5
        }
        guard Double(matched.count) >= Double(latin.count) * 0.5 else { return nil }

        var out: [String] = []
        for (index, pair) in pairs.enumerated() {
            switch (pair.a, pair.b) {
            case let (i?, j?): out.append(isBangla[i] ? a[i] : b[j])
            case let (i?, nil):
                // Bangla stays. An English word only the first model heard is usually a splinter.
                if isBangla[i] { out.append(a[i]) }
            case let (nil, j?):
                // Extra words next to Bangla are the second model's attempt at that Bangla.
                let before = pairs[..<index].last { $0.a != nil }?.a
                let after = pairs[(index + 1)...].first { $0.a != nil }?.a
                let nearBangla = [before, after].contains { $0.map { isBangla[$0] } ?? false }
                if !nearBangla { out.append(b[j]) }
            default: break
            }
        }
        return out.joined(separator: " ")
    }

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    // MARK: - Alignment

    private struct Pair { var a: Int?; var b: Int? }

    /// Lines the two word lists up, matching words that sound alike.
    private static func align(_ a: [String], _ b: [String]) -> [Pair] {
        let x = a.map { Banglish.containsBangla($0) ? skeleton(Banglish.romanize($0)) : skeleton($0) }
        let y = b.map(skeleton)
        let gap = 0.6
        var cost = [[Double]](repeating: [Double](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in 0...x.count { cost[i][0] = Double(i) * gap }
        for j in 0...y.count { cost[0][j] = Double(j) * gap }
        if !x.isEmpty, !y.isEmpty {
            for i in 1...x.count {
                for j in 1...y.count {
                    cost[i][j] = min(cost[i - 1][j - 1] + distance(x[i - 1], y[j - 1]),
                                     cost[i - 1][j] + gap, cost[i][j - 1] + gap)
                }
            }
        }
        var pairs: [Pair] = []
        var i = x.count, j = y.count
        while i > 0 || j > 0 {
            if i > 0, j > 0, abs(cost[i][j] - (cost[i - 1][j - 1] + distance(x[i - 1], y[j - 1]))) < 1e-9 {
                pairs.append(Pair(a: i - 1, b: j - 1)); i -= 1; j -= 1
            } else if i > 0, abs(cost[i][j] - (cost[i - 1][j] + gap)) < 1e-9 {
                pairs.append(Pair(a: i - 1, b: nil)); i -= 1
            } else {
                pairs.append(Pair(a: nil, b: j - 1)); j -= 1
            }
        }
        return pairs.reversed()
    }

    /// Letters only, with ones that sound alike made the same.
    private static func skeleton(_ word: String) -> [Character] {
        let same: [Character: Character] = ["c": "k", "q": "k", "z": "s", "y": "i", "w": "u", "v": "b", "e": "i", "o": "a", "u": "a"]
        var out: [Character] = []
        for ch in word.lowercased() where ch.isLetter || ch.isNumber {
            let c = same[ch] ?? ch
            if out.last != c { out.append(c) }
        }
        return out
    }

    /// 0 for the same word, 1 for nothing in common.
    private static func distance(_ a: [Character], _ b: [Character]) -> Double {
        if a == b { return 0 }
        guard !a.isEmpty, !b.isEmpty else { return 1 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let up = row[j]
                row[j] = min(up + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = up
            }
        }
        return Double(row[b.count]) / Double(max(a.count, b.count))
    }
}
