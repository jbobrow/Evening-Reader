import SwiftUI
import ImageIO

/// The library: what has been saved to read, and what was marked in the reading of it.
///
/// Two shelves on one page, and the title is the switch between them. The controls under
/// it are the same two either way — a field to search with and a row of three to arrange
/// by — and they follow the shelf: readings are searched by what they are and sifted
/// into unread, all and archive; passages are searched by what they say and put in
/// order by date, title or source.
struct LibraryPane: View {
    /// Which of the library's two lists is out.
    enum Shelf: CaseIterable {
        case readings, highlights
        var label: String {
            switch self {
            case .readings: return String(localized: "Readings")
            case .highlights: return String(localized: "Highlights")
            }
        }
    }

    @Environment(Library.self) private var library
    @Environment(Highlights.self) private var highlights
    @Environment(DisplaySettings.self) private var settings
    @Environment(\.amber) private var amber
    @Environment(\.controlsTrailing) private var controlsTrailing
    @Environment(\.controlsRailed) private var controlsRailed
    @Environment(\.cameraStrip) private var cameraStrip

    /// Held by the front page, which can open the library on either shelf.
    @Binding var shelf: Shelf
    @Binding var scope: Library.Scope
    @Binding var search: String
    /// The passages' own search. Not the readings': the same word asks a different
    /// question of each shelf, and neither should be left sifted by the other's. Held
    /// above, with the page the shelf opens out into, so the two are one search.
    @Binding var passageSearch: String
    @Binding var selection: SavedArticle.ID?

    var onAdd: () -> Void
    /// Take me to the passage this came off.
    var onOpenHighlight: (SavedArticle, Highlight) -> Void
    /// Opens the passages out across the whole glass. Present only where the drawer is
    /// a column of the screen rather than all of it, and there is more glass to have.
    var onExpandHighlights: (() -> Void)?
    /// Back to the front page this list was pushed in over.
    var onBack: () -> Void
    var onOpened: () -> Void
    var onRequestDelete: (SavedArticle) -> Void
    /// Which row's menu is open, and where in the pane it should hang.
    @State private var rowMenu: (article: SavedArticle, y: CGFloat)?
    @State private var rowFrames: [SavedArticle.ID: CGRect] = [:]
    @State private var searchFocused = false
    /// How far down the header and the controls reach.
    @State private var furniture: CGFloat = 0
    /// The saving half of the tour, asked for from the empty shelf.
    @State private var showSavingGuide = false
    /// Kept, because it is a way of using the shelf rather than a passing look at it:
    /// someone who files by title wants it filed by title the next time too.
    @AppStorage("highlights.order") private var order: HighlightsOrder = .date
    /// The passage whose card is up.
    @State private var showing: ShownHighlight?

    private var items: [SavedArticle] { library.list(scope: scope, search: search) }

