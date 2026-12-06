import Foundation

/// How keys join into letters, for the scripts that are typed in pieces.
///
/// A composer is told what stands before the caret and which key was pressed, and says
/// what to take back and what to type in its place. It keeps nothing between keys: the
/// field is the only record of what has been written, so a caret moved mid-word, or a
/// field changed by the page it is on, can never leave it believing something that is no
/// longer there.
enum AmberComposer {
    /// Take back `delete` characters before the caret, then type `insert`.
    struct Edit: Equatable {
        var delete: Int
        var insert: String
    }

    /// What a key does, after the text before the caret.
    static func type(_ key: String, after context: String, rule: String) -> Edit {
        switch rule {
        case "hangul":
            guard let last = context.last, let joined = Hangul.join(last, key) else {
                return Edit(delete: 0, insert: key)
            }
            return Edit(delete: 1, insert: joined)
        case "telex":
            let word = Telex.word(endOf: context)
            return change(from: word, to: Telex.type(key, after: word))
        default:
            return Edit(delete: 0, insert: key)
        }
    }

    /// What backspace does where it takes a piece rather than a letter, or nil where it
    /// should simply delete.
    static func backspace(after context: String, rule: String) -> Edit? {
        guard rule == "hangul", let last = context.last, let rest = Hangul.shorten(last) else {
            return nil
        }
        return Edit(delete: 1, insert: rest)
    }

    /// The least that turns one word into another: what they share at the front stays.
    private static func change(from old: String, to new: String) -> Edit {
        let shared = zip(old, new).prefix { $0 == $1 }.count
        return Edit(delete: old.count - shared, insert: String(new.dropFirst(shared)))
    }
}

// MARK: - Korean

/// Hangul is written in syllable blocks — a consonant, a vowel, and perhaps a consonant
/// or two beneath — and typed a jamo at a time. Each jamo joins the block before it if
/// it can; a vowel after a full block takes that block's last consonant with it.
private enum Hangul {
    static let leads = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    static let vowels = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    static let tails: [Character?] = [nil] + Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ")

    static let vowelPairs: [Character: (Character, Character)] = [
        "ㅘ": ("ㅗ", "ㅏ"), "ㅙ": ("ㅗ", "ㅐ"), "ㅚ": ("ㅗ", "ㅣ"), "ㅝ": ("ㅜ", "ㅓ"),
        "ㅞ": ("ㅜ", "ㅔ"), "ㅟ": ("ㅜ", "ㅣ"), "ㅢ": ("ㅡ", "ㅣ")
    ]
    static let tailPairs: [Character: (Character, Character)] = [
        "ㄳ": ("ㄱ", "ㅅ"), "ㄵ": ("ㄴ", "ㅈ"), "ㄶ": ("ㄴ", "ㅎ"), "ㄺ": ("ㄹ", "ㄱ"),
        "ㄻ": ("ㄹ", "ㅁ"), "ㄼ": ("ㄹ", "ㅂ"), "ㄽ": ("ㄹ", "ㅅ"), "ㄾ": ("ㄹ", "ㅌ"),
        "ㄿ": ("ㄹ", "ㅍ"), "ㅀ": ("ㄹ", "ㅎ"), "ㅄ": ("ㅂ", "ㅅ")
    ]

    private static func pair(_ a: Character, _ b: Character,
                             in pairs: [Character: (Character, Character)]) -> Character? {
        pairs.first { $0.value == (a, b) }?.key
    }

    private struct Block {
        var lead: Int
        var vowel: Int
        var tail: Int

        init?(_ character: Character) {
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
                  (0xAC00...0xD7A3).contains(scalar.value) else { return nil }
            let index = Int(scalar.value - 0xAC00)
            lead = index / 588
            vowel = index % 588 / 28
            tail = index % 28
        }

        init(lead: Int, vowel: Int, tail: Int = 0) {
            self.lead = lead; self.vowel = vowel; self.tail = tail
        }

        var character: Character {
            Character(UnicodeScalar(UInt32(0xAC00 + (lead * 21 + vowel) * 28 + tail))!)
        }
    }

