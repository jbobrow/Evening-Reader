import SwiftUI
import UIKit

// MARK: - Type that follows the reader's text size

/// The app's furniture is set in points chosen for the panel, and at the system's default
/// text size it stays exactly that. Set larger (or smaller) in Settings, each size moves
/// the way the system's own text style of about that size does — captions furthest, titles
/// least — so a reader who needs bigger type gets it here too, and nothing else changes.
enum AmberType {
    /// The text style whose growth a size of this many points follows.
    private static func style(for size: CGFloat) -> UIFont.TextStyle {
        switch size {
        case ..<12.5: return .caption1
        case ..<15.5: return .subheadline
        case ..<18.5: return .body
        case ..<21: return .title3
        case ..<25: return .title2
        default: return .title1
        }
    }

    static func scaled(_ size: CGFloat, for typeSize: DynamicTypeSize) -> CGFloat {
        guard typeSize != .large else { return size }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFontMetrics(forTextStyle: style(for: size)).scaledValue(for: size, compatibleWith: traits)
    }

    /// For UIKit views, which read the size from the trait collection they are in.
    static func scaled(_ size: CGFloat, in traits: UITraitCollection) -> CGFloat {
        guard traits.preferredContentSizeCategory != .large,
              traits.preferredContentSizeCategory != .unspecified else { return size }
        return UIFontMetrics(forTextStyle: style(for: size)).scaledValue(for: size, compatibleWith: traits)
    }
}

extension View {
    /// `.font(.system(size:weight:design:))`, grown or shrunk with the reader's text size.
    func scaledFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }
}

private struct ScaledFont: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    var size: CGFloat
    var weight: Font.Weight
    var design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: AmberType.scaled(size, for: typeSize), weight: weight, design: design))
    }
}

// MARK: - Overlays drawn by the app

extension View {
    /// A card, menu or dialog the app draws over everything else. VoiceOver stays inside
    /// it — the page under the scrim is not there to be read until it closes — and the
    /// two-finger scrub closes it, as it closes the system's own.
    func amberModal(dismiss: (() -> Void)?) -> some View {
        modifier(AmberModal(dismiss: dismiss))
    }
}

private struct AmberModal: ViewModifier {
    var dismiss: (() -> Void)?

    func body(content: Content) -> some View {
        if let dismiss {
            content
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, dismiss)
        } else {
            content
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
        }
    }
}

// MARK: - Speaking up

enum Speech {
    /// Says something VoiceOver would otherwise miss — a change that happened somewhere
    /// other than where the reader's finger is. Silent when VoiceOver is off.
    static func announce(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// The glass is showing something else now — the drawer came or went, a page came up
    /// over everything. VoiceOver starts again from the top of what is there.
    static func screenChanged() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }
}
