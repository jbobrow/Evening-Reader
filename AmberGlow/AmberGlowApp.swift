import SwiftUI

@main
struct AmberGlowApp: App {
    @State private var settings = DisplaySettings()
    @State private var library = Library()
    @State private var highlights = Highlights()
    @State private var sites = Sites()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(library)
                .environment(highlights)
                .environment(sites)
                .environment(\.amber, settings.palette)
                .tint(settings.palette.ink)
                .preferredColorScheme(.light)   // we paint every surface ourselves
                .statusBarHidden(true)          // no clock, no wifi, no battery — just the panel
                .persistentSystemOverlays(.hidden)
                // The furniture grows with the reader's text size up to here; past it the
                // bars have no room left to give, and the page's own size is the slider's.
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .tracksReviewEligibility()
                .background(BlackGlass())
        }
    }
}

/// Paints the window itself black. Nothing the app draws ever shows it, except while the
/// glass turns: the system rotates the app's views as a picture and the corners it
/// sweeps past are the window, which the light colour scheme leaves white — a flash of
/// the brightest, bluest thing the screen can show. Black is no light at all.
private struct BlackGlass: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ uiView: Probe, context: Context) {}

    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.backgroundColor = .black
        }
    }
}

extension Animation {
    /// One curve for every drawer and panel move, so the app has a single sense of weight.
    static let drawer = Animation.interpolatingSpring(stiffness: 420, damping: 38)
}

