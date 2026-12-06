import Foundation

/// A way to write some of what is being composed: what it would type, and how much of
/// the composition — syllables of Zhuyin, kana of Japanese — choosing it uses up.
struct ComposerCandidate: Hashable {
    var value: String
    var span: Int
}

/// What the keyboard knows of Japanese: every reading and the words it can be, and how
/// readily one kind of word follows another. Both come from Mozc's open dictionary by
/// way of `Tools/japanese-lexicon.py`, in an asset pack — see `KeyboardWordLists`.
final class JapaneseDictionary: @unchecked Sendable {
    /// One word: how it is written, what it costs to use (less is commoner), and the
    /// kind of word it is on its left and on its right, which is what decides how well
    /// it sits beside its neighbours.
    struct Word {
        var surface: String
        var cost: Int
        var left: Int
        var right: Int
    }

    /// The dictionary in use. Empty until its asset pack is on the device.
    nonisolated(unsafe) static var shared = JapaneseDictionary(words: Data(), connections: Data())

    private let lexicon: ReadingLexicon
    private let connections: Data
    private let kinds: Int
    /// What a kana no word accounts for is taken to be: a plain noun.
    let unknownKind: Int

    init(words: Data, connections: Data) {
        lexicon = ReadingLexicon(data: words)
        func header(_ index: Int) -> Int {
            guard connections.count >= 4 else { return 0 }
            return Int(connections.withUnsafeBytes {
                UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
            })
        }
        let kinds = header(0)
        // A table that is not the size it says it is is not used at all.
        if kinds > 0, connections.count == 4 + kinds * kinds * 2 {
            self.connections = connections
            self.kinds = kinds
            unknownKind = header(1)
        } else {
            self.connections = Data()
            self.kinds = 0
            unknownKind = 0
        }
    }

    var isEmpty: Bool { lexicon.isEmpty || kinds == 0 }

    func words(for reading: String) -> [Word] {
        lexicon.fields(for: reading).compactMap { field in
            let parts = field.split(separator: " ")
            guard parts.count == 4, let cost = Int(parts[1]),
                  let left = Int(parts[2]), let right = Int(parts[3]) else { return nil }
            return Word(surface: String(parts[0]), cost: cost, left: left, right: right)
        }
    }

    /// What it costs for a word whose left side is `next` to follow one whose right
    /// side is `previous`. Kind 0 is the edge of the sentence, either end.
    func connection(from previous: Int, to next: Int) -> Int {
        guard previous < kinds, next < kinds else { return 0 }
        return Int(connections.withUnsafeBytes {
            Int16(littleEndian: $0.loadUnaligned(fromByteOffset: 4 + (previous * kinds + next) * 2,
                                                 as: Int16.self))
        })
    }
}

/// Kana turned into the words they spell. Japanese is written without spaces and most
/// of it in kanji, so a run of kana has to be both cut into words and each word given
/// its characters. Every cut and every word is tried: a path through them costs the sum
/// of its words and of each word following the one before, and the cheapest is kept.
/// It is the method Mozc's own converter uses, on Mozc's own figures.
enum KanaConversion {
    /// The longest word looked for, in kana.
    static let maxWord = 12
    /// What an unaccounted-for kana costs: enough that any real word is preferred.
    private static let unknownCost = 12_000

    /// Where a path stands after some word: its total so far, and how it got here.
    private struct Step {
        var cost: Int
        var from: Int
        var previousKind: Int
        var surface: String
    }

    /// The likeliest way to write the whole run.
    static func sentence(_ kana: [Character], using dictionary: JapaneseDictionary) -> String {
        let n = kana.count
        guard n > 0 else { return "" }
        // For each place in the run, the cheapest path ending there in each kind of
        // word: what follows cares only about the kind it follows.
        var ends: [[Int: Step]] = Array(repeating: [:], count: n + 1)
        ends[0][0] = Step(cost: 0, from: 0, previousKind: 0, surface: "")
        for end in 1...n {
            for start in max(0, end - maxWord)..<end where !ends[start].isEmpty {
                let reading = String(kana[start..<end])
                var words = dictionary.words(for: reading)
                if words.isEmpty, end - start == 1 {
                    // A kana the list has nothing for stands as itself, at a price, so
                    // there is always some way through.
                    words = [.init(surface: reading, cost: unknownCost,
                                   left: dictionary.unknownKind, right: dictionary.unknownKind)]
                }
                for word in words {
                    var best: Step?
                    for (kind, step) in ends[start] {
                        let cost = step.cost + dictionary.connection(from: kind, to: word.left) + word.cost
                        if best == nil || cost < best!.cost {
                            best = Step(cost: cost, from: start, previousKind: kind, surface: word.surface)
                        }
                    }
                    guard let best else { continue }
                    if let standing = ends[end][word.right], standing.cost <= best.cost { continue }
                    ends[end][word.right] = best
                }
            }
        }
        // The cheapest ending, counting what it costs to end a sentence there.
        guard var kind = ends[n].min(by: {
            $0.value.cost + dictionary.connection(from: $0.key, to: 0)
                < $1.value.cost + dictionary.connection(from: $1.key, to: 0)
        })?.key else { return String(kana) }
        var words: [String] = []
        var end = n
        while end > 0, let step = ends[end][kind] {
            words.append(step.surface)
            end = step.from
            kind = step.previousKind
        }
        return words.reversed().joined()
    }

    /// What to offer: the likeliest sentence, then every word the leading kana spell,
    /// longest first and commonest first among those, and last the kana themselves, as
    /// hiragana and as katakana.
    static func candidates(for kana: [Character], using dictionary: JapaneseDictionary) -> [ComposerCandidate] {
        guard !kana.isEmpty else { return [] }
        var list: [ComposerCandidate] = []
        var seen = Set<String>()
        func add(_ value: String, _ span: Int) {
            guard !value.isEmpty, seen.insert("\(span) \(value)").inserted else { return }
            list.append(ComposerCandidate(value: value, span: span))
        }
        let whole = String(kana)
        add(sentence(kana, using: dictionary), kana.count)
        for length in stride(from: min(kana.count, maxWord), through: 1, by: -1) {
            // As the first word of a sentence, which is where it would be going.
            let words = dictionary.words(for: String(kana[..<length]))
                .map { ($0.surface, $0.cost + dictionary.connection(from: 0, to: $0.left)) }
                .sorted { $0.1 < $1.1 }
            for (surface, _) in words { add(surface, length) }
            if list.count > 120 { break }
        }
        add(whole, kana.count)
        add(Romaji.katakana(whole), kana.count)
        return list
    }
}
