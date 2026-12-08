import SwiftUI

/// What the reader has marked, as a page to itself.
///
/// Two lists in one, because they are the same list asked two ways. Given one reading it
/// is that reading's alone, which is what the reader's own chrome opens: a contents page
/// made of your own marks, in the order they fall on the pages. Given none it is the
/// whole library's — the Highlights shelf of the Library (see `LibraryPane`), opened out
/// of a drawer that is only a column of a wide screen, with the same search and the same
/// order it had there.
///
/// It takes the whole glass on any screen. A card would be right for a short particular
/// list — the way the contents sheet is a card — and this is neither short nor
/// particular; the passages are prose, and prose wants a measure and room to run.
struct HighlightsSheet: View {
    /// One reading's marks, or — when nil — the whole library's.
    var article: SavedArticle?
    /// The shelf's own search, for the library's page: what was being looked for in the
    /// drawer is still being looked for out here, and on the way back. One reading's
    /// page keeps its own.
    var shelfSearch: Binding<String>? = nil
    /// Take me to the passage this came off.
    var onOpen: (SavedArticle, Highlight) -> Void
    /// Puts the page away. It is drawn over the page rather than presented, so the
    /// environment's `dismiss` has nothing to dismiss.
    var onClose: () -> Void = {}

    @State private var ownSearch = ""

    var body: some View {
        // Handed on as a binding the page holds for itself. Read here, off an optional,
        // it is only the value it had when it was made — the field would show what was
        // typed in the drawer over a list that had not been searched for it.
        HighlightsPage(article: article, search: shelfSearch ?? $ownSearch,
                       onOpen: onOpen, onClose: onClose)
    }
}

private struct HighlightsPage: View {
    @Environment(Library.self) private var library
    @Environment(Highlights.self) private var highlights
    @Environment(DisplaySettings.self) private var settings
    @Environment(\.amber) private var amber
    @Environment(\.horizontalSizeClass) private var sizeClass

    var article: SavedArticle?
    @Binding var search: String
    var onOpen: (SavedArticle, Highlight) -> Void
    var onClose: () -> Void

    @State private var searchFocused = false
    /// The shelf's, and kept with it — see `LibraryPane`.
    @AppStorage("highlights.order") private var order: HighlightsOrder = .date
    /// The passage whose card is up, on the library's page.
    @State private var showing: ShownHighlight?

    private var isCompact: Bool { sizeClass == .compact }

    /// Prose, so it gets a measure. The same one the reader itself is set to would be
    /// ideal; this is a list of fragments rather than a page of type, so it takes a
    /// little more and stops well short of the width of an iPad.
    private let measure: CGFloat = 680

    private var groups: [HighlightGroup] {
        // One reading is one group, down the page: neither of the orders that keep a
        // reading whole has anything to arrange when there is only the one.
        guard let article else {
            return highlights.groups(in: library.articles, matching: search, by: order)
        }
        return highlights.groups(in: [article], matching: search, by: .title)
    }

    private var total: Int { groups.reduce(0) { $0 + $1.marks.count } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if !groups.isEmpty || !search.isEmpty {
                controls
                Hairline()
            }
            if groups.isEmpty {
                HighlightsEmpty(searching: !search.isEmpty)
            } else if article != nil {
                // You are already in the reading, so a tap goes straight to the words
                // on the page — and brings their card with it.
                HighlightsList(groups: groups, showsHeadings: false, measure: measure,
                               inset: isCompact ? 12 : 20) { article, mark in
                    onOpen(article, mark)
                    onClose()
                }
            } else {
                // In the library's a passage belongs to something you are not in;
                // tapping it opens its card, where the note is and the way to its page.
                HighlightsList(groups: groups, showsSources: order == .source, measure: measure,
                               inset: isCompact ? 12 : 20) { article, mark in
                    // A card over a keyboard is a card with half the glass to stand in.
                    AmberKeyboardInstaller.putAway()
                    withAnimation(.drawer) { showing = ShownHighlight(article: article, highlight: mark) }
                }
                .id(order)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // No ground of its own: it comes up over the page on the page's own lamp
        // (see `PageCover`).
        .statusBarHidden(true)
        .overlay {
            LibraryHighlightCard(showing: $showing) { article, mark in
                onOpen(article, mark)
                onClose()
            }
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Highlights")
                    .scaledFont(size: isCompact ? 22 : 26, weight: .semibold, design: .serif)
                    .foregroundStyle(amber.inkStrong)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    if let article {
                        Text(article.displayTitle).lineLimit(1)
                            .inkStyle(amber.inkFaint, emojiIn: article.displayTitle)
                        Text("·").accessibilityHidden(true)
                    }
                    Text(total == 1 ? "1 passage" : "\(total) passages")
                }
                .scaledFont(size: 11, weight: .medium)
                .tracking(0.5)
                .foregroundStyle(amber.inkFaint)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 12)
            AmberIconButton(symbol: "xmark") {
                AmberKeyboardInstaller.putAway()
                onClose()
            }
        }
        .frame(maxWidth: measure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isCompact ? 18 : 26)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    /// The field, and for the library's page the order beside it: there is the width
    /// out here to set them on one line, which the drawer has to stack.
    @ViewBuilder
    private var controls: some View {
        let layout = isCompact ? AnyLayout(VStackLayout(spacing: 12))
                               : AnyLayout(HStackLayout(spacing: 14))
        layout {
            searchField
            if article == nil {
                AmberSegmented(selection: $order, options: HighlightsOrder.allCases, label: \.label)
                    .frame(maxWidth: isCompact ? .infinity : 300)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Sort by")
            }
        }
        .frame(maxWidth: measure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isCompact ? 14 : 22)
        .padding(.vertical, 12)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .scaledFont(size: 13)
                .foregroundStyle(amber.inkMuted)
                .accessibilityHidden(true)
            AmberTextField(text: $search,
                           isFocused: $searchFocused,
                           placeholder: String(localized: "Search passages and notes"),
                           palette: settings.palette,
                           showsTexture: settings.showTexture,
                           goLabel: String(localized: "Done"),
                           fontSize: 14,
                           strongPlaceholder: true,
                           onSubmit: { searchFocused = false })
                .frame(minHeight: 19)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .scaledFont(size: 13)
                        .foregroundStyle(amber.inkMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(amber.searchWell)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(amber.searchRule, lineWidth: 1))
        )
    }
}