struct RootView: View {
    @Environment(DisplaySettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(Highlights.self) private var highlights
    @Environment(Sites.self) private var sites
    @Environment(\.amber) private var amber
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selection: SavedArticle.ID?
    @State private var showLibrary = true
    @State private var scope: Library.Scope = .all
    @State private var search = ""
    /// What the library's highlights are being searched for: one search, whether the
    /// list is the drawer's shelf or opened out across the glass.
    @State private var passageSearch = ""
    /// The library's highlights, out of the drawer and across the whole glass.
    @State private var showHighlights = false
    @State private var showAdd = false
    @State private var showAbout = false
    /// The first-run tour: saving from the share sheet, the glow, highlights.
    @State private var showOnboarding = false
    /// This version's news, for a reader who updated to it.
    @State private var whatsNew: WhatsNew?
    /// A marked passage the reader picked out of the highlights list, on its way to the
    /// page it came off. Cleared by the reader once it has been reached.
    @State private var revealHighlight: UUID?
    @State private var browseTarget: BrowseTarget?
    /// A site being added or changed.
    @State private var siteDraft: SiteDraft?
    /// Set when a file opened from outside the app (Files, Mail, another app's "Open
    /// in…") turns out not to be a book or a PDF Evening Reader can read — a lock the app
    /// cannot open, or something that isn't an EPUB or a PDF at all.
    @State private var bookImportProblem: ImportProblem?

    /// What to say about a file that could not be taken in.
    private struct ImportProblem {
        var title: String
        var detail: String

        init(_ problem: EpubGuard.Problem) { title = problem.title; detail = problem.detail }
        init(_ problem: PDFFile.Problem) { title = problem.title; detail = problem.detail }
    }

    /// Chrome hides on a tap so a page can be read with nothing else on the glass.
    @State private var chromeVisible = true
    /// Which button opened the glow panel, or nil when it is closed.
    @State private var glowPanel: PanelAnchor?
    /// Live finger travel while the drawer is being dragged.
    @State private var drawerDrag: CGFloat = 0
    /// True once a touch has committed to moving the drawer rather than scrolling.
    @State private var drawerTracking = false
    /// The drawer has finished going and is wholly off the glass — see `libraryPane`.
    @State private var drawerAway = false
    /// Whether the page has text selected, while the edge strip stands aside for it.
    @State private var pageHasSelection = false
    /// Article awaiting a delete confirmation.
    @State private var confirmDelete: SavedArticle?
    /// The opening. `launching` is the black itself; `launchName` is the name on it.
    @State private var launching = true
    @State private var launchName = false
    /// How an iPhone Duo is being held, as its hinge reports — `.none` on anything else.
    @State private var hingePose: DuoPose = .none
    /// The pose the glass is in, and the camera band, for the views outside the
    /// window's own tree — the browser's cover — which inherit nothing from it.
    @State private var pose: DuoPose = .none
    @State private var cameraStripNow: CameraStrip?

    enum PanelAnchor { case library, reader }

    /// Identity for the full-screen browser; `url` nil means "start at the address bar".
    struct BrowseTarget: Identifiable {
        let id = UUID()
        let url: URL?
    }

    /// A phone, or a window narrow enough to behave like one: the drawer takes the whole
    /// width instead of leaving a sliver of the page beside it, and the panels that float
    /// over the page stop being fixed-width cards.
    private var isCompact: Bool { sizeClass == .compact }

    private var selected: SavedArticle? {
        guard let selection else { return nil }
        return library.articles.first { $0.id == selection }
    }

    /// On a phone with nothing open, the drawer is the floor. It fills the glass, so
    /// putting it away would only show an empty page with a way back to it; a pull
    /// gives a little and springs back instead.
    private var drawerPinned: Bool { isCompact && selected == nil }

    var body: some View {
        GeometryReader { geo in
            // On a phone the drawer is the screen. At 86% it would leave a 55pt ribbon of
            // the page down the right edge — too narrow to read and too wide to ignore,
            // and the reader behind it is a different article from the one you are
            // choosing. Full width makes it a push instead of a peek.
            let fold = geo.fold
            // The drawer takes the crease for its edge bent or flat — see `spineWidth`.
            let crease = geo.crease
            // The hinge is asked first. A crease with no word from the hinge still
            // means glass that folds, and that it is open: shut, the crease is not
            // on the screen that is lit.
            let glassPose = hingePose == .none && crease != nil ? DuoPose.open : hingePose
            // Shut, the band down the right-hand edge — see `CameraStrip`. Expanded,
            // the whole tree below ignores that edge of the safe area, so the page runs
            // under the band; the drawer, too, is then the whole glass wide.
            let strip = cameraStrip(glassPose, in: geo)
            let expanded = strip?.expanded == true ? strip!.width : 0
            let drawerWidth = isCompact ? geo.size.width + expanded
                : spineWidth(crease, in: geo.size) ?? min(380, geo.size.width * 0.86)
            // How far the drawer goes to be out of sight. A full-width drawer's paper runs
            // on into the band past the safe area on its right — where the iPhone Duo's
            // outer camera sits, closed, or a landscape iPhone's Dynamic Island — so it
            // has that much further to go before none of it is left on the glass.
            let drawerTravel = drawerWidth + (isCompact ? geo.safeAreaInsets.trailing - expanded : 0)
            // -drawerTravel is fully closed, 0 is fully open; the drag rides in between.
            let offset = min(0, max(-drawerTravel,
                                    (showLibrary ? 0 : -drawerTravel) + drawerDrag))
            let progress = 1 + offset / drawerTravel

            ZStack(alignment: .topLeading) {
                GlowSurface()

                DetailPane(
                    article: selected,
                    showLibrary: $showLibrary,
                    chromeVisible: $chromeVisible,
                    revealHighlight: $revealHighlight,
                    panelOpen: glowPanel == .reader,
                    onOpenLink: { browseTarget = BrowseTarget(url: $0) },
                    onDismissArticle: { selection = nil },
                    onOpenArticle: { open($0) },
                    onGlow: { toggleGlow(.reader) }
                )
                .onPreferenceChange(PageHasSelection.self) { pageHasSelection = $0 }

                edgeAffordance(width: drawerTravel, progress: progress)

                // Dimming the page behind the drawer, in step with how far it is out.
                //
                // Always mounted, and taken out of the way by hit testing rather than by
                // being removed. It carries a drawer gesture, and a closing drag ends at
                // exactly the moment its own progress reaches zero: removed there, the
                // gesture is destroyed in mid-flight and never ends, and the travel it
                // was holding is left behind on the drawer for good — added to every
                // position asked for afterwards, which is a drawer that will not open
                // however it is asked.
                amber.color(0.02, opacity: 0.28 * progress)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.drawer) { showLibrary = false } }
                    // Pushing the page left puts the drawer away too, so the drawer
                    // can be dismissed from the side you are already reading on.
                    .gesture(drawerDragGesture(width: drawerTravel))
                    .allowsHitTesting(progress > 0.001)
                    .accessibilityHidden(true)
                    .zIndex(1)

                libraryPane()
                    // Beside a page, the drawer is a column with a lamp of its own, and
                    // a card over it is lit from the column's middle, not the glass's.
                    .environment(\.lampFrame, isCompact ? nil : CGRect(
                        x: 0, y: 0,
                        width: drawerWidth + geo.safeAreaInsets.leading,
                        height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom))
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity)
                    // The drawer's paper runs on into the safe-area bands, as the page's
                    // does; stopped at them, a wide panel shows a strip of dimmed page
                    // under the drawer, along the home indicator. Its edge is drawn on
                    // the paper, so it is wherever the paper ends. It is the page's own
                    // paper: the drawer is told apart by its edge and the dimmed page
                    // beside it, not by a darker shade.
                    //
                    // The paper itself takes no touches, so behind everything on the
                    // drawer there is something that does: without it a tap on a bare
                    // part of the drawer — its title, the space around a row — went
                    // through to the dimmed page behind, and that is the tap that puts
                    // the drawer away.
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { }
                            .ignoresSafeArea()
                    }
                    .background {
                        GlowSurface()
                            .overlay(alignment: .trailing) { amber.rule.frame(width: 1) }
                            .ignoresSafeArea()
                    }
                    .offset(x: offset)
                    .simultaneousGesture(drawerDragGesture(width: drawerTravel))
                    // Put away, the drawer is off the glass but still laid out, and
                    // VoiceOver would find it there; once it has finished going it is
                    // made clear, which takes it out of VoiceOver's reach. (Not hidden:
                    // an `accessibilityHidden(false)` this far out would undo every
                    // hidden glyph inside it.) Out, it is the one thing VoiceOver reads —
                    // the page beside it is under the dimming — and the scrub puts it
                    // away, where there is a page to put it away onto.
                    .opacity(drawerAway ? 0 : 1)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(showLibrary ? .isModal : [])
                    .accessibilityAction(.escape) {
                        guard !drawerPinned else { return }
                        withAnimation(.drawer) { showLibrary = false }
                    }
                    .zIndex(2)

