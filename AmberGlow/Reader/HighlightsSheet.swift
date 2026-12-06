import SwiftUI

/// Everything the reader has marked.
///
/// Two lists in one, because they are the same list asked two ways. Given no `scope` it
/// is the whole library's — a second shelf, holding what was worth keeping out of
/// everything read, grouped by what it came out of and ordered so the last thing marked
/// is the first thing seen. Given one reading it is that reading's alone, which is what
/// the reader's own chrome opens: a contents page made of your own marks.
///
/// It takes the whole glass on any screen. A card would be right for a short particular
/// list — the way the contents sheet is a card — and this is neither short nor
/// particular; the passages are prose, and prose wants a measure and room to run.
struct HighlightsSheet: View {
    @Environment(Library.self) private var library
    @Environment(Highlights.self) private var highlights
    @Environment(DisplaySettings.self) private var settings
    @Environment(\.amber) private var amber
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// One reading's marks, or — when nil — the whole library's.
    var scope: SavedArticle?
    /// Take me to the passage this came off.
    var onOpen: (SavedArticle, Highlight) -> Void
    /// Puts the page away. It is drawn over the page rather than presented, so the
    /// environment's `dismiss` has nothing to dismiss.
    var onClose: () -> Void = {}

    @State private var search = ""
    @State private var searchFocused = false
    @State private var showing: Showing?

    private struct Showing: Identifiable {
        let article: SavedArticle
        let highlight: Highlight
        var id: UUID { highlight.id }
    }

    private struct Group: Identifiable {
        let article: SavedArticle
        let marks: [Highlight]
        var id: UUID { article.id }
        var newest: Date { marks.map(\.createdAt).max() ?? .distantPast }
    }

    private var isCompact: Bool { sizeClass == .compact }

    /// Prose, so it gets a measure. The same one the reader itself is set to would be
    /// ideal; this is a list of fragments rather than a page of type, so it takes a
    /// little more and stops well short of the width of an iPad.
    private let measure: CGFloat = 680

