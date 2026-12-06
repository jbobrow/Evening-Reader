import SwiftUI

/// Colours a line of text and brings any emoji in it onto the ramp.
///
/// Emoji arrive as colour bitmaps from the system font, so `foregroundStyle` never
/// reaches them: a title like "Our Brains on AI 🧠" would put a pink brain on the glow.
/// The reader already handles this in its stylesheet (`.ag-emoji`, luminance to ink);
/// this is the same filter for native text.
///
/// The text is drawn black on white, inverted, and its luminance taken as a mask over a
/// fill of the ink. Type comes out exactly the ink it always was; an emoji becomes ink
/// whose opacity follows how dark each part of it is, so it reads as a mark on the page
/// rather than a sticker — the same result the reader's filter gives.
///
/// Text without emoji takes the plain path, so the filter only costs where it is needed.
struct InkEmoji: ViewModifier {
    var ink: Color
    var hasEmoji: Bool

    func body(content: Content) -> some View {
        if hasEmoji {
            content
                .hidden()
                .overlay {
                    Rectangle()
                        .fill(ink)
                        .mask {
                            content
                                .foregroundStyle(.black)
                                .background(.white)
                                .compositingGroup()
                                .colorInvert()
                                .luminanceToAlpha()
                        }
                }
                .accessibilityRepresentation { content }
        } else {
            content.foregroundStyle(ink)
        }
    }
}

extension View {
    /// `foregroundStyle(ink)` for text that may hold emoji. Pass the string the text shows.
    func inkStyle(_ ink: Color, emojiIn text: String) -> some View {
        modifier(InkEmoji(ink: ink, hasEmoji: text.hasEmoji))
    }
}

extension String {
    /// True when the string holds a pictograph the system font draws in colour: one that
    /// is an emoji by default (🧠), or one asked for as an emoji with VS16 (❤️).
    var hasEmoji: Bool {
        unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" })
    }
}
