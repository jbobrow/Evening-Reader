import Foundation

/// A way to write some of what is being composed: what it would type, and how much of
/// the composition — syllables of Zhuyin, kana of Japanese — choosing it uses up.
struct ComposerCandidate: Hashable {
    var value: String
    var span: Int
}

/// Kana turned into the words they spell. Japanese is written without spaces and most
/// of it in kanji, so a run of kana has to be both cut into words and each word given
/// its characters: every cut is tried, each word scored by how common the list says it
/// is, and the cut with the best total kept.
enum KanaConversion {
    /// The longest word looked for, in kana.
    static let maxWord = 12

    /// What a reading can be written as, likeliest first, and how likely the first is —
    /// asked of the word list.
    struct Lookup {
        var top: (String) -> (value: String, score: Double)?
        var all: (String) -> [String]
    }

    /// The likeliest way to write the whole run.
    static func sentence(_ kana: [Character], using lookup: Lookup) -> String {
        let n = kana.count
        guard n > 0 else { return "" }
        var best = [Double](repeating: -.infinity, count: n + 1)
        var back = [(from: Int, value: String)?](repeating: nil, count: n + 1)
        best[0] = 0
        for end in 1...n {
            for start in max(0, end - maxWord)..<end where best[start] > -.infinity {
                let reading = String(kana[start..<end])
                var word: (value: String, score: Double)?
                if let found = lookup.top(reading) {
                    word = found
                } else if end - start == 1 {
                    // A kana the list has nothing for stands as itself, at a price, so
                    // there is always some way through.
                    word = (reading, -20)
                }
                guard let word, best[start] + word.score > best[end] else { continue }
                best[end] = best[start] + word.score
                back[end] = (start, word.value)
            }
        }
        var words: [String] = []
        var end = n
        while end > 0, let step = back[end] {
            words.append(step.value)
            end = step.from
        }
        return words.reversed().joined()
    }

    /// What to offer: the likeliest sentence, then every word the leading kana spell,
    /// longest first, and last the kana themselves, as hiragana and as katakana.
    static func candidates(for kana: [Character], using lookup: Lookup) -> [ComposerCandidate] {
        guard !kana.isEmpty else { return [] }
        var list: [ComposerCandidate] = []
        var seen = Set<String>()
        func add(_ value: String, _ span: Int) {
            guard !value.isEmpty, seen.insert("\(span) \(value)").inserted else { return }
            list.append(ComposerCandidate(value: value, span: span))
        }
        let whole = String(kana)
        add(sentence(kana, using: lookup), kana.count)
        for length in stride(from: min(kana.count, maxWord), through: 1, by: -1) {
            for value in lookup.all(String(kana[..<length])) { add(value, length) }
            if list.count > 120 { break }
        }
        add(whole, kana.count)
        add(Romaji.katakana(whole), kana.count)
        return list
    }
}