    private var groups: [Group] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let source = scope.map { [$0] } ?? library.articles
        return source
            .compactMap { article -> Group? in
                var marks = highlights.list(for: article)
                if !query.isEmpty {
                    marks = marks.filter {
                        // Run together, so a search can find words either side of
                        // a paragraph break.
                        $0.paragraphs.joined(separator: " ").lowercased().contains(query)
                            || ($0.note ?? "").lowercased().contains(query)
                    }
                }
                return marks.isEmpty ? nil : Group(article: article, marks: marks)
            }
            .sorted { $0.newest > $1.newest }
    }

    private var total: Int { groups.reduce(0) { $0 + $1.marks.count } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if !groups.isEmpty || !search.isEmpty {
                searchField
                Hairline()
            }
            if groups.isEmpty {
                empty
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // No ground of its own: it comes up over the page on the page's own lamp
        // (see `PageCover`).
        .statusBarHidden(true)
        .overlay { card }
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
                    if let scope {
                        Text(scope.displayTitle).lineLimit(1)
                            .inkStyle(amber.inkFaint, emojiIn: scope.displayTitle)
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
            AmberIconButton(symbol: "xmark") { onClose() }
        }
        .frame(maxWidth: measure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isCompact ? 18 : 26)
        .padding(.top, 18)
        .padding(.bottom, 14)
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
        .frame(maxWidth: measure)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isCompact ? 14 : 22)
        .padding(.vertical, 12)
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.marks) { mark in
                            Button { choose(mark, in: group.article) } label: {
                                row(mark)
                            }
                            .buttonStyle(.plain)
                            Hairline(inset: 4)
                        }
                    } header: {
                        // One reading's own list needs no heading over every passage —
                        // the title is already in the header, two lines up.
                        if scope == nil { sectionHeader(group) }
                    }
                }
            }
            .frame(maxWidth: measure)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, isCompact ? 12 : 20)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    /// In the library's list a passage belongs to something; tapping it opens its card,
    /// where the note is. In a reading's own list you are already there, so tapping goes
    /// straight to the words on the page — and brings the card with it.
    private func choose(_ mark: Highlight, in article: SavedArticle) {
        if scope == nil {
            withAnimation(.drawer) { showing = Showing(article: article, highlight: mark) }
        } else {
            onOpen(article, mark)
            onClose()
        }
    }

    private func sectionHeader(_ group: Group) -> some View {
        HStack(spacing: 6) {
            // What the passages below came out of, and the way back to it by eye: set
            // in the page's own ink and face, not the caption grey of the count.
            Text(group.article.displayTitle)
                .scaledFont(size: 14, weight: .semibold, design: .serif)
                .tracking(0)
                .lineLimit(1)
                .inkStyle(amber.inkStrong, emojiIn: group.article.displayTitle)
            Text("·").accessibilityHidden(true)
            // A bare number is clear enough under a title on the glass; read out, it
            // needs its noun.
            Text("\(group.marks.count)")
                .accessibilityLabel(group.marks.count == 1 ? Text("1 passage")
                                                           : Text("\(group.marks.count) passages"))
            Spacer(minLength: 0)
        }
        .scaledFont(size: 11, weight: .medium)
        .tracking(0.4)
        .foregroundStyle(amber.inkFaint)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                amber.color(0.86)
                if settings.showTexture { PixelGrid() }
            }
        }
        .overlay(alignment: .bottom) { amber.rule.frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ mark: Highlight) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(mark.passage)
                .scaledFont(size: 15.5, design: .serif)
                .lineSpacing(3.5)
                .lineLimit(6)
                .multilineTextAlignment(.leading)
                .foregroundStyle(amber.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
                    amber.color(0.62).frame(width: 3).accessibilityHidden(true)
                }

            if let note = mark.note, !note.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    // Read as the word for what follows, so a row says "Note" before
                    // the note rather than running it on from the passage.
                    Image(systemName: "pencil.line")
                        .scaledFont(size: 10)
                        .padding(.top, 2)
                        .accessibilityLabel("Note")
                    Text(note)
                        .scaledFont(size: 13)
                        .lineSpacing(2.5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(amber.inkMuted)
                .padding(.leading, 15)
            }

            HStack(spacing: 6) {
                if let chapter = mark.chapterTitle, !chapter.isEmpty {
                    Text(chapter).lineLimit(1)
                    Text("·").accessibilityHidden(true)
                } else if let page = mark.pageIndex {
                    Text("Page \(page + 1)")
                    Text("·").accessibilityHidden(true)
                }
                Text(mark.createdAt.formatted(date: .abbreviated, time: .omitted))
                Spacer(minLength: 0)
            }
            .scaledFont(size: 10.5, weight: .medium)
            .tracking(0.4)
            .foregroundStyle(amber.inkFaint)
            .padding(.leading, 15)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var card: some View {
        // As in the reader: up over the list, which dims as it comes and is let go of
        // at once as it leaves. Siblings, so each keeps its own transition.
        if let showing {
            AmberScrim { withAnimation(.drawer) { self.showing = nil } }
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            HighlightCard(
                highlight: showing.highlight,
                source: showing.article.displayTitle,
                atSource: false,
                onOpen: {
                    onOpen(showing.article, showing.highlight)
                    onClose()
                },
                onRemove: {
                    highlights.remove(showing.highlight.id, from: showing.article)
                    withAnimation(.drawer) { self.showing = nil }
                },
                onClose: { withAnimation(.drawer) { self.showing = nil } }
            )
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: search.isEmpty ? "highlighter" : "magnifyingglass")
                .scaledFont(size: 30, weight: .light)
                .foregroundStyle(amber.inkFaint)
                .accessibilityHidden(true)
            Text(search.isEmpty ? "Nothing marked yet." : "Nothing matches that.")
                .scaledFont(size: 17, design: .serif)
                .foregroundStyle(amber.inkMuted)
            if search.isEmpty {
                Text("Select a passage while reading and choose Highlight. Add a note to say why it stayed with you.")
                    .scaledFont(size: 13.5)
                    .lineSpacing(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(amber.inkFaint)
                    .frame(maxWidth: 340)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
