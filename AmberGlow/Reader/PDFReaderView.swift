import SwiftUI
import PDFKit

/// A handle on the open PDF: drives its scrolling, and lets go of a selection.
///
/// An article is driven by a script in its own document. A PDF has no document of ours to
/// put a script in, so the same jobs are done through the view — which, now that PDFKit
/// renders it rather than WebKit, is a view that will answer.
@MainActor
final class PDFPager: NSObject {
    weak var view: PDFView? {
        didSet {
            // One pager, every PDF opened. A page asked of the last document says
            // nothing about where this one should open: left standing, it kept every
            // PDF after it from being put back where the reader left off.
            laidOut = false
            if askedOfView { pendingPage = nil; pendingMark = nil }
            askedOfView = pendingPage != nil
            if pendingPage == nil { wentToPage = false }
            asked = nil
            stop()
        }
    }
    weak var scrollView: UIScrollView?
    /// Told when a page is turned to, since at the foot of the document the page can
    /// change without the scroll moving, and nothing else would say so.
    var onTurn: (() -> Void)?

    /// A page asked for before it could be turned to. Held rather than dropped: opening
    /// a PDF from the highlights list asks for the page in the same breath as opening the
    /// document, and which of the two lands first is not ours to decide — nor is there
    /// anywhere to turn until the document has been laid out. Turned to before then,
    /// the page stayed where it opened, on the first, with the mark some pages on.
    private var pendingPage: Int?
    /// Where on that page the passage asked for is, in the page's own coordinates. Nil
    /// for a page asked for whole — a chapter, from the contents.
    private var pendingMark: CGRect?
    /// Whether that page was asked of the view there is now, and not of one to come.
    private var askedOfView = false
    /// True once the document's pages have somewhere to be scrolled to — see
    /// `didLayOut`.
    private var laidOut = false
    /// True once a particular page has been asked for, so the coordinator's restore of
    /// the last-read position stands down — the reader said where they wanted to be.
    private(set) var wentToPage = false

    /// The page last turned to, and where the scroll stood once it had been. Near the
    /// foot of the document a page cannot be brought to the top of the glass, and what
    /// is up there instead is some page before it: until the reader moves, the page
    /// they asked for is the page they are on.
    private var asked: (index: Int, offset: CGFloat)?

    private var link: CADisplayLink?
    private var velocity: Double = 0
    private var lastFrame: CFTimeInterval = 0
    /// Where the travel has got to, in full. The scroll view rounds what it is given to
    /// a whole pixel, so a gentle pull — less than half a pixel a frame — added to what
    /// it says back was rounded away every time and never went anywhere.
    private var travelled: CGFloat = 0

    // MARK: - Where we are