                glowOverlay(in: geo.size)
                    .zIndex(3)

                confirmDeleteOverlay(fold: fold)
                    .zIndex(4)

                bookImportProblemOverlay(fold: fold)
                    .zIndex(4)

                if launching {
                    LaunchVeil(nameShowing: launchName)
                        .transition(.opacity)
                        .zIndex(5)
                }
            }
            .ignoresSafeArea(.container, edges: expanded > 0 ? .trailing : [])
            .environment(\.duoPose, glassPose)
            .environment(\.cameraStrip, strip)
            .environment(\.toggleCameraStrip, toggleCameraStrip)
            .barButtonsSized(for: strip)
            .onChange(of: glassPose, initial: true) { _, now in pose = now }
            .onChange(of: strip, initial: true) { _, now in cameraStripNow = now }
        }
        .readsDuoPose($hingePose)
        .statusBarHidden(true)
        .modifier(AddLinkPresentation(isCompact: isCompact, isPresented: $showAdd) {
            AddLinkSheet { url in
                open(library.add(url: url))
            }
        })
        .modifier(AmberItemPresentation(isCompact: isCompact, item: $siteDraft) { draft in
            NewSiteSheet(draft: draft)
        })
        .modifier(PageCover(isPresented: $showHighlights) {
            HighlightsSheet(shelfSearch: $passageSearch,
                            onOpen: { article, mark in reveal(mark, in: article) },
                            onClose: { showHighlights = false })
        })
        // On a phone the display settings are a page of their own; see `glowOverlay`
        // for the card a wide panel gets.
        .modifier(PageCover(isPresented: Binding(
            get: { isCompact && glowPanel != nil },
            set: { if !$0 { glowPanel = nil } }), short: true, fullWidth: true) {
            GlowPanelOverlay(isCompact: true, size: .zero) { glowPanel = nil }
        })
        .modifier(PageCover(isPresented: $showOnboarding) {
            OnboardingSheet()
        })
        // The release is let go of as the page starts down; the newest one is the same
        // release, and keeps the page filled until it is gone.
        .modifier(PageCover(isPresented: Binding(
            get: { whatsNew != nil },
            set: { if !$0 { whatsNew = nil } })) {
            if let release = whatsNew ?? WhatsNew.latest { WhatsNewSheet(release: release) }
        })
        .modifier(PageCover(isPresented: $showAbout) {
            AboutPage { showAbout = false }
        })
        .fullScreenCover(item: $browseTarget) { target in
            BrowseScreen(initialURL: target.url,
                         onShowDrawer: { withAnimation(.drawer) { showLibrary = true } },
                         onSaved: { saved in open(saved) })
            .environment(highlights)
            // Full-screen covers are hosted through a separate presentation path on Mac
            // (running the iPad build) and don't reliably inherit the window's environment
            // there, so `@Environment(Library.self)` / `@Environment(DisplaySettings.self)`
            // inside BrowseScreen would find no ancestor and SwiftUI would fatally assert.
            .environment(library)
            .environment(settings)
            .environment(sites)
            .environment(\.duoPose, pose)
            .environment(\.cameraStrip, cameraStripNow)
            .environment(\.toggleCameraStrip, toggleCameraStrip)
            .barButtonsSized(for: cameraStripNow)
            // What the cover's own container shows where the browser does not reach —
            // the corners swept as the glass turns — is black rather than the system's
            // white.
            .presentationBackground(.black)
        }
        // The pages that come up over everything above — the display settings, the
        // highlights, About — sit outside the view the pose and the camera band are
        // handed to, and are told here instead.
        .environment(\.duoPose, pose)
        .environment(\.cameraStrip, cameraStripNow)
        .environment(\.toggleCameraStrip, toggleCameraStrip)
        .onOpenURL(perform: handle)
        // Whatever moved the drawer, any drag that was in flight is finished with. A
        // gesture that is interrupted rather than ended keeps its travel, and that travel
        // goes on being added to the drawer's position — so it is cleared here as well as
        // in the gesture, where an interruption is the one case that never reaches.
        .onChange(of: showLibrary) { _, open in
            drawerDrag = 0
            drawerTracking = false
            Speech.screenChanged()
            if open {
                drawerAway = false
            } else {
                // After the slide, so it is never seen to go clear.
                Task {
                    try? await Task.sleep(for: .seconds(0.6))
                    if !showLibrary && !drawerTracking { drawerAway = true }
                }
            }
        }
        // The article on the page went — archived from its own top bar, removed, or gone
        // from iCloud — and on a phone that leaves an empty page. The drawer comes back
        // over it, as it would have been there to choose the next one.
        .onChange(of: drawerPinned) { _, pinned in
            guard pinned, !showLibrary else { return }
            withAnimation(.drawer) { showLibrary = true }
        }
        // The sites live beside the library, and move into iCloud with it.
        .onChange(of: library.syncState) { _, _ in
            sites.refreshFromDisk()
            reclaimSettings()
        }
        .onChange(of: scenePhase) { _, phase in
            // What came down from iCloud arrived as whole folders, so what is held about
            // any of them is stale. The library re-reads itself; the marks are told to.
            if phase == .active {
                library.pickUpInbox()
                sites.refreshFromDisk()
                highlights.forget()
                library.checkClipboard()
                reclaimSettings()
            }
            if phase == .background { library.persist() }
        }
        // Finds which keyboards the reader has, which sends for any word list one of
        // them needs — now, so it is here before the board is.
        .task { _ = AmberKeyboardLayout.enabled() }
        .task {
            let opened = ContinuousClock.now
            withAnimation(.easeIn(duration: 0.9)) { launchName = true }
            library.checkClipboard()

            // The shelf is read while the name is coming up, so lifting the veil is a
            // cross-fade to the library the reader left rather than to an empty one
            // that fills in a moment later. The reading is off this thread and never
            // waits on iCloud — see `ArticleStore.isReadable` — and the veil is not
            // held for it past a point either: a second is the opening, and it is held
            // for that whether or not the shelf is in; three is a problem the reader
            // should be looking at the app for.
            let shelf = Task {
                await library.reload()
                await sites.reload()
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await shelf.value }
                group.addTask { try? await Task.sleep(for: .seconds(3)) }
                await group.next()
                group.cancelAll()
            }
            let elapsed = ContinuousClock.now - opened
            if elapsed < .seconds(1) { try? await Task.sleep(for: .seconds(1) - elapsed) }
            withAnimation(.easeInOut(duration: 0.7)) { launching = false }

            // A first launch, with nothing on the shelf, is shown how things get onto
            // it. Someone updating with a library already has their answer.
            if !OnboardingSheet.hasBeenSeen {
                if library.articles.isEmpty {
                    // The tour covers whatever this version brought, so its news is
                    // not news to someone just starting.
                    WhatsNew.markSeen()
                    sites.addStarters()
                    try? await Task.sleep(for: .seconds(0.5))
                    showOnboarding = true
                } else {
                    OnboardingSheet.hasBeenSeen = true
                }
            }

            // Someone who updated is told what changed, once. Marked as seen as it goes
            // up, so it never comes back however it is closed.
            if !showOnboarding, let unseen = WhatsNew.unseen {
                WhatsNew.markSeen()
                try? await Task.sleep(for: .seconds(0.5))
                whatsNew = unseen
            }

            // iCloud is asked for afterwards. It can take a minute to answer, and the
            // opening is not the place to wait for it — what it brings arrives in the
            // list, which is where it can be seen arriving.
            await library.startSync()
        }
    }

    /// Gives the settings back what an earlier build lost to iCloud. Asked on each
    /// return as well as once the library is in iCloud: the file may still have been on
    /// its way down the first time, and after it has been taken there is nothing to find.
    private func reclaimSettings() {
        Task {
            if let stray = await library.reclaimStrayPreferences() {
                settings.recover(from: stray)
            }
        }
    }

    /// Show an article.
    ///
    /// Selecting from the list already puts the drawer away, but a selection made
    /// anywhere else — saving a link, or reading a page found in the browser — has to do
    /// it too. On a phone the drawer is the whole screen, so leaving it open lands the
    /// reader on the article and then covers it with the library, which reads as nothing
    /// having happened at all. A wide panel shows the article beside the drawer, so there
    /// it stays put.
    private func open(_ article: SavedArticle) {
        selection = article.id
        // Opened to read is read, whichever way it was opened — the same as picking it
        // from the list.
        library.markRead(article)
        library.noteOpened(article)
        guard isCompact else { return }
        withAnimation(.drawer) { showLibrary = false }
    }

    // MARK: - The camera band

    /// The band down the right-hand edge of the Duo's outer screen, folded shut: the
    /// trailing safe-area inset, and what in it is really taken. Nil in any other pose,
    /// and on any glass whose trailing inset is a mere bezel rather than a band.
    private func cameraStrip(_ pose: DuoPose, in geo: GeometryProxy) -> CameraStrip? {
        guard pose == .closed, geo.safeAreaInsets.trailing >= 60 else { return nil }
        let width = geo.safeAreaInsets.trailing
        let band = CGRect(x: geo.size.width, y: 0, width: width, height: geo.size.height)
        // The camera and its plateau: the occlusions that fall in the band, taken
        // together — or, with none reported, a guess at the top of it.
        let taken = geo.occlusions.filter { $0.intersects(band) }
            .reduce(CGRect.null) { $0.union($1) }
        let occluded = taken.isNull ? CGRect(x: geo.size.width, y: 0, width: width, height: 82) : taken
        return CameraStrip(width: width, occluded: occluded, expanded: settings.fullWidthShut)
    }

    private func toggleCameraStrip() {
        withAnimation(.drawer) { settings.fullWidthShut.toggle() }
    }

    // MARK: - Drawer

    /// The drawer's width on an iPhone Duo opened sideways: the left-hand page, ending
    /// at the crease, with the article on the right-hand one. At its usual 380 the
    /// drawer's edge would stand a hand's width off the crease, and the page beside it
    /// would run across it. Bent like a book or opened flat alike — the crease is the
    /// spine either way, and with the article set as a spread its right-hand page is
    /// left whole beside the drawer. Nil in any other pose, and for a spine too far off
    /// centre to leave either page a useful width.
    private func spineWidth(_ crease: Fold?, in size: CGSize) -> CGFloat? {
        guard let crease, crease.isVertical else { return nil }
        let spine = crease.frame.midX
        guard spine >= 320, size.width - spine >= 320 else { return nil }
        return spine
    }

    private func drawerDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                // Decide once, at the start, whether this touch belongs to the drawer or
                // to the list underneath it, then stay with that decision — re-testing
                // every frame would drop tracking the moment a sideways pull drifted.
                if !drawerTracking {
                    guard abs(value.translation.width) > abs(value.translation.height),
                          abs(value.translation.width) > 4 else { return }
                    drawerTracking = true
                    drawerAway = false
                }
                let pull = value.translation.width
                // Pinned, it moves a fraction of the pull and no further than a hand's
                // width of give: enough to feel answered, not enough to look like it
                // is going.
                drawerDrag = drawerPinned && showLibrary && pull < 0
                    ? -min(-pull * 0.15, 36)
                    : pull
            }
            .onEnded { value in
                guard drawerTracking else { drawerDrag = 0; return }
                drawerTracking = false
                // A pull out that fell back leaves the drawer where it was: away.
                if !showLibrary {
                    Task {
                        try? await Task.sleep(for: .seconds(0.6))
                        if !showLibrary && !drawerTracking { drawerAway = true }
                    }
                }
                let predicted = value.predictedEndTranslation.width
                let opened = showLibrary
                    ? drawerPinned || predicted > -width * 0.4   // a small pull leaves it open
                    : predicted > width * 0.3                   // a decisive pull brings it out
                withAnimation(.drawer) {
                    showLibrary = opened
                    drawerDrag = 0
                }
            }
    }

    /// The left edge when the drawer is away: a strip that catches the pull-out swipe,
    /// carrying the small handle that says there is something to pull. Both live on one
    /// view so the handle cannot swallow the touch before the strip sees it.
    @ViewBuilder
    private func edgeAffordance(width: CGFloat, progress: Double) -> some View {
        ZStack(alignment: .leading) {
            Color.clear
            Capsule()
                .fill(amber.color(0.42, opacity: 0.55))
                .frame(width: 5, height: 48)
                .padding(.leading, 5)
                .opacity(1 - progress)
        }
        .frame(width: 30)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(drawerDragGesture(width: width))
        .onTapGesture { withAnimation(.drawer) { showLibrary = true } }
        // On a phone the strip lies over the page's left margin, which is exactly where
        // a selection that starts a line has its start handle. While there is a
        // selection the strip lets the page have its touches, or that handle could not
        // be taken hold of at all.
        .allowsHitTesting(!showLibrary && !pageHasSelection)
        // The pull is for a finger. VoiceOver has the bar's library button.
        .accessibilityHidden(true)
        .zIndex(1)
    }

    /// Opens a reading at one of its marked passages, picked out of the library's list.
    private func reveal(_ mark: Highlight, in article: SavedArticle) {
        open(article)
        // `open` only puts the drawer away on a phone, where it is the whole screen.
        // Here it goes either way: this is a request to see one particular passage,
        // and on a wide panel the drawer is over the page it is on.
        withAnimation(.drawer) { showLibrary = false }
        revealHighlight = mark.id
    }

    /// The drawer's contents: the front page, with the library a push away inside it.
    @ViewBuilder
    private func libraryPane() -> some View {
        HomePane(
            scope: $scope,
            search: $search,
            passageSearch: $passageSearch,
            selection: $selection,
            isOpen: showLibrary,
            onAdd: { showAdd = true },
            onOpenHighlight: { article, mark in reveal(mark, in: article) },
            // On a phone the drawer is already the whole glass.
            onExpandHighlights: isCompact ? nil : { showHighlights = true },
            // On a phone the drawer is the screen; there is no page beside it to close
            // onto, and the front page is the place to be rather than a thing to put away.
            onClose: isCompact ? nil : { withAnimation(.drawer) { showLibrary = false } },
            onOpened: { withAnimation(.drawer) { showLibrary = false } },
            onGlow: { toggleGlow(.library) },
            panelOpen: glowPanel == .library,
            onRequestDelete: { article in
                withAnimation(.easeOut(duration: 0.18)) { confirmDelete = article }
            },
            onBrowse: { browseTarget = BrowseTarget(url: $0) },
            onAddSite: { siteDraft = SiteDraft() },
            onEditSite: { siteDraft = SiteDraft(editing: $0) },
            onAbout: { showAbout = true }
        )
    }

    /// Destructive confirmation, drawn by the app — `UIAlertController` cannot be themed.
    @ViewBuilder
    private func confirmDeleteOverlay(fold: Fold?) -> some View {
        if let article = confirmDelete {
            ZStack {
                AmberScrim { dismissConfirm() }
                AmberConfirm(
                    title: String(localized: "Remove this article?"),
                    message: article.displayTitle,
                    confirmTitle: String(localized: "Remove"),
                    confirm: {
                        if selection == article.id { selection = nil }
                        library.delete(article)
                        dismissConfirm()
                    },
                    cancel: dismissConfirm
                )
                .padding(.horizontal, 20)
                .centeredAboveFold(fold)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A book opened from outside the app turned out to be one Evening Reader can't read.
    /// An acknowledgement, not a choice — there is nothing to confirm or cancel.
    @ViewBuilder
    private func bookImportProblemOverlay(fold: Fold?) -> some View {
        if let problem = bookImportProblem {
            ZStack {
                AmberScrim { bookImportProblem = nil }
                AmberConfirm(
                    title: problem.title,
                    message: problem.detail,
                    confirmTitle: String(localized: "OK"),
                    cancelTitle: nil,
                    confirm: { bookImportProblem = nil }
                )
                .padding(.horizontal, 20)
                .centeredAboveFold(fold)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func dismissConfirm() {
        withAnimation(.easeOut(duration: 0.18)) { confirmDelete = nil }
    }

    // MARK: - Glow panel

    private func toggleGlow(_ anchor: PanelAnchor) {
        withAnimation(.drawer) { glowPanel = (glowPanel == anchor) ? nil : anchor }
    }

    @ViewBuilder
    private func glowOverlay(in size: CGSize) -> some View {
        if let anchor = glowPanel, !isCompact {
            GlowPanelOverlay(isCompact: isCompact,
                             alignment: anchor == .library ? .topLeading : .topTrailing,
                             top: chromeVisible ? 54 : 16,
                             size: size) {
                withAnimation(.drawer) { glowPanel = nil }
            }
        }
    }

    /// amberglow://add?url=… and amberglow://read?url=… so Shortcuts can hand pages over
    /// — or a book or a PDF, handed over as a file URL by Files, Mail, or another app's
    /// "Open in Evening Reader".
    private func handle(_ url: URL) {
        if url.isFileURL {
            importFile(at: url)
            return
        }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              let target = URL(string: raw) else { return }
        let article = library.add(url: target)
        if comps.host == "read" || comps.path.contains("read") {
            open(article)
        }
    }

    /// A book or a PDF opened directly as a file, rather than shared as a link. Runs the
    /// same guard the share extension runs — DRM, `.acsm` and a password-locked PDF are
    /// refused here just as plainly — then hands the rest of the work to `Library`,
    /// exactly as a file that arrived through the share extension would.
    private func importFile(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        if PDFFile.isPDF(url) {
            switch PDFFile.article(for: url) {
            case .success(let article): open(library.addFile(article, from: url))
            case .failure(let problem): bookImportProblem = ImportProblem(problem)
            }
        } else {
            importBook(at: url)
        }

        // iOS copies a file opened this way into the app's own sandbox (Documents/Inbox)
        // unless it stayed in place at its owner's — the library's own copy lives in its
        // folder now, so the Inbox copy is only ever debris.
        if url.path.contains("/Inbox/") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func importBook(at url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            bookImportProblem = ImportProblem(.notAnEpub)
            return
        }

        do {
            let (_, package) = try EpubInspector.open(data: data)
            var article = SavedArticle(kind: .book,
                                       url: BookIdentity.url(package: package, fileData: data),
                                       title: package.title, state: .pending)
            article.byline = package.creator
            article.siteName = package.publisher
            open(library.addFile(article, from: url))
        } catch let failure as EpubInspector.Failure {
            bookImportProblem = ImportProblem(failure.problem)
        } catch {
            bookImportProblem = ImportProblem(.notAnEpub)
        }
    }
}
