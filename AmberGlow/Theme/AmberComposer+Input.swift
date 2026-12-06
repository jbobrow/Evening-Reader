import UIKit

/// The composer at work on a field: it reads what stands before the caret, asks what the
/// key does to it, and makes that change with the same two calls every other key uses —
/// so the field, native or on a web page, sees nothing but typing.
extension AmberComposer {
    /// A composed key, typed into a field that will say what stands before its caret.
    @MainActor
    static func type(_ key: String, rule: String, into input: UIKeyInput?) {
        guard let input else { return }
        type(key, rule: rule, into: input, after: context(of: input))
    }

    @MainActor
    static func backspace(rule: String, in input: UIKeyInput?) {
        guard let input else { return }
        backspace(rule: rule, in: input, after: context(of: input))
    }

    /// The same, for a field that has to be asked another way — a web page's, whose text
    /// only the page can read.
    @MainActor
    static func type(_ key: String, rule: String, into input: UIKeyInput, after context: String) {
        apply(type(key, after: context, rule: rule), to: input)
    }

    @MainActor
    static func backspace(rule: String, in input: UIKeyInput, after context: String) {
        if let edit = backspace(after: context, rule: rule) {
            apply(edit, to: input)
        } else {
            input.deleteBackward()
        }
    }

    @MainActor
    private static func apply(_ edit: Edit, to input: UIKeyInput) {
        for _ in 0..<edit.delete { input.deleteBackward() }
        if !edit.insert.isEmpty { input.insertText(edit.insert) }
    }

    /// The last few characters before the caret. Nothing, where there is a selection —
    /// the key replaces it, and joins with nothing — or where the field will not say.
    @MainActor
    private static func context(of input: UIKeyInput) -> String {
        guard let field = input as? UITextInput,
              let selection = field.selectedTextRange, selection.isEmpty else { return "" }
        let start = field.position(from: selection.start, offset: -16) ?? field.beginningOfDocument
        guard let range = field.textRange(from: start, to: selection.start) else { return "" }
        return field.text(in: range) ?? ""
    }
}