    /// How far the scroll can go, from the first page clear of the bar to the last one
    /// clear of the home indicator.
    var range: ClosedRange<CGFloat> {
        guard let scroll = scrollView else { return 0...0 }
        let inset = scroll.adjustedContentInset
        let top = -inset.top
        return top...max(top, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
    }

    /// Whether there is anywhere to travel: false for a document the glass holds whole.
    var canScroll: Bool { range.upperBound - range.lowerBound > 1 }

    /// How far through the document the scroll is, or nil where it cannot scroll.
    var fraction: Double? {
        guard canScroll, let scroll = scrollView else { return nil }
        let range = range
        let along = (scroll.contentOffset.y - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(1, max(0, Double(along)))
    }

    /// Put the scroll where `fraction` says it was.
    func restore(_ fraction: Double) {
        guard let scroll = scrollView else { return }
        let range = range
        scroll.contentOffset.y = range.lowerBound
            + (range.upperBound - range.lowerBound) * CGFloat(min(1, max(0, fraction)))
    }

    /// Keeps the bar's room at the top of the document, and the home indicator's at its
    /// foot. The line under the bar stays under it when the room changes, so a document
    /// still at its top stays there.
    func setRoom(top: CGFloat, bottom: CGFloat) {
        guard let scroll = scrollView else { return }
        let inset = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        guard scroll.contentInset != inset else { return }
        let line = scroll.contentOffset.y + scroll.contentInset.top
        scroll.contentInset = inset
        scroll.contentOffset.y = line - top
    }

    /// Whether the document is being set to a new width, when where the scroll stands
    /// means nothing and is not to be reported.
    private(set) var isResizing = false

    /// Marks the line under the bar before the document is set to a new width, and
    /// gives back what puts it there again after.
    func keepPlace() -> () -> Void {
        guard laidOut, let view, let scroll = scrollView,
              let count = view.document?.pageCount, count > 0 else { return {} }
        let room = scroll.adjustedContentInset.top
        let index = page(at: scroll.contentOffset.y + room, of: count)
        guard let page = view.document?.page(at: index) else { return {} }
        let line = view.convert(CGPoint(x: view.bounds.midX, y: room), to: page).y
        let put: () -> Void = { [weak self] in
            guard let self, let scroll = self.scrollView,
                  let mark = self.frame(of: CGRect(x: page.bounds(for: view.displayBox).minX, y: line,
                                                   width: 1, height: 0), on: page) else { return }
            let range = self.range
            scroll.contentOffset.y = min(range.upperBound,
                                         max(range.lowerBound, mark.minY - scroll.adjustedContentInset.top))
        }
        isResizing = true
        return { [weak self] in
            put()
            // PDFKit goes on laying out after the pass it is told in, as when it opens.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isResizing = false
                    guard self.view === view else { return }
                    view.layoutIfNeeded()
                    put()
                    self.onTurn?()
                }
            }
        }
    }

    /// The page being read, counted from nought.
    ///
    /// Worked out from where the pages lie rather than asked of `currentPage`, which
    /// PDFKit brings up to date only once the scroll has gone quiet. Under the scrubber
    /// it never does until the thumb is let go, and the count stood still while the
    /// pages went by.
    ///
    /// It is the first page with half of itself still showing — or, zoomed past the
    /// glass, half a glass of it. Over the last screenful the line it is read from
    /// slides down to the foot, or the last pages of a document whose sheets are
    /// shorter than the glass would never be counted at all.
    var pageIndex: Int {
        guard let scroll = scrollView, let count = view?.document?.pageCount, count > 0 else { return 0 }
        let offset = scroll.contentOffset.y
        if let asked {
            if abs(asked.offset - offset) < 1 { return min(asked.index, count - 1) }
            self.asked = nil
        }
        let inset = scroll.adjustedContentInset
        let top = offset + inset.top
        let glass = max(1, scroll.bounds.height - inset.top - inset.bottom)

        var index = page(at: top, of: count)
        if let frame = frame(of: index), index < count - 1,
           frame.maxY - top < min(frame.height, glass) / 2 { index += 1 }

        let range = range
        let last = min(glass, range.upperBound - range.lowerBound)
        let left = range.upperBound - offset
        if last > 1, left < last {
            index = max(index, page(at: top + glass * (1 - max(0, left) / last), of: count))
        }
        return index
    }