    private var passages: [HighlightGroup] {
        highlights.groups(in: library.articles, matching: passageSearch, by: order)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Measured: the rail down the camera band starts below their rules.
            VStack(spacing: 0) {
                header
                Hairline()
                controls
                Hairline()
            }
            .background { HeightReader(height: $furniture) }
            switch shelf {
            case .readings: list
            case .highlights: passageList
            }
        }
        .coordinateSpace(name: "libraryPane")
        .overlay { rowMenuOverlay }
        .overlay { LibraryHighlightCard(showing: $showing, onOpen: onOpenHighlight) }
        // Folded shut, the buttons stand in the camera band — see `CameraStrip`.
        .cameraStripRail(clearance: furniture) {
            AmberIconButton(symbol: "chevron.left", action: onBack)
            AmberIconButton(symbol: "plus", action: onAdd)
        }
        .modifier(AmberFullScreenPresentation(isPresented: $showSavingGuide) {
            OnboardingSheet(savingOnly: true)
        })
        .onAppear { library.checkClipboard() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 2) {
            // Back is first, where the front page is — or last, beside the other
            // button, on glass held in one hand (`controlsTrailing`).
            if !controlsTrailing && !controlsRailed { AmberIconButton(symbol: "chevron.left", action: onBack) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    ForEach(Shelf.allCases, id: \.self) { shelfTitle($0) }
                }
                .accessibilityElement(children: .contain)
                Text(shelfCount)
                    .scaledFont(size: 11, weight: .medium)
                    .tracking(0.6)
                    .foregroundStyle(amber.inkFaint)
            }
            .padding(.leading, controlsTrailing || controlsRailed ? 10 : 4)
            Spacer(minLength: 8)
            if shelf == .highlights, let onExpandHighlights {
                // Prose in a column this narrow is a few words to the line. The same
                // list, with the same search and order, across the whole glass.
                AmberIconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 15,
                                label: String(localized: "Show on the whole screen")) {
                    AmberKeyboardInstaller.putAway()
                    showing = nil
                    onExpandHighlights()
                }
            }
            if !controlsRailed {
                AmberIconButton(symbol: "plus", action: onAdd)
            }
            if controlsTrailing {
                AmberIconButton(symbol: "chevron.left", action: onBack)
                CameraStripCollapse()
            }
        }
        .clearOfCameraStrip(cameraStrip)
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    /// One shelf's name in the header: the one that is out in the page's strong ink, the
    /// other faint beside it, waiting. Both at the title's size and weight, so nothing
    /// in the header moves when they change places.
    private func shelfTitle(_ which: Shelf) -> some View {
        let isOn = shelf == which
        return Button {
            guard !isOn else { return }
            searchFocused = false
            withAnimation(.easeOut(duration: 0.14)) { shelf = which }
        } label: {
            Text(which.label)
                .scaledFont(size: 22, weight: .semibold, design: .serif)
                // Two words where there was one: at the largest type they give a
                // little rather than push the buttons off the header.
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isOn ? amber.inkStrong : amber.inkFaint)
                // A word is a narrow thing to hit. The touch gets the height of the
                // buttons beside it without the header growing to hold it.
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .padding(.vertical, -8)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isHeader, .isSelected] : [])
    }

    private var shelfCount: String {
        switch shelf {
        case .readings:
            return String(localized: "\(library.count(scope: .unread)) unread")
        case .highlights:
            let total = passages.reduce(0) { $0 + $1.marks.count }
            return total == 1 ? String(localized: "1 passage") : String(localized: "\(total) passages")
        }
    }

    /// The field's text, for whichever shelf is out.
    private var query: Binding<String> { shelf == .readings ? $search : $passageSearch }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .scaledFont(size: 13)
                    .foregroundStyle(amber.inkMuted)
                    .accessibilityHidden(true)
                AmberTextField(text: query,
                               isFocused: $searchFocused,
                               placeholder: shelf == .readings ? String(localized: "Search")
                                                               : String(localized: "Search passages and notes"),
                               palette: settings.palette,
                               showsTexture: settings.showTexture,
                               goLabel: String(localized: "Done"),
                               fontSize: 14,
                               strongPlaceholder: true,
                               onSubmit: { if shelf == .highlights { searchFocused = false } })
                    .frame(minHeight: 19)
                    // A field apiece: the two shelves share the well, not what is in it.
                    .id(shelf)
                if !query.wrappedValue.isEmpty {
                    Button { query.wrappedValue = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .scaledFont(size: 13)
                            .foregroundStyle(amber.inkMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear text")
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

            switch shelf {
            case .readings:
                AmberSegmented(selection: $scope, options: Library.Scope.allCases, label: \.label)
            case .highlights:
                AmberSegmented(selection: $order, options: HighlightsOrder.allCases, label: \.label)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Sort by")
            }

            if shelf == .readings && library.clipboardMayHoldLink && scope != .archive {
                // The offer, with the system's paste control as the key that takes it
                // up — the one way to read the clipboard without the system asking.
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard")
                        .accessibilityHidden(true)
                    Text("Save the link on your clipboard")
                    Spacer(minLength: 8)
                    // Held at the size the system wants for it. Squeezed below its
                    // own minimum the control keeps its face and drops its label.
                    AmberPasteControl(palette: settings.palette, fill: 0.70, fontSize: 13,
                                      cornerStyle: .medium) { pasted in
                        library.add(pasted: pasted)
                    }
                    .frame(width: 84, height: 34)
                }
                .scaledFont(size: 13, weight: .medium)
                .foregroundStyle(amber.ink)
                .padding(.leading, 14)
                .padding(.trailing, 5)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(amber.color(0.82, opacity: 0.9))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(amber.color(0.40), lineWidth: 1))
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if items.isEmpty {
                    emptyState
                        .padding(.top, 60)
                        .padding(.horizontal, 22)
                } else {
                    ForEach(items) { item in
                        ArticleRow(article: item, isSelected: item.id == selection)
                            .contentShape(Rectangle())
                            .onTapGesture { open(item) }
                            // One button per row, and the long press's menu as its
                            // actions — swipe up or down with VoiceOver to reach them.
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(item.displayTitle)
                            .accessibilityValue(ArticleRow.spokenDetail(for: item, working: library.working.contains(item.id)))
                            .accessibilityAddTraits(item.id == selection ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { open(item) }
                            // Listed last to first: SwiftUI hands its actions to VoiceOver
                            // in reverse, and Remove belongs at the end, as in the menu.
                            .accessibilityActions {
                                ForEach(menuItems(for: item).reversed()) { entry in
                                    Button(entry.title, action: entry.action)
                                }
                            }
                            // Track where the row sits so the menu can hang off it. The
                            // overlay must not take touches or it would eat the tap.
                            .overlay {
                                GeometryReader { geo in
                                    let frame = geo.frame(in: .named("libraryPane"))
                                    Color.clear
                                        .onAppear { rowFrames[item.id] = frame }
                                        .onChange(of: frame) { _, new in rowFrames[item.id] = new }
                                }
                                .allowsHitTesting(false)
                            }
                            // Long press opens the app's own menu. `.contextMenu` would
                            // be a white card in its own window; this one is on the ramp.
                            .onLongPressGesture(minimumDuration: 0.4) {
                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                                withAnimation(.easeOut(duration: 0.16)) {
                                    rowMenu = (item, rowFrames[item.id]?.maxY ?? 0)
                                }
                            }
                        Hairline(inset: 14)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Highlights

    @ViewBuilder
    private var passageList: some View {
        let groups = passages
        if groups.isEmpty {
            HighlightsEmpty(searching: !passageSearch.isEmpty)
        } else {
            // A passage here belongs to something you are not in; tapping it opens its
            // card, where the note is and the way back to the page it came off.
            HighlightsList(groups: groups, showsSources: order == .source) { article, mark in
                // A card over a keyboard is a card with half the glass to stand in.
                AmberKeyboardInstaller.putAway()
                withAnimation(.drawer) { showing = ShownHighlight(article: article, highlight: mark) }
            }
            // A new order is a new list: it starts from its top rather than leaving the
            // reader wherever the old one happened to be scrolled to.
            .id(order)
        }
    }

    private func open(_ item: SavedArticle) {
        selection = item.id
        library.markRead(item)
        library.noteOpened(item)
        onOpened()
    }

    private func menuItems(for item: SavedArticle) -> [AmberMenuItem] {
        var items: [AmberMenuItem] = []
        if item.isArchived {
            items.append(AmberMenuItem(title: String(localized: "Move to Unread"), symbol: "tray.and.arrow.up") {
                library.setArchived(item, false)
            })
        } else {
            items.append(AmberMenuItem(title: String(localized: "Archive"), symbol: "archivebox") {
                library.setArchived(item, true)
            })
        }
        if item.state == .failed {
            items.append(AmberMenuItem(title: String(localized: "Try Reading Again"), symbol: "arrow.clockwise") {
                library.retry(item)
            })
        }
        // A book's `url` is a synthetic identity, not an address, and so is that of a
        // PDF that came in as a file — nothing anyone would want on the clipboard.
        if item.hasWebAddress {
            items.append(AmberMenuItem(title: String(localized: "Copy Link"), symbol: "link") {
                UIPasteboard.general.url = item.url
            })
        }
        items.append(AmberMenuItem(title: String(localized: "Remove"), symbol: "trash", isDestructive: true) {
            onRequestDelete(item)
        })
        return items
    }

    /// The row menu, floating over the pane.
    @ViewBuilder
    private var rowMenuOverlay: some View {
        if let rowMenu {
            GeometryReader { geo in
                AmberScrim(opacity: 0.18) {
                    withAnimation(.easeOut(duration: 0.16)) { self.rowMenu = nil }
                }
                AmberMenu(items: menuItems(for: rowMenu.article)) {
                    withAnimation(.easeOut(duration: 0.16)) { self.rowMenu = nil }
                }
                .fixedSize()
                .padding(.leading, 16)
                // Hang below the row, unless that would run past the bottom of the pane.
                .offset(y: min(rowMenu.y + 6, max(0, geo.size.height - 230)))
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
            }
        }
    }


    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: scope == .archive ? "archivebox" : "book.closed")
                .scaledFont(size: 30, weight: .light)
                .foregroundStyle(amber.inkFaint)
                .accessibilityHidden(true)
            Text(scope == .archive ? "Nothing archived yet." : "Nothing to read yet.")
                .scaledFont(size: 16, design: .serif)
                .foregroundStyle(amber.inkMuted)
            if scope != .archive {
                // As on the front page: the share sheet is the way in worth learning,
                // and pasting is the + above, offered outright when a link is copied.
                Text("Search from the front page for something to read, or tap Share in Safari or any other app and choose Evening Reader.")
                    .scaledFont(size: 13)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(amber.inkFaint)
                    // The pane is as wide as the phone, and a line of 13pt run right
                    // across it is a paragraph of a sentence.
                    .frame(maxWidth: 300)
                Button("Show me how") { showSavingGuide = true }
                    .buttonStyle(AmberButtonStyle(kind: .solid, size: 14))
                    .padding(.top, 4)
            }
            syncNote
        }
    }

    /// Where the library is living. Worth saying only when the shelf is empty, which is
    /// the one moment the question comes up: on a new device an empty library and a
    /// library that has not arrived yet look exactly alike, and the difference is the
    /// whole of what the reader is trying to find out.
    @ViewBuilder
    private var syncNote: some View {
        switch library.syncState {
        case .cloud:
            EmptyView()
        case .searching:
            noteRow(symbol: "icloud", text: String(localized: "Looking for your iCloud library…"))
        case .local:
            noteRow(symbol: "icloud.slash",
                    text: "iCloud isn't available, so this library stays on this device. Turn on iCloud Drive for Evening Reader in Settings to see what you saved elsewhere.")
        }
    }

    private func noteRow(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: symbol)
                .scaledFont(size: 11)
                .accessibilityHidden(true)
            Text(text)
                .scaledFont(size: 12)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .foregroundStyle(amber.inkFaint)
        .frame(maxWidth: 300)
        .padding(.top, 18)
    }
}