    /// The block before the caret with a jamo joined to it — one block or two — or nil
    /// where the jamo simply follows it.
    static func join(_ last: Character, _ key: String) -> String? {
        guard key.count == 1, let jamo = key.first else { return nil }
        let keyVowel = vowels.firstIndex(of: jamo)
        let keyLead = leads.firstIndex(of: jamo)

        if let block = Block(last) {
            if let keyVowel {
                if block.tail == 0 {
                    // 고 + ㅏ → 과
                    guard let both = pair(vowels[block.vowel], jamo, in: vowelPairs),
                          let index = vowels.firstIndex(of: both) else { return nil }
                    return String(Block(lead: block.lead, vowel: index).character)
                }
                // 간 + ㅏ → 가나; 닭 + ㅏ → 달가. The consonant beneath goes with the vowel.
                guard let tail = tails[block.tail] else { return nil }
                let (kept, moved) = tailPairs[tail].map { (Optional($0.0), $0.1) } ?? (nil, tail)
                guard let lead = leads.firstIndex(of: moved) else { return nil }
                let keptIndex = kept.flatMap { tails.firstIndex(of: $0) } ?? 0
                let first = Block(lead: block.lead, vowel: block.vowel, tail: keptIndex)
                return String([first.character, Block(lead: lead, vowel: keyVowel).character])
            }
            guard keyLead != nil else { return nil }
            if block.tail == 0 {
                // 가 + ㄴ → 간. ㄸ, ㅃ and ㅉ never sit beneath.
                guard let index = tails.firstIndex(of: jamo) else { return nil }
                return String(Block(lead: block.lead, vowel: block.vowel, tail: index).character)
            }
            // 달 + ㄱ → 닭
            guard let tail = tails[block.tail], let both = pair(tail, jamo, in: tailPairs),
                  let index = tails.firstIndex(of: both) else { return nil }
            return String(Block(lead: block.lead, vowel: block.vowel, tail: index).character)
        }

        if let lead = leads.firstIndex(of: last), let keyVowel {
            // ㄱ + ㅏ → 가
            return String(Block(lead: lead, vowel: keyVowel).character)
        }
        if vowels.contains(last), keyVowel != nil, let both = pair(last, jamo, in: vowelPairs) {
            return String(both)
        }
        return nil
    }

    /// The block before the caret with its last jamo taken off, or nil where there is
    /// only one piece to it and backspace should take it whole.
    static func shorten(_ last: Character) -> String? {
        if let block = Block(last) {
            if let tail = tails[block.tail] {
                let kept = tailPairs[tail].flatMap { tails.firstIndex(of: $0.0) } ?? 0
                return String(Block(lead: block.lead, vowel: block.vowel, tail: kept).character)
            }
            if let (first, _) = vowelPairs[vowels[block.vowel]], let index = vowels.firstIndex(of: first) {
                return String(Block(lead: block.lead, vowel: index).character)
            }
            return String(leads[block.lead])
        }
        if let (first, _) = vowelPairs[last] { return String(first) }
        return nil
    }
}

// MARK: - Vietnamese

/// Telex types Vietnamese's marks with letter keys: a doubled a, e or o takes a
/// circumflex; w makes ă, ơ and ư; a doubled d is đ; and s, f, r, x and j put a tone on
/// the word, wherever in it the caret is — z takes it off. The same key again undoes it
/// and types the letter instead.
private enum Telex {
    private static let circumflex: Unicode.Scalar = "\u{302}"
    private static let breve: Unicode.Scalar = "\u{306}"
    private static let horn: Unicode.Scalar = "\u{31B}"
    private static let tones: [Character: Unicode.Scalar] = [
        "s": "\u{301}", "f": "\u{300}", "r": "\u{309}", "x": "\u{303}", "j": "\u{323}"
    ]

    /// One letter of a word, taken apart: its plain letter, the mark that makes it a
    /// different vowel, and its tone.
    private struct Letter {
        var base: Character
        var shape: Unicode.Scalar?
        var tone: Unicode.Scalar?

        init(_ character: Character) {
            let scalars = Array(String(character).decomposedStringWithCanonicalMapping.unicodeScalars)
            base = Character(scalars[0])
            for scalar in scalars.dropFirst() {
                if [Telex.circumflex, Telex.breve, Telex.horn].contains(scalar) { shape = scalar }
                else if Telex.tones.values.contains(scalar) { tone = scalar }
                else { base = character; shape = nil; tone = nil; return }
            }
        }

        var plain: Character { Character(base.lowercased()) }
        var isVowel: Bool { "aeiouy".contains(plain) }

        var character: Character {
            var scalars = String.UnicodeScalarView()
            scalars.append(contentsOf: base.unicodeScalars)
            if let shape { scalars.append(shape) }
            if let tone { scalars.append(tone) }
            return Character(String(scalars).precomposedStringWithCanonicalMapping)
        }
    }

    /// The letters at the end of the text: the word being typed.
    static func word(endOf context: String) -> String {
        String(context.reversed().prefix { $0.isLetter }.reversed().suffix(12))
    }

