import Combine
import Foundation

/// What a board that is chosen from, rather than typed straight in, keeps before it
/// becomes text. Zhuyin and Japanese are both typed by sound into the board's strip and
/// picked from what the sounds could be written as; the board drives either the same way.
@MainActor
protocol CandidateComposing: AnyObject {
    var isComposing: Bool { get }
    /// The likeliest way to write the whole composition first, then the others.
    var candidates: [ComposerCandidate] { get }
    /// What is still being spelt, shown fainter after the first candidate.
    var trailing: String { get }
    /// A key. Returns text that has to go into the field now, if any.
    @discardableResult func type(_ symbol: Character) -> String?
    /// Space. Returns what to type in, where it settles something.
    func space() -> String?
    func backspace()
    /// Takes a candidate: returns its text and lets go of what it wrote.
    func choose(_ candidate: ComposerCandidate) -> String
    /// Everything composed, as it should go in when another key ends it.
    func commitAll() -> String?
    func reset()
}

/// Japanese being typed in romaji: the kana the letters have become, and what those
/// kana could be written as. Like `ZhuyinComposer`, nothing reaches the field until it
/// is chosen, so it works the same in the app's fields and a web page's.
@MainActor
final class KanaComposer: ObservableObject, CandidateComposing {
    @Published private(set) var buffer = Romaji.Buffer()
    @Published private(set) var candidates: [ComposerCandidate] = []

    /// More kana than this and the leading words are let go of into the field.
    private static let maxKana = 24

    private var lexicon: ReadingLexicon { .japanese }
    private var lookup: KanaConversion.Lookup {
        let lexicon = lexicon
        return KanaConversion.Lookup(
            top: { reading in lexicon.top(for: reading).map { ($0.value, $0.score) } },
            all: { reading in lexicon.entries(for: reading).map(\.value) })
    }

    var isComposing: Bool { !buffer.isEmpty }
    var trailing: String { buffer.pending }

    @discardableResult
    func type(_ symbol: Character) -> String? {
        buffer.type(symbol)
        var overflow: String?
        if buffer.kana.count > Self.maxKana, let first = KanaConversion.candidates(
            for: Array(buffer.kana), using: lookup).first(where: { $0.span < buffer.kana.count }) {
            // Too long for the strip: the leading word goes in as its likeliest writing.
            buffer.kana.removeFirst(first.span)
            overflow = first.value
        }
        refresh()
        return overflow
    }

    /// Space takes the likeliest writing of everything typed.
    func space() -> String? {
        buffer.settle()
        refresh()
        guard let first = candidates.first else { return nil }
        return choose(first)
    }

    func backspace() {
        buffer.backspace()
        refresh()
    }

    func choose(_ candidate: ComposerCandidate) -> String {
        buffer.settle()
        buffer.kana.removeFirst(min(candidate.span, buffer.kana.count))
        refresh()
        return candidate.value
    }

    /// Return, or any key that is not part of the word, puts in the kana as typed: only
    /// a choice turns them into kanji, since a guess the reader did not see is worse
    /// than the kana they did.
    func commitAll() -> String? {
        guard isComposing else { return nil }
        buffer.settle()
        let text = buffer.kana
        reset()
        return text
    }

    func reset() {
        buffer = Romaji.Buffer()
        candidates = []
    }

    private func refresh() {
        candidates = KanaConversion.candidates(for: Array(buffer.kana), using: lookup)
    }
}