/// A book's cover, in the one list in the app that otherwise carries no pictures at all.
/// Given the same grayscale-then-amber treatment `PDFReaderView` gives a whole page, so a
/// raw full-colour cover doesn't glare next to type that is otherwise entirely ink on
/// paper.
private struct CoverThumbnail: View {
    @Environment(\.amber) private var amber
    @Environment(DisplaySettings.self) private var settings
    let url: URL
    @State private var image: UIImage?

    init(url: URL) {
        self.url = url
        // One already made is used at once, so a row scrolled back into view does not
        // show its cover arriving a frame late.
        _image = State(initialValue: CoverThumbnails.cached(url))
    }

    var body: some View {
        Group {
            if let image {
                // Onto the ramp the way a PDF's page is: black to ink, white to paper.
                // Multiplying by a dark level, as this once did, put every cover that
                // was not mostly white into the same black rectangle.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .amberInk(isNight: settings.polarity == .night)
            } else {
                amber.color(0.80)
            }
        }
        .frame(width: 38, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(amber.rule, lineWidth: 1)
        }
        .task(id: url) {
            if image == nil { image = await CoverThumbnails.image(for: url) }
        }
    }
}

/// Covers at the size the list draws them, made off the main thread and kept.
///
/// A cover is drawn for a bookstore, not a 38pt row: decoding one whole on the main
/// thread — which `UIImage(contentsOfFile:)` in a row's body did, on every render —
/// is a stall per book per scroll. ImageIO can decode straight to a thumbnail instead,
/// which never holds the full picture at all.
enum CoverThumbnails {
    private static let cache = NSCache<NSURL, UIImage>()
    /// Three device pixels per point, at the row's 54pt height, with some room over.
    private static let maxPixel: CGFloat = 200