    static func type(_ key: String, after word: String) -> String {
        guard key.count == 1, let typed = key.first, !word.isEmpty || typed.lowercased() == "w" else {
            return word + key
        }
        var letters = word.map(Letter.init)
        let plain = Character(typed.lowercased())
        let cluster = vowels(in: letters)

        func literal() -> String { String(letters.map(\.character)) + key }

        switch plain {
        case "s", "f", "r", "x", "j":
            guard let tone = tones[plain], let at = toneSeat(in: letters, cluster) else { break }
            if letters[at].tone == tone {
                letters[at].tone = nil
                return literal()
            }
            for index in cluster { letters[index].tone = nil }
            letters[at].tone = tone
            return String(letters.map(\.character))

        case "z":
            guard let at = cluster.first(where: { letters[$0].tone != nil }) else { break }
            letters[at].tone = nil
            return String(letters.map(\.character))

        case "a", "e", "o":
            guard let at = cluster.last(where: { letters[$0].plain == plain }) else { break }
            if letters[at].shape == circumflex {
                letters[at].shape = nil
                return literal()
            }
            // One circumflex to a word: uô, iê, uyê — never two.
            guard !cluster.contains(where: { letters[$0].shape == circumflex }) else { break }
            letters[at].shape = circumflex
            return settled(letters)

        case "w":
            // Which vowels it would mark, and how.
            var marks: [(Int, Unicode.Scalar)] = []
            let plains = String(cluster.map { letters[$0].plain })
            if let range = plains.range(of: "uo") {
                // ươ: both, as in người. The u of quơ was never in the cluster.
                let first = cluster[plains.distance(from: plains.startIndex, to: range.lowerBound)]
                marks = [(first, horn), (first + 1, horn)]
            } else if let at = cluster.last(where: { letters[$0].plain == "a" }) {
                // mưa — the u takes it where ua ends the word; hoặc otherwise.
                let open = plains.hasSuffix("ua") && cluster.last == letters.count - 1
                marks = [open ? (at - 1, horn) : (at, breve)]
            } else if let at = cluster.last(where: { letters[$0].plain == "o" }) {
                marks = [(at, horn)]
            } else if let at = cluster.first(where: { letters[$0].plain == "u" }) {
                marks = [(at, horn)]
            } else if cluster.isEmpty {
                // w on its own is ư.
                return word + (typed.isUppercase ? "Ư" : "ư")
            } else {
                break
            }
            if marks.allSatisfy({ letters[$0.0].shape == $0.1 }) {
                for (index, _) in marks { letters[index].shape = nil }
                return literal()
            }
            for (index, shape) in marks { letters[index].shape = shape }
            return settled(letters)

        case "d":
            guard let first = letters.first else { break }
            if first.base == "đ" || first.base == "Đ" {
                guard letters.count == 1 else { break }
                letters[0].base = first.base == "Đ" ? "D" : "d"
                return literal()
            }
            guard first.plain == "d" else { break }
            letters[0].base = first.base == "D" ? "Đ" : "đ"
            return String(letters.map(\.character))

        default:
            break
        }
        // An ordinary letter. It may still move the tone: hoà, then n, is hoàn.
        return settled(letters + [Letter(typed)])
    }

    /// The word with its tone on the vowel it belongs on, now that the word has changed.
    private static func settled(_ word: [Letter]) -> String {
        var letters = word
        let cluster = vowels(in: letters)
        if let from = cluster.first(where: { letters[$0].tone != nil }),
           let to = toneSeat(in: letters, cluster), from != to {
            letters[to].tone = letters[from].tone
            letters[from].tone = nil
        }
        return String(letters.map(\.character))
    }

    /// Where the word's vowels are: its first run of them. The u of qu and the i of gi
    /// are part of the consonant, where a vowel follows.
    private static func vowels(in letters: [Letter]) -> [Int] {
        guard let start = letters.firstIndex(where: \.isVowel) else { return [] }
        var run = Array(letters[start...].prefix { $0.isVowel }.indices)
        if run.count > 1, start > 0 {
            let before = letters[start - 1].plain, first = letters[start].plain
            if (before == "q" && first == "u") || (before == "g" && first == "i") { run.removeFirst() }
        }
        return run
    }

    /// The vowel the tone sits on.
    private static func toneSeat(in letters: [Letter], _ cluster: [Int]) -> Int? {
        guard let last = cluster.last else { return nil }
        // A marked vowel takes it: ơ before any, then ê, â, ô and ă, then ư.
        if let at = cluster.last(where: { letters[$0].shape == horn && letters[$0].plain == "o" }) { return at }
        if let at = cluster.last(where: { letters[$0].shape == circumflex || letters[$0].shape == breve }) { return at }
        if let at = cluster.first(where: { letters[$0].shape == horn }) { return at }
        if cluster.count == 1 { return last }
        let closed = last < letters.count - 1
        if cluster.count == 2 {
            // toán, with a consonant after; hòa, mía, của without.
            return closed ? last : cluster[0]
        }
        // khuỷu, hoài: the middle of three.
        return cluster[1]
    }
}
