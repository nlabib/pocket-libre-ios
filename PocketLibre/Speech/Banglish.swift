import Foundation

/// Writes Bangla script the way people type it in English letters:
/// "আপনি কেমন আছেন?" becomes "Aapni kemon achen?".
///
/// Three steps per word: a list of everyday words with their usual spelling,
/// a list of English loanwords ("মিটিং" becomes "meeting", "অফিসে" becomes
/// "office e"), then sound rules for everything else. Text that's already in
/// Latin letters passes through untouched.
enum Banglish {
    /// True if the text has any Bangla letters in it.
    static func containsBangla(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0980...0x09FF).contains($0.value) }
    }

    static func romanize(_ text: String) -> String {
        guard containsBangla(text) else { return text }
        var out = ""
        var word: [Unicode.Scalar] = []
        func flush() {
            guard !word.isEmpty else { return }
            out += romanizeWord(word)
            word.removeAll()
        }
        for scalar in normalized(text) {
            switch scalar.value {
            case 0x09E6...0x09EF:                       // digits ০–৯
                flush()
                out.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x09E6 + 0x30)!)
            case 0x0964, 0x0965:                        // danda
                flush()
                out += "."
            case 0x09F3:                                // ৳
                flush()
                out += " taka"
            case 0x0980...0x09FF:
                word.append(scalar)
            default:
                flush()
                out.unicodeScalars.append(scalar)
            }
        }
        flush()
        return sentenceCased(out)
    }

    // MARK: - Words

    private static func romanizeWord(_ scalars: [Unicode.Scalar]) -> String {
        let key = string(scalars)
        if let known = BanglishLexicon.common[key] { return known }
        if let english = BanglishLexicon.english[key] { return english }
        // An everyday or English word with a Bangla ending: অফিসে, মিটিংটা, ফোনের.
        for (ending, latin) in BanglishLexicon.endings {
            if let stem = dropping(ending, from: scalars), let english = BanglishLexicon.english[stem] {
                return english + " " + latin
            }
        }
        for (ending, latin) in BanglishLexicon.particles {
            if let stem = dropping(ending, from: scalars), let known = BanglishLexicon.common[stem] {
                return known + latin
            }
        }
        return soundOut(scalars)
    }

    /// The word without this ending, or nil if it doesn't end that way. Compares
    /// scalars, because a vowel sign is part of the letter before it to `hasSuffix`.
    private static func dropping(_ ending: String, from scalars: [Unicode.Scalar]) -> String? {
        let tail = Array(ending.unicodeScalars)
        guard scalars.count > tail.count, Array(scalars.suffix(tail.count)) == tail else { return nil }
        return string(Array(scalars.dropLast(tail.count)))
    }

    // MARK: - Sound rules

    private struct Unit {
        var consonants: [UInt32] = []
        /// nil means the unwritten "o" that follows a bare consonant.
        var vowel: String?
        /// A hasanta with nothing after it: no vowel at all.
        var silent = false
        /// Sounds after the vowel: ং.
        var tail = ""
        var independent: Bool { consonants.isEmpty }
    }

    private static let consonants: [UInt32: String] = [
        0x0995: "k", 0x0996: "kh", 0x0997: "g", 0x0998: "gh", 0x0999: "ng",
        0x099A: "ch", 0x099B: "ch", 0x099C: "j", 0x099D: "jh", 0x099E: "n",
        0x099F: "t", 0x09A0: "th", 0x09A1: "d", 0x09A2: "dh", 0x09A3: "n",
        0x09A4: "t", 0x09A5: "th", 0x09A6: "d", 0x09A7: "dh", 0x09A8: "n",
        0x09AA: "p", 0x09AB: "f", 0x09AC: "b", 0x09AD: "bh", 0x09AE: "m",
        0x09AF: "j", 0x09B0: "r", 0x09B2: "l", 0x09B6: "sh", 0x09B7: "sh",
        0x09B8: "sh", 0x09B9: "h", 0x09DC: "r", 0x09DD: "rh", 0x09DF: "y",
        0x09F0: "r", 0x09F1: "w",
    ]
    private static let vowels: [UInt32: String] = [
        0x0985: "o", 0x0986: "a", 0x0987: "i", 0x0988: "i", 0x0989: "u", 0x098A: "u",
        0x098B: "ri", 0x098F: "e", 0x0990: "oi", 0x0993: "o", 0x0994: "ou",
    ]
    private static let vowelSigns: [UInt32: String] = [
        0x09BE: "a", 0x09BF: "i", 0x09C0: "i", 0x09C1: "u", 0x09C2: "u", 0x09C3: "ri",
        0x09C7: "e", 0x09C8: "oi", 0x09CB: "o", 0x09CC: "ou",
    ]
    private static let hasanta: UInt32 = 0x09CD
    private static let ya: UInt32 = 0x09AF, ba: UInt32 = 0x09AC, yya: UInt32 = 0x09DF

    private static func soundOut(_ scalars: [Unicode.Scalar]) -> String {
        let units = parse(scalars)
        var out = ""
        // Whether the sound just written ended in a vowel, which decides
        // whether the next bare consonant keeps its "o" (আপনি is apni, not aponi).
        var afterVowel = false

        for (index, unit) in units.enumerated() {
            if unit.independent {
                out += (unit.vowel ?? "") + unit.tail
                afterVowel = unit.tail.isEmpty && unit.vowel != nil
                continue
            }
            let first = out.isEmpty
            let last = index == units.count - 1
            // ওয়া is said "wa": খাওয়া khawa, দেওয়া dewa.
            if unit.consonants == [yya], unit.vowel == "a", index > 0,
               units[index - 1].independent, units[index - 1].vowel == "o", out.hasSuffix("o"), out.count > 1 {
                out.removeLast()
                out += "wa" + unit.tail
                afterVowel = unit.tail.isEmpty
                continue
            }

            var (sound, doubled) = cluster(unit.consonants, first: first)
            if first == false, afterVowel == false, doubled { sound = cluster(unit.consonants, first: true).sound }
            out += sound

            if unit.silent {
                afterVowel = false
            } else if let vowel = unit.vowel {
                out += vowel + unit.tail
                afterVowel = unit.tail.isEmpty
            } else if !unit.tail.isEmpty {
                out += "o" + unit.tail
                afterVowel = false
            } else if keepsO(unit, at: index, in: units, first: first, last: last, afterVowel: afterVowel) {
                out += "o"
                afterVowel = true
            } else {
                afterVowel = false
            }
        }
        return out
    }

    /// Whether a bare consonant's unwritten "o" is spoken.
    private static func keepsO(_ unit: Unit, at index: Int, in units: [Unit],
                               first: Bool, last: Bool, afterVowel: Bool) -> Bool {
        if last {
            // Clusters need it (রক্ত rokto). A lone last consonant usually drops it
            // (কাজ kaj), except the verb endings in করব korbo, করল korlo, করত korto.
            if unit.consonants.count > 1 || first || !units[index - 1].tail.isEmpty { return true }
            guard let c = unit.consonants.first, [0x09AC, 0x09B2, 0x09A4].contains(c), index >= 2 else { return false }
            return !afterVowel
        }
        if first { return true }
        let next = units[index + 1]
        let nextIsOpen = !next.independent && next.consonants.count == 1
            && (next.vowel != nil || isVerbEnding(next, at: index + 1, in: units))
        return !(afterVowel && nextIsOpen && unit.consonants.count == 1)
    }

    /// The last letter of করব, বলব, আসত: spoken with "o", so the one before it isn't.
    private static func isVerbEnding(_ unit: Unit, at index: Int, in units: [Unit]) -> Bool {
        guard index == units.count - 1, index >= 2, unit.vowel == nil, !unit.silent, unit.tail.isEmpty,
              units[index - 1].vowel == nil, let c = unit.consonants.first else { return false }
        // সকল is shokol but হাসল is hashlo: "l" only counts after a written vowel.
        return c == 0x09AC || (c == 0x09B2 && units[index - 2].vowel != nil)
    }

    private static func parse(_ scalars: [Unicode.Scalar]) -> [Unit] {
        var units: [Unit] = []
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            if v == 0x09CE {                            // ৎ
                units.append(Unit(consonants: [0x09A4], silent: true))
                i += 1
            } else if consonants[v] != nil {
                var unit = Unit(consonants: [v])
                i += 1
                while i < scalars.count, scalars[i].value == hasanta {
                    if i + 1 < scalars.count, consonants[scalars[i + 1].value] != nil {
                        unit.consonants.append(scalars[i + 1].value)
                        i += 2
                    } else {
                        unit.silent = true
                        i += 1
                    }
                }
                if i < scalars.count, let sign = vowelSigns[scalars[i].value] {
                    unit.vowel = sign
                    i += 1
                }
                units.append(unit)
            } else if let vowel = vowels[v] {
                units.append(Unit(vowel: vowel))
                i += 1
            } else if v == 0x0982, !units.isEmpty {     // ং
                units[units.count - 1].tail += "ng"
                i += 1
            } else {
                // ঁ, ঃ and stray signs aren't spelled.
                if let sign = vowelSigns[v] { units.append(Unit(vowel: sign)) }
                i += 1
            }
        }
        return units
    }

    /// The spelling of a consonant or a joined cluster, and whether the
    /// spelling doubles a letter because of a silent য or ব.
    private static func cluster(_ letters: [UInt32], first: Bool) -> (sound: String, doubled: Bool) {
        if letters.count == 1 { return (consonants[letters[0]] ?? "", false) }
        let key = letters.compactMap(Unicode.Scalar.init).map { String($0) }.joined(separator: "\u{09CD}")
        if let special = specialClusters[key] { return (first ? special.first : special.later, special.first != special.later) }

        var body = letters
        var glide = ""
        var doubles = false
        if body.last == ya {
            body.removeLast()
            if first { glide = "y" } else { doubles = body.count == 1 }
        } else if body.last == ba, body.count >= 2, ![0x09AE, 0x09AC, 0x09B0, 0x09B2].contains(body[body.count - 2]) {
            body.removeLast()                           // silent ব: স্বামী shami, বিশ্ব bissho
            doubles = !first && body.count == 1
        }
        var sound = ""
        for (i, letter) in body.enumerated() {
            var s = consonants[letter] ?? ""
            if i + 1 < body.count {
                let next = body[i + 1]
                // স is a plain "s" before t, th, p, k, n, m, l, r.
                if letter == 0x09B8 { s = "s" }
                if letter == 0x0999 { s = next == 0x0995 || next == 0x0996 ? "n" : "ng" }
                if letter == next, s.count > 1 { s = String(s.first!) }
                if letter == 0x0999, next == 0x0997 { sound += "ng"; continue }
            }
            if letter == 0x0997, i > 0, body[i - 1] == 0x0999 { continue }  // ঙ্গ is just "ng"
            sound += s
        }
        if doubles, let c = sound.first { sound = String(c) + sound }
        return (sound + glide, doubles)
    }

    private static let specialClusters: [String: (first: String, later: String)] = [
        "ক্ষ": ("kh", "kkh"), "ক্ষ্ম": ("kh", "kkh"), "জ্ঞ": ("g", "gg"), "হ্ন": ("n", "nh"), "হ্ম": ("m", "mm"),
        "ত্ত্ব": ("t", "tt"), "শ্র": ("sr", "sr"), "স্র": ("sr", "sr"), "হ্য": ("hy", "jjh"),
        "চ্ছ": ("ch", "cch"), "চ্চ": ("ch", "cch"), "স্থ": ("sth", "sth"), "দ্ধ": ("ddh", "ddh"),
        "ত্থ": ("th", "tth"), "ক্স": ("x", "x"), "স্য": ("s", "ss"), "শ্য": ("sh", "ssh"), "ষ্য": ("sh", "ssh"),
        "ষ্ণ": ("shn", "shn"), "ত্ম": ("t", "tt"),
    ]

    // MARK: - Text helpers

    /// Joins the two-part spellings of ড়, ঢ়, য়, ো and ৌ, and drops invisible joiners.
    private static func normalized(_ text: String) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        for s in text.unicodeScalars {
            switch (out.last?.value, s.value) {
            case (_, 0x200C), (_, 0x200D): continue
            case (0x09A1, 0x09BC): out[out.count - 1] = "\u{09DC}"
            case (0x09A2, 0x09BC): out[out.count - 1] = "\u{09DD}"
            case (0x09AF, 0x09BC): out[out.count - 1] = "\u{09DF}"
            case (_, 0x09BC): continue
            case (0x09C7, 0x09BE): out[out.count - 1] = "\u{09CB}"
            case (0x09C7, 0x09D7): out[out.count - 1] = "\u{09CC}"
            default: out.append(s)
            }
        }
        return out
    }

    static func key(_ word: String) -> String { string(normalized(word)) }

    private static func string(_ scalars: [Unicode.Scalar]) -> String {
        String(String.UnicodeScalarView(scalars))
    }

    /// Bangla has no capitals, so add them at the start and after . ? !
    private static func sentenceCased(_ text: String) -> String {
        var out = ""
        var start = true
        for ch in text {
            if start, ch.isLetter {
                out += ch.uppercased()
                start = false
            } else {
                out.append(ch)
                if ".?!".contains(ch) { start = true } else if ch.isNumber { start = false }
            }
        }
        return out
    }
}