    /// The page lying across `y`, or the next one down where `y` falls between two.
    /// Halved down to rather than walked to: this is asked on every frame of a scroll,
    /// and a document can have a thousand pages.
    private func page(at y: CGFloat, of count: Int) -> Int {
        var low = 0, high = count - 1
        while low < high {
            let middle = (low + high) / 2
            guard let frame = frame(of: middle) else { return low }
            if frame.maxY > y { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// Where a page lies in the scrolled document.
    private func frame(of index: Int) -> CGRect? {
        guard let view, let page = view.document?.page(at: index) else { return nil }
        return frame(of: page.bounds(for: view.displayBox), on: page)
    }

    private func frame(of box: CGRect, on page: PDFPage) -> CGRect? {
        guard let view, let scroll = scrollView else { return nil }
        return scroll.convert(view.convert(box, from: page), from: view)
    }

    // MARK: - Travelling

    /// Points per second, signed. Zero stops. Ticked from a display link for the same
    /// reason the article's loop is ticked from `requestAnimationFrame` — the movement
    /// should land on the frames it is being drawn into.
    func autoScroll(_ points: Double) {
        velocity = points
        guard points != 0 else { stop(); return }
        guard link == nil else { return }
        // Still coasting from a flick, the page would be pulled two ways at once.
        if let scroll = scrollView {
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            travelled = scroll.contentOffset.y
        }
        lastFrame = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// A page on or back, for VoiceOver's swipe on the scrubber.
    func turn(_ direction: Int) {
        guard let document = view?.document else { return }
        let index = min(document.pageCount - 1, max(0, pageIndex + direction))
        guard let page = document.page(at: index) else { return }
        go(to: page)
    }

    func stop() {
        link?.invalidate()
        link = nil
        velocity = 0
    }

    func clearSelection() {
        view?.clearSelection()
    }

    /// Anchors what is selected right now, so the app can keep it.
    ///
    /// A PDF has no text of ours to count through, so a passage is pinned the way PDFKit
    /// itself pins one: to a page, and to the line boxes it covers on that page. Only the
    /// first page's lines are taken. A selection dragged across a page break would need a
    /// second anchor to draw the rest, and a page is the unit a PDF's own annotations are
    /// stored in — the passage's text is kept whole either way.
    func captureSelection() -> Highlight? {
        guard let view, let document = view.document,
              let selection = view.currentSelection,
              let text = selection.string, !text.trimmingCharacters(in: .whitespaces).isEmpty,
              let page = selection.pages.first else { return nil }
        let index = document.index(for: page)
        var boxes = selection.selectionsByLine().compactMap { line -> Highlight.Box? in
            guard let linePage = line.pages.first, document.index(for: linePage) == index else {
                return nil
            }
            return Highlight.Box(line.bounds(for: linePage))
        }
        if boxes.isEmpty { boxes = [Highlight.Box(selection.bounds(for: page))] }
        let pages = max(1, document.pageCount - 1)
        return Highlight(text: text,
                         pageIndex: index,
                         boxes: boxes,
                         progress: Double(index) / Double(pages))
    }

    /// Turn to the page a marked passage is on — the jump from the highlights list.
    func reveal(pageIndex: Int, mark: CGRect? = nil) {
        pendingPage = pageIndex
        pendingMark = mark
        askedOfView = view != nil
        wentToPage = true
        goToPendingPage()
    }

    /// The document is laid out: its pages are where they will be, and one can be
    /// turned to. Told by the view's coordinator, at the moment it would otherwise put
    /// the reader back where they left off.
    func didLayOut() {
        laidOut = true
        goToPendingPage()
    }

    private func goToPendingPage() {
        guard laidOut, let pageIndex = pendingPage,
              let view, let document = view.document,
              pageIndex >= 0, pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else { return }
        let mark = pendingMark
        pendingPage = nil
        pendingMark = nil
        // To the passage, not to the top of the page it is on, and to the upper part of
        // the glass: its card comes up over the middle, and half of a page set at the
        // top of a phone stands behind it.
        go(to: page, at: mark, lead: view.bounds.height * 0.08)
    }

    /// Brings a page up to just under the bar's room, or a passage on it, with `lead`
    /// kept above.
    ///
    /// Done here rather than by `PDFView.go(to:)`, which knows nothing of the room kept
    /// at the top and would put the page's first lines under the bar.
    func go(to page: PDFPage, at mark: CGRect? = nil, lead: CGFloat = 0) {
        guard let view, let scroll = scrollView, let document = view.document,
              let sheet = frame(of: page.bounds(for: view.displayBox), on: page) else { return }
        stop()
        var target = CGPoint(x: scroll.contentOffset.x, y: sheet.minY)
        if let mark, let passage = frame(of: mark, on: page) {
            // Never above the page's own top: that is the page before.
            target.y = max(sheet.minY, passage.minY - lead)
            // Zoomed in, the passage can be off to one side.
            let across = scroll.contentOffset.x...(scroll.contentOffset.x + scroll.bounds.width)
            let furthest = max(0, scroll.contentSize.width - scroll.bounds.width)
            if furthest > 0, !across.contains(passage.minX) || !across.contains(passage.maxX) {
                target.x = min(furthest, max(0, passage.minX - 24))
            }
        }
        let range = range
        target.y = min(range.upperBound, max(range.lowerBound, target.y - scroll.adjustedContentInset.top))
        asked = nil
        scroll.setContentOffset(target, animated: false)
        asked = (document.index(for: page), scroll.contentOffset.y)
        onTurn?()
    }

    /// Where a link in the document leads: a height on a page, or a page and no more.
    func follow(_ destination: PDFDestination) {
        guard let page = destination.page else { return }
        let y = destination.point.y
        guard y != kPDFDestinationUnspecifiedValue else { go(to: page); return }
        go(to: page, at: CGRect(x: page.bounds(for: view?.displayBox ?? .cropBox).minX, y: y, width: 1, height: 0))
    }

    @objc private func step() {
        guard let scroll = scrollView else { stop(); return }
        let now = CACurrentMediaTime()
        let elapsed = min(0.05, now - lastFrame)
        lastFrame = now
        // Moved by something else since — a finger, a pinch — it carries on from there.
        if abs(travelled - scroll.contentOffset.y) > 1 { travelled = scroll.contentOffset.y }
        let range = range
        travelled = min(range.upperBound, max(range.lowerBound, travelled + velocity * elapsed))
        scroll.contentOffset.y = travelled
    }
}

/// Shows a saved PDF, lit like everything else.
///
/// A PDF has no document of ours to restyle, so it cannot be re-typeset the way an article
/// is. What it can be is filtered: the pages are rendered and the same grayscale-then-amber
/// mapping the browser uses is applied to the rendered view, so a white page becomes the
/// panel's page and the type becomes ink. At night the mapping is inverted, exactly as it
/// is for a web page written for a light ground.
///
/// Rendered by PDFKit rather than by a web view, which is a change of engine and not only
/// of class. A `WKWebView` will show a PDF but will not say anything about it: it draws its
/// own page indicator that has to be found by class name and hidden, it draws the grey desk
/// the pages sit on inside its own process where the colour can be neither read nor
/// matched, it loses the document whenever the content process is jettisoned, and it will
/// not say a word about what the reader has selected — which is what finally settled it,
/// since the app draws its own edit menu everywhere else and could not here. `PDFView`
/// answers all four: no indicator, a background colour that is ours to set, no separate
/// process to lose, and `currentSelection` for the text and where it sits.
struct PDFReaderView: View {
    @Environment(DisplaySettings.self) private var settings

    let fileURL: URL
    /// Where the reader left off, as a fraction.
    var initialProgress: Double = 0
    /// Room kept at the top of the document for the island and the bar, and at its foot
    /// for the home indicator. The page runs under both.
    var topRoom: CGFloat = 0
    var bottomRoom: CGFloat = 0
    var onProgress: (Double) -> Void = { _ in }
    /// page, total, fraction read, and the document's length in points — nought for a
    /// document the glass holds whole, which has nowhere to be scrolled to.
    var onPages: (Int, Int, Double, CGFloat) -> Void = { _, _, _, _ in }
    /// A bare tap on the page, which puts the chrome away as it does in an article.
    var onTap: () -> Void = {}
    /// What the reader has selected, in the view's own coordinates, or nil for nothing.
    var onSelection: (WebSelection?) -> Void = { _ in }
    /// What is marked in this document, painted onto the pages as annotations.
    var highlights: [Highlight] = []
    let pager: PDFPager

    /// Where a white page lands, matching the app's own surfaces.
    private let pageLevel = 0.88

    private var isNight: Bool { settings.polarity == .night }

    var body: some View {
        PDFDocumentView(fileURL: fileURL,
                        initialProgress: initialProgress,
                        topRoom: topRoom,
                        bottomRoom: bottomRoom,
                        onProgress: onProgress,
                        onPages: onPages,
                        onTap: onTap,
                        onSelection: onSelection,
                        highlights: highlights,
                        pager: pager)
            .amberInk(pageLevel: pageLevel, isNight: isNight)
            // Light laid over the pages, not anything on them: VoiceOver goes through to
            // PDFKit's own reading of the text underneath.
            .overlay { BacklightBloom(level: isNight ? 0.0 : pageLevel).accessibilityHidden(true) }
            // The lattice, painted back on over the top.
            //
            // Everywhere else in the app it comes through from `GlowSurface`, which is
            // the only surface there is — the article reader's document is transparent
            // and the grid shows through it. A PDF is opaque and covers that surface
            // completely, so the page arrives smooth while every other page in the app is
            // textured. Same reason the bloom above is painted back on, and in the same
            // order the surface itself stacks them: bloom under, lattice over.
            .overlay {
                if settings.showTexture { PixelGrid().accessibilityHidden(true) }
            }
    }
}

private struct PDFDocumentView: UIViewRepresentable {
    let fileURL: URL
    var initialProgress: Double
    var topRoom: CGFloat
    var bottomRoom: CGFloat
    var onProgress: (Double) -> Void
    var onPages: (Int, Int, Double, CGFloat) -> Void
    var onTap: () -> Void
    var onSelection: (WebSelection?) -> Void
    var highlights: [Highlight]
    let pager: PDFPager

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PDFView {
        let view = AmberPDFView()
        let document = PDFDocument(url: fileURL)
        // Set before the view asks for a page, or the pages it already made are the
        // plain kind and none of them will draw an edge.
        document?.delegate = context.coordinator
        view.document = document
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        // Enough of a gap that a page turn reads as one. The gap is background, and the
        // background is the page colour, so this buys the rhythm of pages without
        // bringing back a desk to put them on.
        view.pageBreakMargins = UIEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        // White, for the same reason every other filtered surface in the app is white:
        // the page is mapped luminance-first onto the ramp, and white is what comes out
        // of that as the page colour exactly. The desk the pages sit on is therefore the
        // page colour too, and so is the ground past the end of the document — one
        // surface, with no seam anywhere for the eye to catch on. This is the thing a
        // web view would not give up: it drew that desk in another process.
        view.backgroundColor = .white
        // No shadow: PDFKit's is grey, and grey lands somewhere down the ramp. A page
        // says where it ends by drawing its own rule instead — see `AmberPDFPage`.
        view.pageShadowsEnabled = false
        view.subviews.compactMap { $0 as? UIScrollView }.first
            .map {
                $0.showsVerticalScrollIndicator = false
                // The room is ours to keep — see `PDFPager.setRoom`. Left to add the
                // safe area on top of it, the scroll view would keep the island's twice.
                $0.contentInsetAdjustmentBehavior = .never
            }

        pager.view = view
        view.onResize = { [weak pager] in pager?.keepPlace() ?? {} }
        view.onGo = { [weak pager] destination in pager?.follow(destination) }
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.parent = self
        pager.setRoom(top: topRoom, bottom: bottomRoom)
        context.coordinator.applyHighlights(highlights, to: view)
    }

    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, PDFDocumentDelegate {
        /// Every page drawn is one that draws its own edge.
        func classForPage() -> AnyClass { AmberPDFPage.self }

        var parent: PDFDocumentView
        private weak var view: PDFView?
        private var offsetToken: NSKeyValueObservation?
        private var sizeToken: NSKeyValueObservation?
        /// Laid out, and at the place it should open at. Nothing is reported before then,
        /// or the first page would be saved as where the reader had got to.
        private var restored = false
        private var settling = false
        /// What is drawn on the pages now, so a redraw is only paid for when the set has
        /// changed — `updateUIView` runs on every glow tweak.
        private var drawnMarks: String?

        init(_ parent: PDFDocumentView) { self.parent = parent }

        func attach(to view: PDFView) {
            self.view = view

            NotificationCenter.default.addObserver(
                self, selector: #selector(selectionChanged),
                name: .PDFViewSelectionChanged, object: view)

            // The scroll view is PDFKit's own and not offered by name, so it is found
            // rather than asked for. Everything that needs it degrades quietly if it is
            // ever not there: the position stops being reported and the scrubber stops
            // travelling, and the document still reads.
            if let scroll = view.subviews.compactMap({ $0 as? UIScrollView }).first {
                parent.pager.scrollView = scroll
                parent.pager.setRoom(top: parent.topRoom, bottom: parent.bottomRoom)
                parent.pager.onTurn = { [weak self, weak scroll] in
                    if let scroll { self?.report(scroll) }
                }
                offsetToken = scroll.observe(\.contentOffset, options: [.new]) { [weak self] s, _ in
                    MainActor.assumeIsolated { self?.settle(s) }
                }
                sizeToken = scroll.observe(\.contentSize, options: [.new]) { [weak self] s, _ in
                    MainActor.assumeIsolated { self?.settle(s) }
                }
            }

            let tap = UITapGestureRecognizer(target: self, action: #selector(pageTapped))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            view.addGestureRecognizer(tap)

            applyHighlights(parent.highlights, to: view)
        }

        /// Paints the marked passages onto the pages.
        ///
        /// PDFKit already knows how to draw a highlight, so it draws them — as its own
        /// annotations, in a grey that the view's grayscale-then-amber mapping lands
        /// somewhere sensible on the ramp, the same way it lands the type. They are
        /// annotations on the open document only: nothing is ever written back to the
        /// file, which stays exactly the bytes that were downloaded. The marks live in
        /// the sidecar next to it.
        ///
        /// Ours are recognised by what is in `contents`, so a document that arrived with
        /// annotations of its own keeps them.
        func applyHighlights(_ list: [Highlight], to view: PDFView) {
            let key = list.map { "\($0.id.uuidString):\($0.hasNote)" }.joined(separator: ",")
            guard key != drawnMarks, let document = view.document else { return }
            drawnMarks = key

            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                for annotation in page.annotations
                where annotation.contents?.hasPrefix(Self.markPrefix) == true {
                    page.removeAnnotation(annotation)
                }
            }

            for mark in list {
                guard let index = mark.pageIndex, let boxes = mark.boxes,
                      let page = document.page(at: index) else { continue }
                for box in boxes {
                    let annotation = PDFAnnotation(bounds: box.rect, forType: .highlight,
                                                   withProperties: nil)
                    annotation.color = UIColor(white: mark.hasNote ? 0.44 : 0.58, alpha: 1)
                    annotation.contents = Self.markPrefix + mark.id.uuidString
                    page.addAnnotation(annotation)
                }
            }
        }

        private static let markPrefix = "amber-highlight:"

        func detach() {
            NotificationCenter.default.removeObserver(self)
            offsetToken = nil
            sizeToken = nil
        }

        // MARK: - Where we are

        @MainActor
        private func settle(_ scroll: UIScrollView) {
            restoreIfNeeded(scroll)
            report(scroll)
            // The callout stands beside the words, so it goes where they go.
            if let view, view.currentSelection != nil { report(selectionOf: view) }
        }

        @MainActor
        private func restoreIfNeeded(_ scroll: UIScrollView) {
            guard !restored, !settling, scroll.bounds.height > 0,
                  scroll.contentSize.height > 0 else { return }
            settling = true
            let place = parent.initialProgress > 0.001 ? parent.initialProgress : 0
            // Near enough for the first frame, so the page is not seen to jump.
            if !parent.pager.wentToPage { parent.pager.restore(place) }
            // And exactly, a turn of the loop on. This is told from inside the layout
            // pass that first gives the document a size, and that is its full size:
            // PDFKit fits it to the glass over the several passes that follow, and a
            // place found before they are done is not the same place after.
            DispatchQueue.main.async { [weak self, weak scroll] in
                MainActor.assumeIsolated {
                    guard let self, let scroll, let view = self.view,
                          self.parent.pager.view === view else { return }
                    view.layoutIfNeeded()
                    self.restored = true
                    // A page was asked for while the document was still laying out. It
                    // is turned to now, and restoring where the reader left off would
                    // pull them straight back off it.
                    self.parent.pager.didLayOut()
                    if !self.parent.pager.wentToPage { self.parent.pager.restore(place) }
                    self.report(scroll)
                }
            }
        }

        @MainActor
        private func report(_ scroll: UIScrollView) {
            guard restored, !parent.pager.isResizing, let document = view?.document,
                  scroll.bounds.height > 0, scroll.contentSize.height > 0 else { return }
            let total = max(1, document.pageCount)
            let page = parent.pager.pageIndex + 1
            // Nothing to scroll is still a document open, and has to be said: kept quiet
            // about, a single page wore the count of whatever was open before it.
            guard let percent = parent.pager.fraction else {
                parent.onPages(page, total, 0, 0)
                return
            }
            parent.onPages(page, total, percent, scroll.contentSize.height)
            parent.onProgress(percent)
        }

        // MARK: - What is selected

        @objc private func selectionChanged() {
            MainActor.assumeIsolated {
                guard let view else { return }
                Self.declineSystemMenu(in: view)
                report(selectionOf: view)
            }
        }

        /// Takes off the edit-menu interactions, over and over.
        ///
        /// Refusing through `canPerformAction` is not enough here and was never going to
        /// be: the responder that is asked is PDFKit's own document view, not the
        /// `PDFView` the app subclassed, so the override was never reached. And the
        /// interaction is not there to be found when the view first meets a window — it
        /// arrives with the selection, which is why this runs each time one changes.
        ///
        /// The same move the app's text fields need, for the same reason: the callout is
        /// contributed through the interaction rather than the responder chain, and taking
        /// the interaction away is what actually removes it.
        private static func declineSystemMenu(in view: UIView) {
            for interaction in view.interactions where interaction is UIEditMenuInteraction {
                view.removeInteraction(interaction)
            }
            for sub in view.subviews { declineSystemMenu(in: sub) }
        }

        /// The whole reason the engine changed.
        ///
        /// `currentSelection` gives the text and, through the page it falls on, where it
        /// sits — which is all the app's own edit menu ever needed. A web view showing a
        /// PDF answers neither: its content view claims to be a `UITextInput` and then
        /// reports no text at all.
        @MainActor
        private func report(selectionOf view: PDFView) {
            guard let selection = view.currentSelection,
                  let page = selection.pages.first,
                  let text = selection.string, !text.isEmpty else {
                parent.onSelection(nil)
                return
            }
            let rect = view.convert(selection.bounds(for: page), from: page)
            parent.onSelection(WebSelection(text: text, rect: rect, isEditable: false))
        }

        // MARK: - Tap

        @objc private func pageTapped() {
            // A tap while something is selected is a tap to be done with it, and nothing
            // else — the chrome keeps whatever state it was in. That is what the same tap
            // means over an article, where the page's own script reports the selection
            // away before it reports the tap.
            if let view, view.currentSelection != nil {
                view.clearSelection()
                parent.onSelection(nil)
                return
            }
            parent.onTap()
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// A `PDFView` that declines the system's edit menu.
///
/// The callout is presented in a window of its own, above every filter the app can apply,
/// so it arrives in system grey and blue whatever the panel is set to. The app draws its
/// own over the reader and the browser, and now over this — so the built-in one is refused
/// twice: through the responder chain, and by taking off the interaction that contributes
/// to it on its own, which is the same pair the app's text fields need.
private final class AmberPDFView: PDFView {
    /// A link inside the document, tapped. PDFKit would put the place it leads to at the
    /// very top of the view, which is under the island.
    var onGo: ((PDFDestination) -> Void)?

    override func go(to destination: PDFDestination) {
        if let onGo { onGo(destination) } else { super.go(to: destination) }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    /// Asked before the pages are set to a new width; what it gives back is run after.
    var onResize: (() -> () -> Void)?

    private var laidWidth: CGFloat = 0
    /// The scale that fitted the pages to that width.
    private var fitted: CGFloat = 0

    /// A page that filled the width goes on filling it when the glass is turned.
    ///
    /// `autoScales` would see to that, but raising the floor under the pages — which
    /// turning to landscape does — counts as setting their scale by hand, and PDFKit
    /// stops minding it. Turned upright again, the page kept its landscape size and ran
    /// off the side. A page the reader has pinched is left at the size they gave it.
    override func layoutSubviews() {
        let resized = laidWidth > 0 && bounds.width > 0 && bounds.width != laidWidth
        let filled = fitted > 0 && abs(scaleFactor - fitted) < fitted * 0.01
        let putBack = resized ? onResize?() : nil
        super.layoutSubviews()
        holdTheFloor()
        if resized, filled, scaleFactorForSizeToFit > 0 { scaleFactor = scaleFactorForSizeToFit }
        if bounds.width > 0 {
            laidWidth = bounds.width
            fitted = scaleFactorForSizeToFit
        }
        putBack?()
    }

    /// How far out a PDF may be pinched.
    ///
    /// Left to itself it goes down without end, and somewhere down there the pages stop
    /// being anything to read. Two things bound it, and the looser of them wins.
    ///
    /// The page across the glass is one — on a phone that is already smaller than the
    /// sheet, so there is nothing to be gained by going under it. On a wide panel it is
    /// the other way about: fitting the width blows the sheet up large, and pulling back
    /// to a column with margins either side is a reasonable thing to want. The narrowest
    /// column the reader will set an article in is 600pt, and a page is not worth
    /// shrinking past the point where it would be narrower than that.
    ///
    /// Both are measured at layout rather than when the document arrives, since neither
    /// means anything until the view has been given a size.
    private func holdTheFloor() {
        guard bounds.width > 0 else { return }
        let fit = scaleFactorForSizeToFit
        guard fit > 0 else { return }
        // The widest sheet, which is the one the fit is made to. Taken from whichever
        // page was on the glass, the floor rose and fell as sheets of different sizes
        // went by, and could lift a page off the size it was being read at.
        let column = Self.narrowestColumn / (bounds.width / fit)
        let floor = min(fit, column)
        if minScaleFactor != floor { minScaleFactor = floor }
        if maxScaleFactor < floor * 8 { maxScaleFactor = floor * 8 }
    }

    /// The bottom of the reader's own column range, in points — see `readerColumnPoints`.
    private static let narrowestColumn: CGFloat = 600
}

/// A page that draws its own edge.
///
/// Where a sheet ends is worth seeing. Prose runs straight across a page break — the last
/// line of one and the first of the next are the same sentence — and with nothing to mark
/// the join it reads as a line that has been cut in half rather than a page that has been
/// turned. PDFKit offers a shadow for this, which is grey, and grey is a colour this app
/// does not have. So the page draws a rule at its own boundary instead, and the rule is
/// drawn in grey on purpose: everything here is on its way through the filter, where grey
/// becomes amber and a light grey becomes a shade just off the page.
///
/// Drawn after `super`, so it sits over the sheet rather than under whatever is printed
/// on it. `PDFDocumentDelegate.classForPage()` is what puts this class in play.
final class AmberPDFPage: PDFPage {
    /// Just off white. Through the mapping that is a hair darker than the page, which is
    /// all an edge needs to be — it is there to be found, not to be looked at.
    private static let edge = UIColor(white: 0.86, alpha: 1).cgColor

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        context.saveGState()
        context.setStrokeColor(Self.edge)
        context.setLineWidth(1)
        // Inset by half the line, so the stroke lands on the sheet rather than straddling
        // its edge and losing half its width to whatever is outside.
        context.stroke(bounds(for: box).insetBy(dx: 0.5, dy: 0.5))
        context.restoreGState()
    }
}
