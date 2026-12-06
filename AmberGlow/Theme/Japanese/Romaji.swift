import Foundation

/// Japanese spelt in Latin letters, turned into kana as it is typed: `nihongo` is にほんご
/// by the time the last key is down. The spellings are the ones every romaji keyboard
/// takes — Hepburn's shi and tsu beside the older si and tu — with a doubled consonant
/// for the small っ, x or l before a kana for its small form, and - for the long mark.
enum Romaji {
    /// What has been typed: the kana it has become, and the letters still waiting to.
    struct Buffer: Equatable {
        var kana = ""
        var pending = ""
        /// Whether the n that is waiting is the second of a pair. The pair is already ん;
        /// the second is kept in case a vowel makes it な — konnichiha is こんにちは — and
        /// is let go of if nothing does, so that hon and honn are both ほん.
        private var spareN = false

        var isEmpty: Bool { kana.isEmpty && pending.isEmpty }

        mutating func type(_ letter: Character) {
            pending.append(letter)
            while !pending.isEmpty {
                if let kana = Romaji.table[pending] {
                    self.kana += kana
                    pending = ""
                    spareN = false
                } else if Romaji.prefixes.contains(pending), !(spareN && pending.count == 2 && pending.last != "y") {
                    // Could still become something: kya is on its way after ky.
                    break
                } else if pending.count >= 2, let first = pending.first {
                    let second = pending[pending.index(after: pending.startIndex)]
                    if first == "n" {
                        // n before anything that is not a vowel or y is ん.
                        if !spareN { kana += "ん" }
                        pending.removeFirst()
                        spareN = second == "n" && !spareN
                    } else if (first == second && Romaji.consonants.contains(first)) || (first == "t" && second == "c") {
                        // A doubled consonant is the small っ, and so is the t of tch.
                        kana += "っ"
                        pending.removeFirst()
                    } else {
                        kana.append(pending.removeFirst())
                    }
                } else {
                    // A lone letter that starts nothing: it goes in as it is.
                    kana.append(pending.removeFirst())
                }
            }
        }

        /// The letters still waiting, made what they would be if nothing followed: a last
        /// n is ん, and anything else stands as typed.
        mutating func settle() {
            if pending == "n" { if !spareN { kana += "ん" } } else { kana += pending }
            pending = ""
            spareN = false
        }

        /// Takes back a letter if one is waiting, and a kana otherwise.
        mutating func backspace() {
            if !pending.isEmpty { pending.removeLast() } else if !kana.isEmpty { kana.removeLast() }
            spareN = false
        }
    }

    /// Hiragana as katakana. The two run in step sixty code points apart.
    static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x3041...0x3096).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x60)! : scalar
        }))
    }

    static let consonants = Set("bcdfghjklmpqrstvwxyz")

    static let table: [String: String] = {
        var table: [String: String] = ["-": "ー", "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お"]
        let vowels = ["a", "i", "u", "e", "o"]
        func row(_ lead: String, _ kana: String) {
            for (vowel, k) in zip(vowels, kana.split(separator: " ")) where k != "_" {
                table[lead + vowel] = String(k)
            }
        }
        row("k", "か き く け こ"); row("g", "が ぎ ぐ げ ご")
        row("s", "さ し す せ そ"); row("z", "ざ じ ず ぜ ぞ")
        row("t", "た ち つ て と"); row("d", "だ ぢ づ で ど")
        row("n", "な に ぬ ね の"); row("h", "は ひ ふ へ ほ")
        row("b", "ば び ぶ べ ぼ"); row("p", "ぱ ぴ ぷ ぺ ぽ")
        row("m", "ま み む め も"); row("r", "ら り る れ ろ")
        row("y", "や _ ゆ いぇ よ"); row("w", "わ うぃ _ うぇ を")
        row("f", "ふぁ ふぃ ふ ふぇ ふぉ"); row("v", "ゔぁ ゔぃ ゔ ゔぇ ゔぉ")
        row("j", "じゃ じ じゅ じぇ じょ")
        row("sh", "しゃ し しゅ しぇ しょ"); row("ch", "ちゃ ち ちゅ ちぇ ちょ")
        row("ts", "つぁ つぃ つ つぇ つぉ")
        row("th", "てゃ てぃ てゅ てぇ てょ"); row("dh", "でゃ でぃ でゅ でぇ でょ")
        row("x", "ぁ ぃ ぅ ぇ ぉ"); row("l", "ぁ ぃ ぅ ぇ ぉ")
        // The palatal rows: a consonant, y, and the vowel — きゃ, きゅ, きょ.
        for (lead, kana) in [("k", "き"), ("g", "ぎ"), ("s", "し"), ("z", "じ"), ("j", "じ"),
                             ("t", "ち"), ("c", "ち"), ("d", "ぢ"), ("n", "に"), ("h", "ひ"),
                             ("b", "び"), ("p", "ぴ"), ("m", "み"), ("r", "り")] {
            row(lead + "y", ["ゃ", "ぃ", "ゅ", "ぇ", "ょ"].map { kana + $0 }.joined(separator: " "))
        }
        row("xy", "ゃ _ ゅ _ ょ"); row("ly", "ゃ _ ゅ _ ょ")
        for small in ["xtu", "xtsu", "ltu", "ltsu"] { table[small] = "っ" }
        table["xwa"] = "ゎ"; table["lwa"] = "ゎ"
        table["n'"] = "ん"; table["xn"] = "ん"
        return table
    }()

    /// Every beginning of a spelling, short of the whole of it — what is worth waiting on.
    static let prefixes: Set<String> = {
        var prefixes = Set<String>()
        for key in table.keys {
            var prefix = key
            prefix.removeLast()
            while !prefix.isEmpty {
                prefixes.insert(prefix)
                prefix.removeLast()
            }
        }
        return prefixes
    }()
}
