import SwiftUI

struct DetailPane: View {
    @Environment(Library.self) private var library
    @Environment(Highlights.self) private var highlights
    @Environment(DisplaySettings.self) private var settings
    @Environment(\.amber) private var amber
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.duoPose) private var pose
    @Environment(\.controlsTrailing) private var controlsTrailing
    @Environment(\.controlsRailed) private var controlsRailed
    @Environment(\.cameraStrip) private var cameraStrip
    /// With VoiceOver the bar stays up: a tap on the page is VoiceOver's to have, and
    /// the bar is how a reader without sight finds their way back off the page.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    let article: SavedArticle?
    @Binding var showLibrary: Bool
    @Binding var chromeVisible: Bool
    /// A passage to travel to, set when one is chosen from the highlights list. Cleared
    /// by the page once it has been reached.
    @Binding var revealHighlight: UUID?
    var panelOpen: Bool
    var onOpenLink: (URL) -> Void
    var onDismissArticle: () -> Void
    /// Opens an article from the empty page, as the front page would.
    var onOpenArticle: (SavedArticle) -> Void
    var onGlow: () -> Void

    @State private var selection: WebSelection?
    /// The glass above the safe area — the island's band — which the page runs under.
    @State private var safeTop: CGFloat = 0
    /// The band below it, the home indicator's, which a spread keeps clear of.
    @State private var safeBottom: CGFloat = 0
    /// Wider than it is tall: on an iPhone Duo opened this way, the page can be a
    /// two-page spread with the crease for its gutter.
    @State private var isLandscape = false
    /// Whether the page is a spread right now, as the document last reported.
    @State private var pageSpread = false
    /// How tall the bar is, once it has been shown; near enough before then.
    @State private var barHeight: CGFloat = 52
    /// Where the page stood when the bar came down, or the furthest back it has been
    /// since — see `followPage`.
    @State private var barPlace: PagePlace?
    /// An end of the selection is being dragged — see `SelectionGrips`.
    @State private var gripping = false
    @State private var bridge = ReaderBridge()
    @State private var page = 1
    @State private var pageCount = 1
    @State private var percent: Double = 0
    /// Continuous, unlike the persisted `lastScroll`, which only moves in whole percent
    /// steps — that threshold is right for writing to disk and wrong for drawing a bar.
    @State private var liveProgress: Double = 0
    /// Height of the page area, so the scrubber can size its track to it.
    @State private var pageHeight: CGFloat = 0
    /// How much room the scrubber is taking, so the ground under it can match.
    @State private var scrubberHeight: CGFloat = 0
    /// Drives a PDF's scrolling, as `bridge` drives an article's.
    @State private var pdfPager = PDFPager()
    /// A PDF's length in points. Its pages are its own, so the scrubber cannot infer it.
    @State private var documentLength: CGFloat = 0
    /// A book's table of contents, read once when the book opens rather than on every
    /// render — it can run to several hundred entries.
    @State private var chapters: [BookChapter] = []
    /// The chapter anchor nearest the top of the screen right now, so the contents sheet
    /// can mark it — the reader's equivalent of `ArticleRow`'s selection highlight.
    @State private var currentChapterAnchor: String?
    @State private var showContents = false
    /// This reading's own marks, opened from the chrome.
    @State private var showHighlights = false
    /// A definition, or a question about a passage. One at a time: both are about the
    /// same selection, and both take the glass.
    @State private var panel: ReaderPanel?
    /// The mark whose card is open — just made, or just tapped.
    @State private var openMark: Highlight?
    /// A paragraph double-tapped with VoiceOver, whose actions are up — see `paragraphMenu`.
    @State private var paragraph: String?
    /// Whether there is a model on this device to ask. Read when a selection appears
    /// rather than while the callout is being laid out — the answer can change while the
    /// app is open, but not between one frame and the next.
    @State private var canAskAI = false
    /// The open article's text, read once — see `articleContent`.
    @State private var loadedBody: Library.LoadedBody?
    /// This sitting with the open article, for `ReviewPrompter` — see `putDown`.
    @State private var sitting = ReadingSitting()

    /// What the reader asked of a selection that the page cannot answer itself.
    enum ReaderPanel: Identifiable {
        case define(String)
        case ask(passage: String, title: String)

        var id: String {
            switch self {
            case .define(let term): return "define:" + term
            case .ask(let passage, _): return "ask:" + passage
            }
        }

        /// A definition arrives as a card; a question fills the panel it is asked in.
        /// The presentation needs to know which — see `AmberItemPresentation`.
        var isDefinition: Bool {
            if case .define = self { return true }
            return false
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let article {
                // The bar comes down over the page rather than pushing it aside, so the
                // text does not move under the reader's eye when it comes and goes. The
                // page is faded out beneath it — see `topFade` — and the column keeps
                // that much room at its top, so the title is never under it.
                content(for: article)
                if chromeVisible {
                    VStack(spacing: 0) {
                        chrome(for: article)
                        Hairline()
                    }
                    .background { HeightReader(height: $barHeight) }
                    // Read first: what is open, and the way back off it.
                    .accessibilitySortPriority(2)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            } else {
                splash
            }
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        safeTop = geo.safeAreaInsets.top
                        safeBottom = geo.safeAreaInsets.bottom
                        isLandscape = geo.size.width > geo.size.height
                    }
                    .onChange(of: geo.safeAreaInsets.top) { _, top in safeTop = top }
                    .onChange(of: geo.safeAreaInsets.bottom) { _, bottom in safeBottom = bottom }
                    .onChange(of: geo.size) { _, size in isLandscape = size.width > size.height }
            }
        }
        // An article opens to the page alone; a tap brings the bar.
        .onAppear {
            if article != nil && !voiceOver { chromeVisible = false }
            if article != nil { offerParagraphHint() }
        }
        .onChange(of: voiceOver) { _, on in
            if on { withAnimation(.easeOut(duration: 0.2)) { chromeVisible = true } }
        }
        .onChange(of: chromeVisible) { _, up in barPlace = up ? place : nil }
        .onChange(of: place) { _, now in followPage(to: now) }
        .preference(key: PageHasSelection.self, value: selection != nil || gripping)
        // Folded shut, the buttons stand in the camera band beside the page, the way
        // to the drawer first — see `CameraStrip`.
        .cameraStripRail(clearance: chromeVisible ? barHeight : 0) {
            drawerButton
            if let article { actions(for: article) }
        }
        // A novel's text is not kept around once nothing is reading it.
        //
        // Closing the page, or the library coming over it, is the pause after a reading.
        // Another article taking its place is a new one starting, not a pause.
        .onChange(of: article?.id) { _, id in
            if id == nil { loadedBody = nil; putDown() } else { sitting = ReadingSitting() }
            // The last document's count is not this one's, and stands until this one
            // has been laid out and can say.
            page = 1; pageCount = 1; percent = 0; documentLength = 0; pageSpread = false
            if id != nil && !voiceOver { chromeVisible = false }
            if id != nil { offerParagraphHint() }
        }
        .onChange(of: showLibrary) { _, open in
            if open { putDown() } else { ReviewPrompter.shared.cancelPendingRequest() }
        }
        .overlay { paragraphMenu }
        .overlay { markCard }
        .modifier(PageCover(isPresented: $showHighlights) {
            if let article {
                HighlightsSheet(article: article,
                                onOpen: { _, mark in revealHighlight = mark.id },
                                onClose: { showHighlights = false })
            }
        })
        .overlay { definitionCard }
        .modifier(AmberItemPresentation(isCompact: isCompact,
                                        item: sheetPanel,
                                        isCard: \.isDefinition) { panel in
            switch panel {
            case .define(let term):
                definition(for: term, drawsOwnFace: false)
                    // The card sizes itself in height — see `entryWindow` — so all the
                    // sheet owes it is a width. 420 as an ideal as well as a ceiling: a
                    // bare ceiling lets a fitted sheet shrink the card to the
                    // dictionary's own idea of a width, which is 320 — narrow enough
                    // that the panel changes its layout underneath us.
                    .frame(idealWidth: 420, maxWidth: 420)
            case .ask(let passage, let title):
                AskAISheet(passage: passage, title: title)
            }
        })
    }

    /// What is handed to a sheet. On a phone a definition is not — see `definitionCard`
    /// — and this binding is where that one decision lives, so the panel state can stay
    /// single: the sheet is simply not asked about a definition it will not be showing.
    private var sheetPanel: Binding<ReaderPanel?> {
        Binding(get: { panel.flatMap { isCompact && $0.isDefinition ? nil : $0 } },
                set: { panel = $0 })
    }

    /// A definition on a phone: a card over the page, the way a mark's card is.
    ///
    /// Not a sheet, because a sheet on a phone has to be full screen — a card
    /// presentation there brings the system's own furniture with it — and a screen of
    /// glass under a small card is a screen the reader loses for a word. The page it was
    /// read on stays where it was, a scrim under the card, and the word a few lines away.
    ///
    /// A wide screen keeps the sheet: there it can be fitted to the card, and the card
    /// floats over the page already.
    @ViewBuilder
    private var definitionCard: some View {
        if isCompact, case .define(let term)? = panel {
            ZStack {
                AmberScrim { closePanel() }
                definition(for: term, drawsOwnFace: true)
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 20)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func definition(for term: String, drawsOwnFace: Bool) -> some View {
        DefinitionCard(term: term,
                       drawsOwnFace: drawsOwnFace,
                       onSearch: {
                           closePanel()
                           onOpenLink(searchURL(for: term))
                       },
                       onClose: closePanel)
    }

    private func closePanel() {
        withAnimation(.easeOut(duration: 0.16)) { panel = nil }
    }

    /// The card for a mark — just made, or just tapped. Over the page rather than in a
    /// sheet: the passage it is about is a few lines away, and covering it would take
    /// away the thing the note is being written about.
    @ViewBuilder
    private var markCard: some View {
        // As the display settings come: the card slides up and the page dims under it;
        // on the way out the dimming goes at once and the card slides away, so no light
        // is seen coming back up. Siblings, so each keeps its own transition.
        if let mark = openMark, let article {
            AmberScrim { closeMark() }
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            HighlightCard(
                highlight: mark,
                onRemove: {
                    highlights.remove(mark.id, from: article)
                    closeMark()
                    Speech.announce(String(localized: "Highlight removed"))
                },
                onClose: closeMark,
                onNote: { note in highlights.setNote(note, on: mark.id, in: article) }
            )
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// What can be done with a paragraph, for a reader using VoiceOver.
    ///
    /// Words in a page like this cannot be selected with VoiceOver, so a selection's
    /// callout is never reached. A double-tap on a paragraph brings this instead: the
    /// same things, done to the whole paragraph. Keeping it goes the way a hand selection
    /// does — the page marks it and the card opens for a note.
    @ViewBuilder
    private var paragraphMenu: some View {
        if let text = paragraph, let article {
            ZStack {
                AmberScrim { closeParagraph() }
                AmberMenu(items: paragraphActions(text, in: article)) { closeParagraph() }
                    .fixedSize()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func paragraphActions(_ text: String, in article: SavedArticle) -> [AmberMenuItem] {
        var items = [AmberMenuItem(title: String(localized: "Highlight paragraph"), symbol: "highlighter") {
            bridge.runJavaScript("window.__agVO && window.__agVO.highlightParagraph();")
        }]
        if AppleIntelligence.isAvailable {
            items.append(AmberMenuItem(title: String(localized: "Ask AI"), symbol: "sparkles") {
                panel = .ask(passage: text, title: article.displayTitle)
            })
        }
        items.append(AmberMenuItem(title: String(localized: "Copy paragraph"), symbol: "doc.on.doc") {
            UIPasteboard.general.string = text
            Speech.announce(String(localized: "Copied"))
        })
        return items
    }

    /// The first few articles opened with VoiceOver say how to keep a passage, since
    /// nothing on the page can say it.
    private func offerParagraphHint() {
        guard voiceOver else { return }
        let key = "a11y.paragraphHints"
        let given = UserDefaults.standard.integer(forKey: key)
        guard given < 3 else { return }
        UserDefaults.standard.set(given + 1, forKey: key)
        Task {
            try? await Task.sleep(for: .seconds(2))
            Speech.announce(String(localized: "Double-tap a paragraph to highlight, copy or ask about it."))
        }
    }

    private func closeParagraph() {
        withAnimation(.easeOut(duration: 0.16)) { paragraph = nil }
    }

    private func closeMark() {
        withAnimation(.drawer) { openMark = nil }
    }

    /// A passage picked out of a list has been reached.
    ///
    /// Its card opens here rather than in the list it was picked from, wherever that
    /// was. This is the source: the words are on the page under the scrim, and a note
    /// written about them is written about the passage rather than about a fragment
    /// quoted out of it — which is why the library's own card cannot write one.
    private func reachedPassage() {
        guard let id = revealHighlight, let article,
              let mark = highlights.highlight(id, in: article) else {
            revealHighlight = nil
            return
        }
        revealHighlight = nil
        withAnimation(.drawer) { openMark = mark }
    }

    private var isCompact: Bool { sizeClass == .compact }

    /// A two-page spread: the iPhone Duo opened sideways, with the setting on. Turned
    /// upright, or folded shut, the same article goes back to being a column — and on
    /// any other device it never was anything else.
    private var paged: Bool { pose == .open && isLandscape && settings.bookView }

    private func searchURL(for text: String) -> URL {
        var components = URLComponents(string: "https://duckduckgo.com/")!
        components.queryItems = [URLQueryItem(name: "q", value: text)]
        return components.url!
    }

    // MARK: - What a selection can become

    /// What the callout offers for this selection.
    ///
    /// Neither a PDF nor a saved article can be written in, so nothing that edits appears
    /// in either. What is left is what can be done *with* the words: kept, looked up,
    /// asked about, searched for. Two of the four are conditional — a dictionary has an
    /// answer for a word and not for a paragraph, and asking needs a model on the device
    /// — and both simply aren't there when they have nothing to offer.
    private func actions(for selection: WebSelection) -> [EditAction] {
        var list: [EditAction] = [.copy]
        if selection.singleWord != nil { list.append(.define) }
        list.append(.highlight)
        if canAskAI { list.append(.askAI) }
        list.append(.search)
        return list
    }

    private func noteSelection(_ found: WebSelection?) {
        if found != nil { canAskAI = AppleIntelligence.isAvailable }
        withAnimation(.easeOut(duration: 0.14)) { selection = found }
    }

    /// The three that are the app's rather than the page's. Answering true means the
    /// action has been dealt with here and the document should not be asked to do
    /// anything about it.
    ///
    /// Each of them lets the selection go afterwards. The callout is taken down by the
    /// app either way, but the words stay selected in the document underneath — and the
    /// page reports its selection again on the next scroll, so a callout the reader
    /// thought they had dismissed comes back on its own.
    private func handleShared(_ action: EditAction, on selection: WebSelection,
                              in article: SavedArticle) -> Bool {
        switch action {
        case .define:
            // Animated for the phone's card, which has a transition to run. A sheet
            // brings its own and does not mind.
            if let word = selection.singleWord {
                withAnimation(.easeOut(duration: 0.16)) { panel = .define(word) }
            }
        case .askAI:
            panel = .ask(passage: selection.tidyText, title: article.displayTitle)
        case .highlight:
            mark(selection, in: article)
        default:
            return false
        }
        deselect(in: article)
        return true
    }

    /// Let go of the words, whichever kind of document is holding them.
    private func deselect(in article: SavedArticle) {
        if article.isPDF {
            pdfPager.clearSelection()
        } else {
            WebEditor.clearSelection(on: bridge)
        }
    }

    /// Keep this passage.
    ///
    /// An article's page is asked to anchor it — only the document knows where its own
    /// text starts and stops — and answers back through `onHighlight`. A PDF has no
    /// document of ours to ask, so the same job is done through the view.
    private func mark(_ selection: WebSelection, in article: SavedArticle) {
        if article.isPDF {
            guard let captured = pdfPager.captureSelection() else { return }
            keep(captured, in: article)
        } else {
            // Ordered before the deselect that follows: WebKit runs what it is given in
            // the order it is given it, and the capture needs the selection still there.
            bridge.runJavaScript("window.__agHL && window.__agHL.capture();")
        }
    }

    /// Saves an anchored passage and opens its card, so the note can be written while the
    /// reason for marking it is still in mind. The highlight is already saved by then —
    /// closing the card without typing leaves a plain one.
    private func keep(_ mark: Highlight, in article: SavedArticle) {
        highlights.add(mark, to: article)
        Speech.announce(String(localized: "Highlighted"))
        withAnimation(.drawer) { openMark = mark }
    }

    /// A PDF is read-only, so nothing that edits appears. The article's `WebEditor` runs
    /// its work as script in the page, which is exactly what a PDF has none of — but copy
    /// was never script to begin with.
    private func performPDF(_ action: EditAction, on selection: WebSelection,
                            in article: SavedArticle) {
        if handleShared(action, on: selection, in: article) { return }
        switch action {
        case .copy:
            UIPasteboard.general.string = selection.tidyText
        case .search:
            onOpenLink(searchURL(for: selection.tidyText))
        default:
            break
        }
        pdfPager.clearSelection()
    }

    private func toggleChrome() {
        guard !voiceOver else { return }
        withAnimation(.easeOut(duration: 0.2)) { chromeVisible.toggle() }
    }

    /// How far down the document the glass is, and how long the document was at the time.
    private struct PagePlace: Equatable {
        var down: CGFloat
        var length: CGFloat
    }

    private var place: PagePlace {
        PagePlace(down: percent * max(0, documentLength - pageHeight), length: documentLength)
    }

    /// Reading on takes the bar away with the page. It was brought down for something, and
    /// a page moving on under it says that is done — a second tap to be rid of it was one
    /// more than anybody should owe. Going back leaves it: that is looking for something,
    /// and the bar is part of looking.
    ///
    /// Only the reader's own travel counts. Type set larger, a turn of the device or a
    /// picture arriving moves the page too, but changes its length as it does, and the
    /// measure starts again from there. So does anything the display panel does: the bar
    /// is what it was opened from.
    private func followPage(to now: PagePlace) {
        guard chromeVisible, !voiceOver else { return }
        guard let from = barPlace, abs(from.length - now.length) < 1, !panelOpen else {
            barPlace = now
            return
        }
        if now.down < from.down {
            barPlace = now
        } else if now.down - from.down > 24 {
            withAnimation(.easeOut(duration: 0.25)) { chromeVisible = false }
        }
    }

    // MARK: - A good evening's reading

    private func noteProgress(_ p: Double, in article: SavedArticle) {
        liveProgress = p
        beginSitting(with: article)
        library.setScroll(p, for: article)
        // Read to the end tonight: not opened already there, and not scrubbed there in
        // the first moments either.
        if p >= 0.98, !sitting.reachedEnd, sitting.openedAt < 0.9,
           Date.now.timeIntervalSince(sitting.began) >= 45 {
            sitting.reachedEnd = true
            countGoodMoment()
        }
    }

    private func noteChapter(_ anchor: String, in article: SavedArticle) {
        currentChapterAnchor = anchor
        beginSitting(with: article)
        // Moving on from a chapter that was read — a few minutes in it, and further on
        // than it started — rather than skimmed past or jumped out of from the contents.
        if sitting.chapter != nil,
           Date.now.timeIntervalSince(sitting.chapterSince) >= 180,
           liveProgress > sitting.chapterFrom {
            countGoodMoment()
        }
        sitting.chapter = anchor
        sitting.chapterSince = .now
        sitting.chapterFrom = liveProgress
    }

    private func beginSitting(with article: SavedArticle) {
        guard sitting.article != article.id else { return }
        sitting = ReadingSitting(article: article.id, openedAt: article.lastScroll)
    }

    private func countGoodMoment() {
        ReviewPrompter.shared.recordSignificantEvent()
        sitting.counted = true
    }

    /// The page has been put down. If the sitting finished something, this is the calm
    /// moment to let the system ask for a rating — never while the page is being read.
    private func putDown() {
        let finishedSomething = sitting.counted
        sitting = ReadingSitting()
        if finishedSomething { ReviewPrompter.shared.requestReviewIfAppropriate() }
    }

    // MARK: - Chrome

    /// What brings the drawer out. On a phone the drawer is the whole screen and the
    /// front page is where you came from, so the button is a way back; on a wide panel
    /// the drawer slides over the page, and the button says so.
    private var drawerSymbol: String { isCompact ? "chevron.left" : "sidebar.left" }

    /// The button that brings the drawer. First on the bar, where the drawer comes from
    /// — or last, with the rest, on glass held in one hand (`controlsTrailing`), where
    /// it points at the drawer rather than back along the way to it.
    private var drawerButton: some View {
        AmberIconButton(symbol: controlsTrailing || controlsRailed ? "sidebar.left" : drawerSymbol,
                        label: String(localized: "Library")) {
            withAnimation(.drawer) { showLibrary = true }
        }
    }

    private func chrome(for article: SavedArticle) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if !controlsTrailing && !controlsRailed { drawerButton }

                VStack(alignment: .leading, spacing: 1) {
                    Text(article.displayTitle)
                        .scaledFont(size: 13, weight: .semibold, design: .serif)
                        .lineLimit(1)
                        .inkStyle(amber.ink, emojiIn: article.displayTitle)
                    Text(article.sourceLabel)
                        .scaledFont(size: 10, weight: .medium)
                        .tracking(0.5)
                        .lineLimit(1)
                        .foregroundStyle(amber.inkFaint)
                }
                .padding(.leading, controlsTrailing || controlsRailed ? 4 : 6)
                // The title, where it is from, and how far in — the hairline under the
                // bar, said rather than drawn.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(article.displayTitle)
                .accessibilityValue(Text("\(article.sourceLabel), \(Int((liveProgress * 100).rounded()))% read"))
                .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 12)

                // With the rail up the bar is the title alone; the buttons are in the
                // band beside the page — see `CameraStrip`.
                if !controlsRailed { actions(for: article) }
                if controlsTrailing {
                    drawerButton
                    CameraStripCollapse()
                }
            }
            .clearOfCameraStrip(cameraStrip)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Reading position, as a hairline the eye can ignore.
            GeometryReader { geo in
                Rectangle()
                    .fill(amber.color(0.34))
                    .frame(width: geo.size.width * liveProgress, height: 2)
                    .animation(.linear(duration: 0.12), value: liveProgress)
            }
            .frame(height: 2)
            .accessibilityHidden(true)
        }
    }

    /// What can be done with the article, on the bar or in the rail.
    @ViewBuilder
    private func actions(for article: SavedArticle) -> some View {
        AmberIconButton(symbol: "sun.max", isActive: panelOpen, action: onGlow)
        // What you kept out of this one, where you are reading it. Only once
        // there is something to keep: an always-present button that opens an
        // empty list is a button that says nothing about the page you are on.
        if highlights.count(for: article) > 0 {
            AmberIconButton(symbol: "highlighter", label: String(localized: "Highlights in this article")) {
                showHighlights = true
            }
        }
        // A book has no page of its own to open in the browser — what the globe
        // button opens for everything else — so it gets the one piece of chrome
        // that means something instead: its contents.
        if article.isBook {
            AmberIconButton(symbol: "list.bullet") { showContents = true }
        } else if article.isPDF, !chapters.isEmpty {
            // A PDF with an outline of its own has contents too.
            AmberIconButton(symbol: "list.bullet") { showContents = true }
        }
        if !article.isBook, article.hasWebAddress {
            // A PDF that came in as a file has no page to go to either.
            AmberIconButton(symbol: "globe") { onOpenLink(article.url) }
        }
        AmberIconButton(symbol: article.isArchived ? "tray.and.arrow.up" : "archivebox") {
            library.setArchived(article, !article.isArchived)
            Speech.announce(article.isArchived ? String(localized: "Moved to Unread") : String(localized: "Archived"))
            if !article.isArchived { onDismissArticle() }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(for article: SavedArticle) -> some View {
        switch article.state {
        case .ready where library.isDownloading(article):
            // Saved on another device, and iCloud has not brought it here yet. Reading a
            // placeholder would hold the app until it did — see `ArticleStore.isReadable`
            // — so the page waits visibly instead, and is redrawn when the file lands.
            VStack(spacing: 18) {
                AmberSpinner()
                Text("Fetching from iCloud…")
                    .scaledFont(size: 15, design: .serif)
                    .foregroundStyle(amber.inkMuted)
                Text(article.sourceLabel)
                    .scaledFont(size: 11, weight: .medium)
                    .tracking(0.6)
                    .foregroundStyle(amber.inkFaint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .ready:
            if article.isPDF {
                // The same furniture an article gets. A PDF is a different kind of
                // document, not a different kind of reading: where you are and how to
                // travel are the same two questions, so they are answered by the same
                // control. The one difference is what a page means — see the pager.
                ZStack(alignment: .bottomTrailing) {
                    PDFReaderView(fileURL: library.documentURL(for: article),
                                  initialProgress: article.lastScroll,
                                  topRoom: safeTop + barHeight,
                                  bottomRoom: safeBottom,
                                  onProgress: { p in noteProgress(p, in: article) },
                                  onPages: { page, total, percent, length in
                                      self.page = page
                                      self.pageCount = total
                                      self.percent = percent
                                      self.documentLength = length
                                      self.pageSpread = false
                                  },
                                  onTap: toggleChrome,
                                  onSelection: noteSelection,
                                  highlights: highlights.list(for: article),
                                  pager: pdfPager)
                        .id(article.id)
                        .accessibilitySortPriority(1)
                        .task(id: article.id) {
                            liveProgress = article.lastScroll
                            // The outline is read off this thread: a long PDF is a
                            // long file to open a second time.
                            chapters = []
                            let fileURL = library.documentURL(for: article)
                            let found = await Task.detached(priority: .utility) {
                                PDFFile.contents(of: fileURL)
                            }.value
                            if !Task.isCancelled { chapters = found }
                        }
                        .modifier(AddLinkPresentation(isCompact: isCompact, isPresented: $showContents) {
                            ContentsSheet(article: article, chapters: chapters,
                                          currentAnchor: PDFFile.currentAnchor(in: chapters, at: page - 1)) { chapter in
                                guard let index = PDFFile.pageIndex(of: chapter) else { return }
                                pdfPager.reveal(pageIndex: index)
                            }
                        })
                        // The app's own callout, over a PDF as over an article.
                        .overlay {
                            GeometryReader { geo in
                                if let selection {
                                    AmberEditMenuOverlay(
                                        selection: selection,
                                        container: geo.size,
                                        actions: actions(for: selection)
                                    ) { action in
                                        performPDF(action, on: selection, in: article)
                                        withAnimation(.easeOut(duration: 0.14)) { self.selection = nil }
                                    }
                                }
                            }
                        }
                        // A passage chosen from the highlights list: turn to its page.
                        .task(id: revealHighlight) {
                            guard let target = revealHighlight,
                                  let mark = highlights.highlight(target, in: article),
                                  let page = mark.pageIndex else { return }
                            // The line of it nearest the top of the page: PDF space
                            // counts up from the foot.
                            let top = mark.boxes?.map(\.rect).max { $0.maxY < $1.maxY }
                            pdfPager.reveal(pageIndex: page, mark: top)
                            reachedPassage()
                        }
                        .overlay {
                            if pageCount > 1, isCompact, scrubberHeight > 0 {
                                ScrubberGround(height: scrubberHeight)
                            }
                        }
                        // Under the island and the bar, faded out, as an article is.
                        .mask { pageMask }
                        .ignoresSafeArea(.container, edges: [.top, .bottom])

                    // A few short pages can all be on the glass at once, and then
                    // there is nowhere to travel and nothing to count.
                    if pageCount > 1, documentLength > 0 {
                        PageScrubber(page: page,
                                     total: pageCount,
                                     percent: percent,
                                     style: Binding(get: { settings.pdfProgressStyle },
                                                    set: { settings.pdfProgressStyle = $0 }),
                                     available: pageHeight,
                                     documentLength: documentLength,
                                     summoned: chromeVisible,
                                     turn: { pdfPager.turn($0) }) { velocity in
                            pdfPager.autoScroll(velocity)
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, 18)
                    }
                }
                .background { HeightReader(height: $pageHeight) }
                .onPreferenceChange(ScrubberFootprint.self) { scrubberHeight = $0 }
                .onDisappear { pdfPager.stop() }
            } else {
                articleContent(for: article)
            }

        case .pending:
            settingType(for: article)

        case .failed where article.isPDF && !article.hasWebAddress:
            // Came in as a file, so there is no page to offer in the browser instead.
            message(icon: "text.badge.xmark",
                    title: String(localized: "This PDF couldn't be opened."),
                    detail: library.lastError ?? String(localized: "Something about this file's contents wasn't readable.")) {
                Button("Try again") { library.retry(article) }
                    .buttonStyle(AmberButtonStyle(kind: .solid))
            }

        case .failed where article.isBook:
            message(icon: "text.badge.xmark",
                    title: String(localized: "This book couldn't be opened."),
                    detail: library.lastError ?? String(localized: "Something about this file's contents wasn't readable.")) {
                Button("Try again") { library.retry(article) }
                    .buttonStyle(AmberButtonStyle(kind: .solid))
            }

        case .failed:
            message(icon: "text.badge.xmark",
                    title: String(localized: "No article text on that page."),
                    detail: String(localized: "Some pages build their text after loading, and a few just aren't articles. You can still read it in the amber browser.")) {
                HStack(spacing: 10) {
                    Button("Try again") { library.retry(article) }
                        .buttonStyle(AmberButtonStyle(kind: .outline))
                    Button("Open in browser") { onOpenLink(article.url) }
                        .buttonStyle(AmberButtonStyle(kind: .solid))
                }
            }
        }
    }

    /// An article's page, from the text held for it — see `Library.LoadedBody`.
    ///
    /// Held rather than read here. This view is redrawn on every scroll report, which
    /// is every frame of a scroll, and reading the file on each of them was a novel's
    /// worth of bytes per frame. The text is read once, off this thread, and again only
    /// when its stamp moves — the file rewritten, or the article read again.
    @ViewBuilder
    private func articleContent(for article: SavedArticle) -> some View {
        let stamp = library.bodyStamp(for: article)
        ZStack {
            if let loaded = loadedBody, loaded.stamp == stamp {
                if let body = loaded.text {
                    articlePage(for: article, body: body)
                } else {
                    message(icon: "doc.questionmark",
                            title: String(localized: "The saved text went missing."),
                            detail: String(localized: "Read it again to fetch a fresh copy.")) {
                        Button("Read it again") { library.retry(article) }
                            .buttonStyle(AmberButtonStyle(kind: .solid))
                    }
                }
            } else {
                settingType(for: article)
            }
        }
        .task(id: stamp) {
            loadedBody = await library.loadBody(for: article, stamp: stamp)
        }
    }

    private func settingType(for article: SavedArticle) -> some View {
        VStack(spacing: 18) {
            AmberSpinner()
            Text(article.isBook ? "Opening the book…" : "Setting the type…")
                .scaledFont(size: 15, design: .serif)
                .foregroundStyle(amber.inkMuted)
            Text(article.sourceLabel)
                .scaledFont(size: 11, weight: .medium)
                .tracking(0.6)
                .foregroundStyle(amber.inkFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Where the page is let show at its top. Clear over the band that has to stay
    /// clear — just the top of the island's band with the bar away, all of it and the
    /// bar with the bar down — then a soft edge into the page.
    private var topFade: some View {
        let clear = chromeVisible ? safeTop + barHeight : safeTop * 0.6
        let soft: CGFloat = chromeVisible ? 14 : max(safeTop * 0.5, 14) + 14
        return VStack(spacing: 0) {
            Color.clear.frame(height: clear)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: soft)
            Color.black
        }
    }

    /// What a page is seen through, an article's or a PDF's.
    private var pageMask: some View {
        ZStack(alignment: .topTrailing) {
            topFade
            // Expanded under the camera band, the page keeps a soft corner clear of
            // the lens.
            CameraCutout(strip: cameraStrip)
        }
        .compositingGroup()
    }

    private func articlePage(for article: SavedArticle, body: String) -> some View {
        // The page runs to the physical bottom of the glass; the scrubber does
        // not. It is a control, so it stays a sibling of the web view rather than
        // an overlay on it — that keeps it inside the safe area and off the home
        // indicator, which on a phone reaches 34pt up from the bezel.
        ZStack(alignment: .bottomTrailing) {
            ReaderWebView(
                article: article,
                body: body,
                palette: settings.palette,
                settings: settings,
                topRoom: Double(safeTop + barHeight),
                bottomRoom: Double(safeBottom),
                topInset: Double(safeTop),
                paged: paged,
                onProgress: { p in noteProgress(p, in: article) },
                onOpenLink: onOpenLink,
                onTap: toggleChrome,
                onParagraph: { text in
                    guard voiceOver, selection == nil else { return }
                    withAnimation(.easeOut(duration: 0.16)) { paragraph = text }
                    Speech.screenChanged()
                },
                onSelection: noteSelection,
                onPages: { report in
                    page = report.page
                    pageCount = report.total
                    percent = report.percent
                    documentLength = report.length
                    pageSpread = report.spread
                },
                onChapter: { anchor in noteChapter(anchor, in: article) },
                highlights: highlights.list(for: article),
                revealHighlight: revealHighlight,
                onRevealed: reachedPassage,
                onHighlight: { mark in keep(mark, in: article) },
                onMarkTap: { id in
                    guard let mark = highlights.highlight(id, in: article) else { return }
                    withAnimation(.drawer) { openMark = mark }
                },
                onHighlightBreaks: { found in highlights.setBreaks(found, in: article) },
                bridge: bridge
            )
            .id(article.id)
            // The page before the scrubber that sits over its corner.
            .accessibilitySortPriority(1)
            .task(id: article.id) {
                liveProgress = article.lastScroll
                chapters = article.isBook ? BookContents.read(for: article, store: .shared) : []
                currentChapterAnchor = nil
            }
            .modifier(AddLinkPresentation(isCompact: isCompact, isPresented: $showContents) {
                ContentsSheet(article: article, chapters: chapters,
                             currentAnchor: currentChapterAnchor) { chapter in
                    bridge.runJavaScript("window.__ag && window.__ag.goto('\(chapter.href)');")
                }
            })
            // The ground goes on the page, not on the control, so it can be the
            // page — and it runs to the bezel with it, so the pool has no edge
            // where the safe area starts. Under the callout, so a selection made
            // down in that corner still reads.
            .overlay {
                if pageCount > 1, isCompact, scrubberHeight > 0 {
                    ScrubberGround(height: scrubberHeight)
                        .transition(.opacity.animation(.easeOut(duration: 0.22)))
                }
            }
            // The callout is drawn by the app, over the page, because the system
            // one is presented in its own window and cannot be given a colour.
            .overlay {
                GeometryReader { geo in
                    // Under the callout, which keeps its room clear of them.
                    SelectionGrips(selection: selection, web: bridge, isGripping: $gripping)
                    if let selection {
                        AmberEditMenuOverlay(
                            selection: selection,
                            container: geo.size,
                            actions: actions(for: selection)
                        ) { action in
                            if !handleShared(action, on: selection, in: article) {
                                WebEditor.perform(action, on: bridge, selection: selection,
                                                  search: { onOpenLink(searchURL(for: $0)) })
                            }
                            withAnimation(.easeOut(duration: 0.14)) { self.selection = nil }
                        }
                    }
                }
            }
            // The page runs under the island and fades out there rather than stopping
            // at a hard edge, and when the bar is down it fades out beneath that.
            .mask { pageMask }
            // The web view is otherwise inset by the home-indicator safe area, which
            // left a visible ledge where the document's fill stopped — and at the top it
            // stopped short of the island.
            .ignoresSafeArea(.container, edges: [.top, .bottom])

            if pageCount > 1 {
                PageScrubber(page: page,
                             total: pageCount,
                             percent: percent,
                             style: Binding(get: { settings.progressStyle },
                                            set: { settings.progressStyle = $0 }),
                             available: pageHeight,
                             // A spread's length is its width, which a page count
                             // taken in screen heights would understate.
                             documentLength: pageSpread ? documentLength : 0,
                             spread: pageSpread,
                             summoned: chromeVisible,
                             turn: { bridge.runJavaScript("window.__agPager && window.__agPager.step(\($0));") }) { velocity in
                    bridge.runJavaScript("window.__agPager && window.__agPager.autoScroll(\(velocity));")
                }
                .padding(.trailing, 16)
                .padding(.bottom, 18)
            }
        }
        // Measured from behind rather than around: the scrubber's tap is a
        // zero-distance drag competing with WebKit's own recognisers, and it
        // does not survive another layout container being put in its way.
        .background { HeightReader(height: $pageHeight) }
        .onPreferenceChange(ScrubberFootprint.self) { scrubberHeight = $0 }
    }

    @ViewBuilder
    private func message<Actions: View>(icon: String, title: String, detail: String,
                                        @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .scaledFont(size: 30, weight: .light)
                .foregroundStyle(amber.inkFaint)
                .accessibilityHidden(true)
            Text(title)
                .scaledFont(size: 19, weight: .medium, design: .serif)
                .foregroundStyle(amber.inkStrong)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .scaledFont(size: 13)
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .foregroundStyle(amber.inkMuted)
                .frame(maxWidth: 380)
            actions().padding(.top, 6)
        }
        .padding(isCompact ? 26 : 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Empty

    private var splash: some View {
        VStack(spacing: 0) {
            HStack {
                if controlsTrailing { Spacer() }
                if !controlsRailed { drawerButton }
                if !controlsTrailing { Spacer() }
                if controlsTrailing { CameraStripCollapse() }
            }
            .clearOfCameraStrip(cameraStrip)
            .padding(12)

            Spacer()
            // The couplet is set to the glass it is on: at 40pt its first line needs more
            // width than a phone has, and the line breaks are the whole point of it — so
            // the type gives way rather than the wrap.
            Text("Soft on the eyes,\nwarmth for the soul.")
                .font(.system(size: isCompact ? 27 : 40, weight: .regular, design: .serif))
                .multilineTextAlignment(.center)
                .lineSpacing(isCompact ? 4 : 6)
                .foregroundStyle(amber.inkStrong)
                .padding(.horizontal, isCompact ? 26 : 40)
            // The page beside the drawer at rest. It points at nothing to do but the
            // one thing worth doing next, when there is one: going back to the article
            // that was being read. A phone never rests here — see `drawerPinned`.
            if let current = library.continueReading {
                Button { onOpenArticle(current) } label: {
                    VStack(spacing: 4) {
                        Text("Continue")
                            .scaledFont(size: 11, weight: .semibold)
                            .tracking(1.2)
                            .textCase(.uppercase)
                            .foregroundStyle(amber.inkFaint)
                        Text(current.displayTitle)
                            .scaledFont(size: isCompact ? 15 : 17, design: .serif)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .inkStyle(amber.inkMuted, emojiIn: current.displayTitle)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Continue: \(current.displayTitle)"))
                .padding(.horizontal, 26)
                .padding(.top, isCompact ? 18 : 26)
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One sitting with one article, from opening it to putting it down.
private struct ReadingSitting {
    var article: SavedArticle.ID?
    /// Where the page was when it opened — an article opened already at its end has not
    /// been read to it tonight.
    var openedAt: Double = 0
    var began = Date.now
    var reachedEnd = false
    /// The book chapter on screen, when it came on, and how far through the book it was.
    var chapter: String?
    var chapterSince = Date.now
    var chapterFrom: Double = 0
    /// Something was finished in this sitting.
    var counted = false
}

/// A spinner made of ticks on the amber ramp — no system accent color anywhere near it.
struct AmberSpinner: View {
    @Environment(\.amber) private var amber
    @State private var phase = 0

    private let count = 12

    var body: some View {
        ZStack {
            ForEach(0..<count, id: \.self) { i in
                let distance = Double((i - phase + count) % count) / Double(count)
                Capsule()
                    .fill(amber.color(0.12 + 0.62 * distance))
                    .frame(width: 2.5, height: 8)
                    .offset(y: -12)
                    .rotationEffect(.degrees(Double(i) / Double(count) * 360))
            }
        }
        .frame(width: 34, height: 34)
        // The words beside it say what is being waited for.
        .accessibilityHidden(true)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 70_000_000)
                phase = (phase + 1) % count
            }
        }
    }
}
