import SwiftUI

/// What the library's highlights are put in order by.
enum HighlightsOrder: String, CaseIterable, Identifiable {
    case date, title, source
    var id: String { rawValue }
    var label: String {
        switch self {
        case .date: return String(localized: "Date")
        case .title: return String(localized: "Title")
        case .source: return String(localized: "Source")
        }
    }
}

/// A run of passages out of one reading, under one heading.
struct HighlightGroup: Identifiable {
    let article: SavedArticle
    var marks: [Highlight]
    /// The first passage's, not the reading's: by date one reading can head more than
    /// one run, wherever something else was marked in between.
    var id: UUID { marks.first?.id ?? article.id }
    var newest: Date { marks.map(\.createdAt).max() ?? .distantPast }
}

extension Highlights {
    /// The marks in these readings that a search finds, gathered under their readings
    /// and put in order.
    ///
    /// By title or by source that is a group to a reading, its passages in the order
    /// they fall on its pages. By date it is the passages themselves that are ordered —
    /// each by when it was marked, the last first — and a heading stands over every run
    /// that came out of the same reading. An evening's marks in one book are one run; a
    /// book gone back to a month later is another, further up.
    func groups(in articles: [SavedArticle], matching search: String = "",
                by order: HighlightsOrder) -> [HighlightGroup] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func found(_ mark: Highlight) -> Bool {
            guard !query.isEmpty else { return true }
            // Run together, so a search can find words either side of a paragraph break.
            return mark.paragraphs.joined(separator: " ").lowercased().contains(query)
                || (mark.note ?? "").lowercased().contains(query)
        }

        if order == .date {
            var runs: [HighlightGroup] = []
            for (article, mark) in all(in: articles) where found(mark) {
                if let last = runs.indices.last, runs[last].article.id == article.id {
                    runs[last].marks.append(mark)
                } else {
                    runs.append(HighlightGroup(article: article, marks: [mark]))
                }
            }
            return runs
        }

        return articles
            .compactMap { article -> HighlightGroup? in
                let marks = list(for: article).filter(found)
                return marks.isEmpty ? nil : HighlightGroup(article: article, marks: marks)
            }
            .sorted { a, b in
                // Each order falls back on the one before it, so two readings that tie —
                // the same site, the same title — land the same way round every time.
                if order == .source {
                    let sources = a.article.sourceLabel.localizedStandardCompare(b.article.sourceLabel)
                    if sources != .orderedSame { return sources == .orderedAscending }
                }
                let titles = a.article.displayTitle.localizedStandardCompare(b.article.displayTitle)
                return titles == .orderedSame ? a.newest > b.newest : titles == .orderedAscending
            }
    }
}

/// Marked passages, as a list: the library's, under the readings they came out of, or
/// one reading's own, which needs no heading at all.
struct HighlightsList: View {
    @Environment(DisplaySettings.self) private var settings
    @Environment(\.amber) private var amber

    let groups: [HighlightGroup]
    /// One reading's own list needs no heading over every passage — its title is
    /// already at the top of the page.
    var showsHeadings = true
    /// Ordered by where they came from, the list has to say where that is, or the
    /// order is only a shuffle of titles.
    var showsSources = false
    /// Prose, so on a wide page it gets a measure.
    var measure: CGFloat = .infinity
    var inset: CGFloat = 12
    var onChoose: (SavedArticle, Highlight) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.marks) { mark in
                            Button { onChoose(group.article, mark) } label: {
                                row(mark)
                            }
                            .buttonStyle(.plain)
                            Hairline(inset: 4)
                        }
                    } header: {
                        if showsHeadings { heading(group) }
                    }
                }
            }
            .frame(maxWidth: measure)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, inset)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private func heading(_ group: HighlightGroup) -> some View {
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
            Spacer(minLength: 8)
            if showsSources {
                Text(group.article.sourceLabel)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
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
}

/// A passage picked out of the library's list, with the reading it came out of.
struct ShownHighlight: Identifiable {
    let article: SavedArticle
    let highlight: Highlight
    var id: UUID { highlight.id }
}

/// The card of a passage picked out of the library's list, over whatever the list is
/// on: the drawer's shelf, or the page the shelf opens out into.
struct LibraryHighlightCard: View {
    @Environment(Highlights.self) private var highlights

    @Binding var showing: ShownHighlight?
    /// Take me to the passage this came off.
    var onOpen: (SavedArticle, Highlight) -> Void

    var body: some View {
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
                    self.showing = nil
                    onOpen(showing.article, showing.highlight)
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
}

/// What a highlights list says when it has nothing in it: that nothing has been marked,
/// and how to; or, mid-search, only that the search found nothing.
struct HighlightsEmpty: View {
    @Environment(\.amber) private var amber
    var searching: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: searching ? "magnifyingglass" : "highlighter")
                .scaledFont(size: 30, weight: .light)
                .foregroundStyle(amber.inkFaint)
                .accessibilityHidden(true)
            Text(searching ? "Nothing matches that." : "Nothing marked yet.")
                .scaledFont(size: 17, design: .serif)
                .foregroundStyle(amber.inkMuted)
            if !searching {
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
