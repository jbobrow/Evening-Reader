import Foundation
import PDFKit
import UIKit
import Observation

/// The reading list, plus the work of turning a URL into readable text.
@MainActor
@Observable
final class Library {
    var articles: [SavedArticle] = []
    var working: Set<UUID> = []
    var lastError: String?

    enum Scope: String, CaseIterable, Identifiable {
        case unread, all, archive
        var id: String { rawValue }
        var label: String {
            switch self {
            case .unread: return String(localized: "Unread")
            case .all: return String(localized: "All")
            case .archive: return String(localized: "Archive")
            }
        }
    }

    /// Where the library is living.
    enum SyncState {
        /// Still asking iCloud where its container is.
        case searching
        /// Only on this device: iCloud is off, or no account is signed in.
        case local
        case cloud
    }

    private(set) var syncState: SyncState = .searching

    private let store: ArticleStore
    @ObservationIgnored private let cloud = CloudLibrary()
    @ObservationIgnored private var cloudObserver: NSObjectProtocol?
    @ObservationIgnored private var syncing = false

    init(store: ArticleStore = .shared) {
        self.store = store
        // What the shelf looked like last time, so the first frame has it. The folders
        // are read properly — off this thread — as soon as the view is up; see
        // `reload()`. Only a library that has never been cached is scanned here, and
        // that one is still in the app group, where nothing waits on the network.
        articles = store.loadIndexCache() ?? store.load()
        repairStoredDates()
    }

    var usesAppGroup: Bool { store.usesAppGroup }

    // MARK: - Queries