    static func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    static func image(for url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        let made = await Task.detached(priority: .utility) { Self.downsample(url) }.value
        if let made { cache.setObject(made, forKey: url as NSURL) }
        return made
    }

    private nonisolated static func downsample(_ url: URL) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: levelled(cg) ?? cg)
    }

    /// The cover in grey, with its tones spread across the whole range.
    ///
    /// A cloth binding is dark all over, with the title a shade lighter; drawn as it is,
    /// at the size of a row, it is a dark rectangle. What the row needs is the artwork,
    /// not the exposure — so the darkest of it is taken to ink and the lightest to paper,
    /// the way a good scan of the same cover would be printed. Cut at the 1st and 99th
    /// percentiles, so a single white speck or a black border does not set the range.
    private nonisolated static func levelled(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)
        let count = width * height

        var histogram = [Int](repeating: 0, count: 256)
        for i in 0..<count { histogram[Int(pixels[i])] += 1 }
        func percentile(_ fraction: Double) -> Int {
            let target = Int(Double(count) * fraction)
            var seen = 0
            for level in 0..<256 {
                seen += histogram[level]
                if seen >= target { return level }
            }
            return 255
        }
        let low = percentile(0.01), high = percentile(0.99)
        guard high > low + 8 else { return nil }   // already flat, or a blank

        let scale = 255.0 / Double(high - low)
        var table = [UInt8](repeating: 0, count: 256)
        for level in 0..<256 {
            table[level] = UInt8(min(255, max(0, (Double(level - low) * scale).rounded())))
        }
        for i in 0..<count { pixels[i] = table[Int(pixels[i])] }
        return context.makeImage()
    }
}

