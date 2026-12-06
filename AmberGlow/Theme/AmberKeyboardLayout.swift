import UIKit

/// What one language brings to the board: its rows of letters and what a hold on each
/// offers. Everything else — the numbers and symbols, the edit strip, the bottom row —
/// is the board's own and the same in every language.
///
/// A layout is data, not code: a few hundred bytes of JSON in the bundle, read when its
/// language is first asked for. A language that is never switched on is never decoded.
struct AmberKeyboardLayout: Decodable, Equatable {
    /// The language, as a BCP 47 tag — also the file's name, `keyboard-<id>.json`.
    var id: String
    /// The language's name for itself, as a switcher would show it.
    var name: String
    /// Three rows, top to bottom — or four, for a script with more letters than three
    /// will hold: Thai, and the scripts of India. Shift and backspace flank the last.
    var letters: [[String]]
    /// What a hold on a letter offers, likeliest first, keyed by the lowercase letter.
    var accents: [String: [String]]
    /// What Shift turns a key into, where that is not simply its capital: Korean's
    /// doubled consonants. A script with no capitals and nothing here has no Shift key.
    var shift: [String: String]?
    /// The marks along the foot of the numbers and symbols, where the language has its
    /// own — Arabic's comma and question mark face the other way.
    var marks: [String]?
    /// How keys join into letters, for a script that is typed in pieces: "hangul" builds
    /// syllables from jamo, "telex" puts Vietnamese's marks on with letter keys, and "zhuyin" and "romaji"
    /// spell Chinese and Japanese by their sounds into the board's strip, to be chosen
    /// from there.
    var compose: String?
    /// The word list its keys are chosen from, where it has one — by its name in
    /// `KeyboardWordLists`. It is fetched when the language is first found wanted.
    var wordList: String?

    /// Casing is the language's own business: a Turkish i has a dotted capital.
    var locale: Locale { Locale(identifier: id) }

    /// The longest row, which is what a key's width is measured from.
    var columns: Int { letters.map(\.count).max() ?? 10 }

    func uppercased(_ key: String) -> String { key.uppercased(with: locale) }

    /// What a key types with Shift down.
    func shifted(_ key: String) -> String { shift?[key] ?? uppercased(key) }

    /// Whether Shift would change anything. Hebrew and Arabic have one case, and a Shift
    /// key there would be a key that does nothing.
    var hasShift: Bool {
        letters.contains { row in row.contains { shifted($0) != $0 } }
    }
    func lowercased(_ key: String) -> String { key.lowercased(with: locale) }

    // MARK: - Loading

    static let english = read("en") ?? fallback

    /// The layouts the board offers: one for each keyboard the reader has added in the
    /// system's Settings that the app has a layout for, in their order. Nobody is asked
    /// which languages they type in twice. With none of them known here, English.
    @MainActor static func enabled() -> [AmberKeyboardLayout] {
        var found: [AmberKeyboardLayout] = []
        for mode in UITextInputMode.activeInputModes {
            guard let tag = mode.primaryLanguage else { continue }
            // The region's own layout where there is one — Canada types French on
            // QWERTY — and the language's otherwise.
            guard let layout = candidates(for: tag).lazy.compactMap({ named($0) }).first,
                  !found.contains(where: { $0.id == layout.id }) else { continue }
            found.append(layout)
        }
        // Zhuyin and Japanese are offered to anyone who reads the language, by the
        // languages they have asked for as well as the keyboards they have added: a
        // reader may have neither keyboard on, having never needed one until a board
        // could not be had any other way. Simplified Chinese is typed by Pinyin, which
        // Zhuyin is not.
        let asked = Locale.preferredLanguages + UITextInputMode.activeInputModes.compactMap(\.primaryLanguage)
        for (id, tags) in [("zh-Hant", ["zh-Hant", "zh-TW", "zh-HK", "zh-MO"]), ("ja", ["ja"])] {
            if asked.contains(where: { tag in tags.contains { tag.hasPrefix($0) } }),
               !found.contains(where: { $0.id == id }), let layout = named(id) {
                found.append(layout)
            }
        }
        // A language chosen from a word list is offered only where the list can be had,
        // and having been found wanted, its list is sent for now rather than at the
        // first key.
        found.removeAll { layout in
            layout.wordList.map { !KeyboardWordLists.shared.canProvide($0) } ?? false
        }
        for name in found.compactMap(\.wordList) { KeyboardWordLists.shared.want(name) }
        return found.isEmpty ? [english] : found
    }

    /// The names a keyboard's layout might be filed under, nearest first: the whole tag,
    /// then the language in its script (Serbian is written in two), then in its region
    /// (Switzerland types German without an ü key), then the language alone.
    private static func candidates(for tag: String) -> [String] {
        let parts = tag.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        guard let language = parts.first else { return [] }
        let script = parts.dropFirst().first { $0.count == 4 }
        let region = parts.dropFirst().first { $0.count == 2 || ($0.count == 3 && Int($0) != nil) }
        var names = [parts.joined(separator: "-")]
        if let script { names.append("\(language)-\(script)") }
        if let region { names.append("\(language)-\(region)") }
        names.append(language)
        return names
    }

    /// The layout for a language tag, or nil where the app has none for it. Each file is
    /// read once, the first time its language is asked for, and kept.
    @MainActor static func named(_ tag: String) -> AmberKeyboardLayout? {
        if tag == english.id { return english }
        if let known = cache[tag] { return known }
        let layout = read(tag)
        cache[tag] = layout
        return layout
    }

    @MainActor private static var cache: [String: AmberKeyboardLayout?] = [:]

    private static func read(_ id: String) -> AmberKeyboardLayout? {
        guard let url = Bundle.main.url(forResource: "keyboard-\(id)", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let layout = try? JSONDecoder().decode(AmberKeyboardLayout.self, from: data),
              (3...4).contains(layout.letters.count), layout.letters.allSatisfy({ !$0.isEmpty })
        else { return nil }
        return layout
    }

    /// A board with no letters is no board, so if the file is ever missing or malformed
    /// there are still keys to type with — only the accents are gone.
    private static let fallback = AmberKeyboardLayout(
        id: "en", name: "English",
        letters: [["q","w","e","r","t","y","u","i","o","p"],
                  ["a","s","d","f","g","h","j","k","l"],
                  ["z","x","c","v","b","n","m"]],
        accents: [:], shift: nil, marks: nil, compose: nil, wordList: nil)
}