    func list(scope: Scope, search: String) -> [SavedArticle] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return articles
            .filter { item in
                switch scope {
                case .unread: return !item.isArchived && item.readAt == nil
                case .all: return !item.isArchived
                case .archive: return item.isArchived
                }
            }
            .filter { item in
                guard !query.isEmpty else { return true }
                return item.displayTitle.lowercased().contains(query)
                    || (item.byline ?? "").lowercased().contains(query)
                    || item.sourceLabel.lowercased().contains(query)
                    || (item.excerpt ?? "").lowercased().contains(query)
                    || (item.tags ?? []).contains { $0.lowercased().contains(query) }
            }
            .sorted { $0.addedAt > $1.addedAt }
    }

    func count(scope: Scope) -> Int { list(scope: scope, search: "").count }

    /// The reading to go back to: whatever was opened last and is still on the shelf.
    var continueReading: SavedArticle? {
        articles
            .filter { !$0.isArchived && $0.openedAt != nil }
            .max { ($0.openedAt ?? .distantPast) < ($1.openedAt ?? .distantPast) }
    }

    /// The last thing to arrive.
    var justSaved: SavedArticle? {
        articles.filter { !$0.isArchived }.max { $0.addedAt < $1.addedAt }
    }

    func body(for article: SavedArticle) -> String? {
        store.readBody(for: article)
    }

    /// The saved text, read once and held by the reader under this stamp. The reader
    /// re-reads only when the stamp moves — the file rewritten, or the article read
    /// again — rather than on every render, which for a page that reports its scroll
    /// every frame was every frame, and for a novel was megabytes each time.
    struct LoadedBody: Equatable {
        var stamp: String
        var text: String?
    }

    func bodyStamp(for article: SavedArticle) -> String {
        "\(article.id)|\(article.state.rawValue)|\(store.bodyStamp(for: article))"
    }

    func loadBody(for article: SavedArticle, stamp: String) async -> LoadedBody {
        let store = self.store
        let text = await Task.detached(priority: .userInitiated) { store.readBody(for: article) }.value
        return LoadedBody(stamp: stamp, text: text)
    }

    func documentURL(for article: SavedArticle) -> URL {
        store.documentURL(for: article)
    }

    /// The saved text, or the PDF, is in iCloud but not on this device yet. It has been
    /// asked for; the list reloads when it lands, and the page with it.
    func isDownloading(_ article: SavedArticle) -> Bool {
        article.isPDF ? store.isDocumentDownloading(for: article) : store.isBodyDownloading(for: article)
    }

    /// A book's cover, on disk, if it has one and got one — and it is here to be read.
    func coverURL(for article: SavedArticle) -> URL? {
        guard let asset = article.coverAsset else { return nil }
        let url = store.assetsDirectory(for: article).appendingPathComponent(asset)
        return store.isReadable(url) ? url : nil
    }

    // MARK: - Mutation

    /// Read the folders again, without waiting: the work is queued and the list is
    /// replaced when it comes back.
    func refreshFromDisk() {
        Task { await reload() }
    }

    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadQueued = false
    @ObservationIgnored private var debouncedReload: Task<Void, Never>?

    /// Reads the folders again once things have settled. For the metadata query, which
    /// reports in bursts — one file landing at a time, or our own writes coming back to
    /// us — and every one of which would otherwise be a scan of the whole library.
    func refreshFromDiskSoon() {
        debouncedReload?.cancel()
        debouncedReload = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// Reads the library off disk and folds it into what is held. Pulls in anything the
    /// share extension queued while we were away, and finishes extracting whatever is
    /// still pending.
    ///
    /// The scan runs on the store's queue; this thread waits without holding. Calls
    /// that arrive while a scan is running are folded into one more scan after it,
    /// since whatever they were told about happened after that scan began.
    func reload() async {
        reloadQueued = true
        if let running = reloadTask {
            await running.value
            return
        }
        let task = Task { @MainActor [weak self] in
            while let self, self.reloadQueued {
                self.reloadQueued = false
                let snapshot = await self.store.snapshot()
                self.merge(snapshot)
            }
        }
        reloadTask = task
        await task.value
        reloadTask = nil
        // A request that arrived between the last pass ending and this line.
        if reloadQueued { await reload() }
    }

    private func merge(_ snapshot: ArticleStore.Snapshot) {
        var merged = snapshot.articles
        let recent = Date.now.addingTimeInterval(-3)
        edited = edited.filter { $0.value > recent }
        removed = removed.filter { $0.value > recent }
        // Removed here a moment ago: the folder may still have been there for the scan.
        merged.removeAll { removed[$0.id] != nil }
        for local in articles {
            if let i = merged.firstIndex(where: { $0.id == local.id }) {
                // Shared again from Safari, and set waiting with the page beside it
                // (`ArticleStore.drainInbox`): the disk is right, and it is stored again
                // from the page below.
                if merged[i].state == .pending, local.state != .pending,
                   store.hasCapture(for: merged[i]) { continue }
                // Just changed here. A scan that began before the change was written
                // reports the state before it; the write is queued behind that scan and
                // the next one will agree with what is held.
                if edited[local.id] != nil { merged[i] = local; continue }
                // Keep in-flight local edits (scroll positions) from being clobbered.
                if local.state == .ready, merged[i].state != .ready { merged[i] = local }
                else if local.lastScroll > merged[i].lastScroll { merged[i].lastScroll = local.lastScroll }
                // Whether it has been read is not kept from here: the note can say
                // otherwise — marked unread in Obsidian — and what this device last did
                // is covered by `edited` above until the disk agrees.
                if let opened = local.openedAt, opened > (merged[i].openedAt ?? .distantPast) {
                    merged[i].openedAt = opened
                }
            } else if snapshot.holds(local) || working.contains(local.id) {
                // Its folder is there and its bytes are on their way, or it is being
                // written this moment. What is held is the best there is until then.
                merged.append(local)
            }
        }
        merged.sort { $0.addedAt > $1.addedAt }
        articles = merged
        repairStoredDates()
        store.writeIndexCache(articles)
        processPending()
    }

    func processPending() {
        for article in articles where article.state == .pending && !working.contains(article.id) {
            Task { await extract(article) }
        }
    }

    @discardableResult
    func add(url rawURL: URL, title: String? = nil) -> SavedArticle {
        let normalized = Self.normalize(rawURL)
        if var existing = articles.first(where: { $0.url == normalized }) {
            // Saved again is saved now: back to the top of the shelf, and out of the
            // archive — the same as the share extension does with a link it already
            // has. Silently keeping it where it was looks like nothing happened.
            existing.addedAt = .now
            existing.isArchived = false
            replace(existing)
            if existing.state == .failed { retry(existing) }
            return existing
        }
        var article = SavedArticle(url: normalized,
                                   title: title ?? "",
                                   siteName: nil,
                                   state: .pending)
        article.title = title ?? normalized.host.map { $0.replacingOccurrences(of: "www.", with: "") } ?? normalized.absoluteString
        articles.insert(article, at: 0)
        dirty.insert(article.id)
        persist()
        Task { await extract(article) }
        return article
    }

    func retry(_ article: SavedArticle) {
        guard var found = articles.first(where: { $0.id == article.id }) else { return }
        found.state = .pending
        replace(found)
        Task { await extract(found) }
    }

    private func extract(_ article: SavedArticle) async {
        guard !working.contains(article.id) else { return }
        working.insert(article.id)
        defer { working.remove(article.id) }

        // A book was already identified and its file already copied in by whatever queued
        // it — the share extension, today. There is no `article.url` worth fetching: its
        // scheme is synthetic, and `isPDF`'s HEAD request would only fail or hang against it.
        if article.isBook {
            await importBook(article)
            return
        }

        // A PDF that came in as a file is already here, copied in by whatever queued it,
        // as a book's file is. Nothing is fetched — and one with no address of its own
        // has nowhere to be fetched from.
        if article.isPDF, store.isReadable(store.documentURL(for: article)) {
            await importPDF(article)
            return
        }
        if article.isPDF, !article.hasWebAddress {
            // Still on its way down from iCloud, queued on another device: it is
            // finished when it lands, not failed now.
            guard !store.isDocumentDownloading(for: article),
                  var missing = articles.first(where: { $0.id == article.id }) else { return }
            missing.state = .failed
            replace(missing)
            return
        }

        // Shared from Safari, and read there while the reader had the page open: the
        // share extension keeps that reading beside the article when it could not finish
        // storing it itself. It is what gets stored — the page as the reader saw it,
        // signed in — and nothing is fetched for it but its pictures.
        let captured = store.capture(for: article)

        // A PDF has no reader text to pull out of it — it is already the document. Save
        // the file itself and let the reader render it.
        if captured == nil, await Self.isPDF(article.url) {
            await savePDF(article)
            return
        }

        do {
            let result: ExtractionResult
            if let captured {
                result = ExtractionResult(captured, url: article.url)
            } else {
                result = try await ArticleExtractor.shared.extract(url: article.url)
            }
            guard var updated = articles.first(where: { $0.id == article.id }) else { return }
            updated.title = result.title.isEmpty ? updated.title : result.title
            updated.byline = result.byline.isEmpty ? nil : result.byline
            updated.siteName = result.site.isEmpty ? nil : result.site
            updated.excerpt = result.excerpt.isEmpty ? nil : String(result.excerpt.prefix(320))
            updated.wordCount = result.wordCount
            updated.statedMinutes = result.minutes.flatMap { $0 > 0 ? $0 : nil }
            updated.publishedAt = PublishedDate.parse(result.published)
            // Saved as a bare address, it is named after one. Now it has a title, its
            // note and folder take that name before anything more is written into them.
            await store.rename(updated)
            // Pull the pictures onto the device before the body is written, so what is
            // stored already points at the copies rather than at the web.
            let offline = await OfflineAssets.localize(html: result.html, article: updated, store: store)
            updated.state = store.writeBody(offline.html, for: updated) ? .ready : .failed
            // The note, written from the same fetch: same article, same pictures, in a
            // format that outlives this app.
            let body = MarkdownSidecar.body(article: updated, markdown: result.markdown,
                                            assets: offline.assets,
                                            assetsPath: store.assetsLinkPath(for: updated))
            await store.writeNote(updated, body: body)
            if captured != nil, updated.state == .ready { store.removeCapture(for: updated) }
            replace(updated)
            // Shared from Safari while it was being fetched: what was fetched is what
            // the app could get, signed out, and the page is what the reader saw.
            if captured == nil, store.hasCapture(for: updated) {
                Task { await extract(updated) }
            }
        } catch {
            guard var updated = articles.first(where: { $0.id == article.id }) else { return }
            updated.state = .failed
            replace(updated)
            // Only the fetch throws. If the page arrived from Safari while it was being
            // tried, the page is what gets stored, and there is nothing to report.
            if store.hasCapture(for: updated) {
                Task { await extract(updated) }
            } else {
                lastError = error.localizedDescription
            }
        }
    }

    /// Is this a PDF? The extension is only a hint — plenty of PDFs are served from a
    /// path that does not end in one — so the server is asked, and the answer falls back
    /// to the extension when it cannot be.
    private static func isPDF(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 12
        if let (_, response) = try? await URLSession.shared.data(for: request),
           let mime = (response as? HTTPURLResponse)?
               .value(forHTTPHeaderField: "Content-Type")?.lowercased() {
            if mime.contains("application/pdf") { return true }
            if mime.contains("text/html") { return false }
        }
        return url.pathExtension.lowercased() == "pdf"
    }

    private func savePDF(_ article: SavedArticle) async {
        var request = URLRequest(url: article.url)
        request.timeoutInterval = 60
        guard let (data, _) = try? await URLSession.shared.data(for: request), !data.isEmpty,
              var updated = articles.first(where: { $0.id == article.id }) else {
            guard var failed = articles.first(where: { $0.id == article.id }) else { return }
            failed.state = .failed
            replace(failed)
            return
        }
        updated.kind = .pdf
        updated.pageCount = PDFDocument(data: data)?.pageCount
        if updated.title.isEmpty || updated.title == updated.host {
            let name = article.url.deletingPathExtension().lastPathComponent
            let cleaned = name.replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
            if !cleaned.isEmpty { updated.title = cleaned }
        }
        // A page count is the honest unit for a PDF; the reader shows it in place of a
        // reading time, which would be a guess about something we cannot see inside.
        updated.wordCount = 0
        await store.rename(updated)
        updated.state = store.writeDocument(data, for: updated) ? .ready : .failed
        // The note embeds the document, so it opens in place in anything that reads it.
        await store.writeNote(updated, body: nil)
        replace(updated)
    }

    /// Finishes a PDF whose file is already in its folder: counts its pages, gives it
    /// the name it will keep, and writes its note.
    private func importPDF(_ article: SavedArticle) async {
        let fileURL = store.documentURL(for: article)
        let outcome = await Task.detached(priority: .userInitiated) { PDFFile.inspect(fileURL) }.value
        guard var updated = articles.first(where: { $0.id == article.id }) else { return }
        switch outcome {
        case .success(let facts):
            updated.kind = .pdf
            updated.pageCount = facts.pageCount
            if updated.title.isEmpty || updated.title == updated.host, let title = facts.title {
                updated.title = title
            }
            if updated.byline == nil { updated.byline = facts.author }
            updated.wordCount = 0
            await store.rename(updated)
            updated.state = .ready
            await store.writeNote(updated, body: nil)
        case .failure(let problem):
            updated.state = .failed
            lastError = problem.title
        }
        replace(updated)
    }

    /// Takes a book or a PDF already vetted by the caller (guard already run, metadata
    /// already read) and queues it the same way one that arrived through the share
    /// extension would — one folder, one pending item, extracted on the next pass.
    @discardableResult
    func addFile(_ article: SavedArticle, from fileURL: URL) -> SavedArticle {
        if let existing = articles.first(where: { $0.url == article.url }) {
            if existing.isArchived { setArchived(existing, false) }
            if existing.state == .failed { retry(existing) }
            return existing
        }
        articles.insert(article, at: 0)
        dirty.insert(article.id)
        persist()
        store.adoptDocument(from: fileURL, for: article)
        Task { await extract(article) }
        return article
    }

    /// Unzips and flattens a book already stored by whatever queued it. Real work — a
    /// long novel is not something to do on the main actor — so it runs detached and only
    /// the finished `SavedArticle` mutation comes back to it.
    private func importBook(_ article: SavedArticle) async {
        let store = self.store
        let outcome: Result<BookImporter.Imported, Error> = await Task.detached(priority: .userInitiated) {
            do { return .success(try BookImporter.importBook(for: article, store: store)) }
            catch { return .failure(error) }
        }.value

        guard var updated = articles.first(where: { $0.id == article.id }) else { return }
        switch outcome {
        case .success(let imported):
            updated.title = imported.title.isEmpty ? updated.title : imported.title
            updated.byline = imported.creator
            updated.siteName = imported.publisher
            updated.wordCount = imported.wordCount
            updated.chapterCount = imported.chapters.count
            updated.coverAsset = imported.coverAssetName
            updated.coverAssetClass = imported.coverAssetClass
            updated.state = .ready
            // Named after the file it came in as until now; the book has a title of its
            // own, and its note shows the cover and links the book.
            await store.rename(updated)
            await store.writeNote(updated, body: nil)
        case .failure(let error):
            updated.state = .failed
            lastError = error.localizedDescription
        }
        replace(updated)
    }

    func markRead(_ article: SavedArticle) {
        guard var found = articles.first(where: { $0.id == article.id }), found.readAt == nil else { return }
        found.readAt = .now
        replace(found)
    }

    /// Opened to read, now. Kept apart from `markRead`, which records the first time
    /// only: this is the one the front page follows.
    func noteOpened(_ article: SavedArticle) {
        guard var found = articles.first(where: { $0.id == article.id }) else { return }
        found.openedAt = .now
        replace(found)
    }

    func setArchived(_ article: SavedArticle, _ archived: Bool) {
        guard var found = articles.first(where: { $0.id == article.id }) else { return }
        found.isArchived = archived
        if archived, found.readAt == nil { found.readAt = .now }
        // Taken out of the archive is put back to be read: it goes to Unread, not to
        // All. It is read again the next time it is opened — not now, if it is the one
        // open, which is only marked read on its way in.
        if !archived { found.readAt = nil }
        replace(found)
    }

    func setScroll(_ fraction: Double, for article: SavedArticle) {
        guard let i = articles.firstIndex(where: { $0.id == article.id }) else { return }
        // A hundredth of an article is a line or two. Of a five-hundred-page PDF it is
        // five pages, so there the step is half a page.
        let step = min(0.01, 0.5 / Double(max(1, article.pageCount ?? 1)))
        guard abs(articles[i].lastScroll - fraction) > step else { return }
        articles[i].lastScroll = fraction
        dirty.insert(articles[i].id)
        edited[articles[i].id] = .now
        // Scroll updates arrive continuously; write them out lazily.
        schedulePersist()
    }

    func delete(_ article: SavedArticle) {
        store.delete(article)
        articles.removeAll { $0.id == article.id }
        dirty.remove(article.id)
        removed[article.id] = .now
        persist()
    }

    // MARK: - Clipboard

    /// True when the clipboard *probably* holds a link — found out without reading the
    /// contents, so iOS doesn't show a paste banner until the user asks for it.
    ///
    /// `hasURLs` alone is not the answer. It is true only for a link put on the
    /// clipboard *as* a link — Safari's address bar — and false for the same address
    /// copied out of a message, a note, or a mail, which is plain text and is how most
    /// links travel. So plain text is looked at too, by the system's own pattern
    /// detector, which says whether there is probably a web address in it without
    /// handing the text over. It answers asynchronously, which is why this is held
    /// rather than computed; see `checkClipboard()`.
    private(set) var clipboardMayHoldLink = false
    @ObservationIgnored private var clipboardChangeCount = -1
    /// The clipboard that was last saved from, so the offer is not made twice for the
    /// same copy. The count is the system's and outlives the app, so it is kept.
    private static let takenClipboardKey = "library.takenClipboard"

    /// Look at the clipboard again. Cheap to call whenever the reader might have copied
    /// something — coming back to the app, opening the list — and does nothing if the
    /// clipboard has not changed since last time.
    func checkClipboard() {
        let board = UIPasteboard.general
        guard board.changeCount != clipboardChangeCount else { return }
        clipboardChangeCount = board.changeCount
        // Already saved, this exact copy. The offer was taken; it is not made again
        // until there is something new to make it about.
        guard board.changeCount != UserDefaults.standard.integer(forKey: Self.takenClipboardKey)
        else { clipboardMayHoldLink = false; return }
        if board.hasURLs { clipboardMayHoldLink = true; return }
        guard board.hasStrings else { clipboardMayHoldLink = false; return }
        let count = board.changeCount
        board.detectPatterns(for: [\.probableWebURL]) { [weak self] result in
            let found = ((try? result.get()) ?? []).contains(\.probableWebURL)
            Task { @MainActor in
                // Only if it is still the same clipboard that was asked about.
                guard let self, self.clipboardChangeCount == count else { return }
                self.clipboardMayHoldLink = found
            }
        }
    }

    /// Move the library into iCloud if it is available, then keep up with it.
    ///
    /// Everything before this point works against the local copy, so a slow or absent
    /// iCloud never delays the first read.
    ///
    /// It keeps asking, which matters more than it looks.
    /// `url(forUbiquityContainerIdentifier:)` returns nil both when iCloud is genuinely
    /// unavailable and when the container has simply not been provisioned on this device
    /// yet — and a first launch on a new device is exactly when provisioning is still in
    /// flight, which is exactly when the reader is expecting to find the library they
    /// already have somewhere else. Asking once and giving up leaves them looking at an
    /// empty shelf with nothing to explain it.
    func startSync() async {
        guard syncState != .cloud, !syncing else { return }
        syncing = true
        defer { syncing = false }

        var delay: UInt64 = 1
        for attempt in 0..<7 {
            if await store.adoptCloud() {
                syncState = .cloud
                await store.drainInbox()
                await reload()
                cloud.watch()
                cloudObserver = NotificationCenter.default.addObserver(
                    forName: CloudLibrary.didChange, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshFromDiskSoon() }
                }
                return
            }
            // Don't sleep past the last attempt; the answer is already in.
            guard attempt < 6 else { break }
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 30)
        }
        syncState = .local
    }

    /// The preferences an earlier build carried into iCloud with the library, if they
    /// are still there to be taken back. See `ArticleStore.reclaimStrayPreferences`.
    func reclaimStrayPreferences() async -> Data? {
        await store.reclaimStrayPreferences()
    }

    /// On returning to the app, take anything the share extension queued while away.
    ///
    /// Also worth another look for iCloud: the reader may have gone to Settings and
    /// turned it on, which is the likeliest thing to have happened while they were away.
    func pickUpInbox() {
        Task {
            await store.drainInbox()
            await reload()
            if syncState != .cloud { await startSync() }
        }
    }

    /// Keep whatever link was pasted. The text comes from the system's paste control
    /// (see `AmberPasteControl`) rather than from reading the pasteboard here — reading
    /// it is what makes the system ask first.
    func add(pasted text: String) {
        guard let url = Self.link(in: text) else { return }
        add(url: url)
        // Taken. The bar goes down until the clipboard holds something else.
        UserDefaults.standard.set(UIPasteboard.general.changeCount, forKey: Self.takenClipboardKey)
        clipboardMayHoldLink = false
    }

    /// The link in a piece of pasted text.
    ///
    /// The text is rarely just the address. A link copied out of a message comes with
    /// the message — "check this out https://… thanks" — and one copied from a note
    /// comes with a newline on the end; asked to read either as a URL whole, nothing
    /// is found and the paste does nothing at all, with the row above it still
    /// promising a link. So the address is taken as one if it is one, and otherwise
    /// the first web address in the text is what was meant.
    static func link(in text: String) -> URL? {
        if let url = BrowserModel.url(from: text) { return url }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: range) {
            guard let url = match.url, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            return Self.normalize(url)
        }
        return nil
    }

    // MARK: - Storage

    private func replace(_ article: SavedArticle) {
        guard let i = articles.firstIndex(where: { $0.id == article.id }) else { return }
        articles[i] = article
        dirty.insert(article.id)
        edited[article.id] = .now
        persist()
    }

    /// When each article was last changed, or removed, on this device, for `merge`.
    @ObservationIgnored private var edited: [UUID: Date] = [:]
    @ObservationIgnored private var removed: [UUID: Date] = [:]

    /// Articles changed since they were last written. Only these are written: every
    /// `state.json` in the library rewritten for one change is that many files for
    /// iCloud to carry up, and that many changes to be told about and to scan for.
    @ObservationIgnored private var dirty: Set<UUID> = []

    @ObservationIgnored private var persistTask: Task<Void, Never>?

    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    func persist() {
        let changed = articles.filter { dirty.contains($0.id) }
        dirty.removeAll()
        store.save(changed)
        store.writeIndexCache(articles)
    }

    /// Puts right the dates saved before a day was understood to be a day.
    ///
    /// An article saved earlier kept whatever `PublishedDate.parse` made of it at the
    /// time, so a day-granularity date is sitting in the library an instant into the
    /// wrong one.
    /// Nothing else will ever correct it: the page is not fetched again, and the stored
    /// date is what the reader and the sidecar both print.
    ///
    /// Only a date that is exactly midnight UTC is touched — the shape a day took on the
    /// way through. Running this twice changes nothing the second time: a repaired date
    /// is anchored locally and no longer looks like one of these, and where the reader
    /// keeps UTC time it already maps to itself. So it can run at every launch, and on
    /// whatever another device has since written into iCloud, without a marker to say it
    /// has been here.
    private func repairStoredDates() {
        var repaired: [SavedArticle] = []
        for i in articles.indices {
            guard let stored = articles[i].publishedAt,
                  let corrected = Self.localDay(matching: stored) else { continue }
            articles[i].publishedAt = corrected
            repaired.append(articles[i])
        }
        guard !repaired.isEmpty else { return }
        store.save(repaired)
        for article in repaired { store.setPublished(for: article) }
    }

    /// Local midnight on the day a stored date names, when that date is exactly midnight
    /// UTC. Nil for anything else — a real moment, or a date already anchored where the
    /// reader is.
    static func localDay(matching date: Date) -> Date? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = utc.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond],
                                       from: date)
        guard parts.hour == 0, parts.minute == 0, parts.second == 0, (parts.nanosecond ?? 0) == 0
        else { return nil }
        var day = DateComponents()
        day.year = parts.year
        day.month = parts.month
        day.day = parts.day
        guard let local = Calendar.current.date(from: day), local != date else { return nil }
        return local
    }

    /// Strip tracking noise so the same article shared twice is recognised as one item.
    static func normalize(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let junk: Set<String> = ["utm_source", "utm_medium", "utm_campaign", "utm_term",
                                 "utm_content", "utm_name", "fbclid", "gclid", "mc_cid",
                                 "mc_eid", "igshid", "ref", "ref_src", "s", "cmpid"]
        if let items = comps.queryItems {
            let kept = items.filter { !junk.contains($0.name.lowercased()) }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        comps.fragment = nil
        return comps.url ?? url
    }
}