// MARK: - Row

struct ArticleRow: View {
    @Environment(Library.self) private var library
    @Environment(\.amber) private var amber

    let article: SavedArticle
    let isSelected: Bool

    /// The line under the title, as VoiceOver says it: where it is from, how long, how
    /// far in, and whether it is still being read in or could not be.
    static func spokenDetail(for article: SavedArticle, working: Bool) -> String {
        var parts = [article.sourceLabel]
        if article.state == .ready { parts.append(article.lengthLabel) }
        if working || article.state == .pending {
            parts.append(article.isBook ? String(localized: "opening") : String(localized: "reading"))
        } else if article.state == .failed {
            parts.append(article.isBook ? String(localized: "couldn't open") : String(localized: "no article text"))
        }
        if article.lastScroll > 0.02 && article.lastScroll < 0.98 {
            parts.append(String(localized: "\(Int((article.lastScroll * 100).rounded()))% read"))
        }
        return parts.joined(separator: ", ")
    }

    private var isWorking: Bool { library.working.contains(article.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // The one image anywhere in a deliberately typographic list — kept small, and
            // present only for a book, where a bare title-and-byline reads thinner than
            // it should next to something with an actual cover.
            if article.isBook, let url = library.coverURL(for: article) {
                CoverThumbnail(url: url)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(article.displayTitle)
                    .scaledFont(size: 16, weight: .medium, design: .serif)
                    .inkStyle(article.readAt == nil ? amber.inkStrong : amber.inkMuted,
                              emojiIn: article.displayTitle)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Text(article.sourceLabel)
                        .lineLimit(1)
                    if article.state == .ready {
                        Text("·")
                        Text(article.lengthLabel)
                    }
                    if isWorking || article.state == .pending {
                        Text("·")
                        HStack(spacing: 4) {
                            Image(systemName: "text.viewfinder")
                            Text(article.isBook ? "opening" : "reading")
                        }
                    } else if article.state == .failed {
                        Text("·")
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle")
                            Text(article.isBook ? "couldn't open" : "no article text")
                        }
                    }
                }
                .scaledFont(size: 11, weight: .medium)
                .tracking(0.4)
                .foregroundStyle(amber.inkFaint)

                if article.lastScroll > 0.02 && article.lastScroll < 0.98 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(amber.color(0.74)).frame(height: 2)
                            Rectangle().fill(amber.color(0.34))
                                .frame(width: geo.size.width * article.lastScroll, height: 2)
                        }
                    }
                    .frame(height: 2)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? amber.color(0.90) : .clear)
        .overlay(alignment: .leading) {
            if isSelected { amber.color(0.20).frame(width: 3) }
        }
    }
}
