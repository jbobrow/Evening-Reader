import Foundation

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
    /// Three rows, top to bottom. Shift and backspace flank the third.
    var letters: [[String]]
    /// What a hold on a letter offers, likeliest first, keyed by the lowercase letter.
    var accents: [String: [String]]

    /// Casing is the language's own business: a Turkish i has a dotted capital.
    var locale: Locale { Locale(identifier: id) }

    /// The longest row, which is what a key's width is measured from.
    var columns: Int { letters.map(\.count).max() ?? 10 }

    func uppercased(_ key: String) -> String { key.uppercased(with: locale) }
    func lowercased(_ key: String) -> String { key.lowercased(with: locale) }

    // MARK: - Loading

    static let english = load("en") ?? fallback

    /// The layout for a language, read from the bundle, or nil where the app has none
    /// for it.
    static func load(_ id: String) -> AmberKeyboardLayout? {
        guard let url = Bundle.main.url(forResource: "keyboard-\(id)", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let layout = try? JSONDecoder().decode(AmberKeyboardLayout.self, from: data),
              layout.letters.count == 3, layout.letters.allSatisfy({ !$0.isEmpty })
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
        accents: [:])
}
