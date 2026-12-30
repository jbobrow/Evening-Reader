import Foundation

/// A web page read while the reader had it open: what the share extension's script
/// (`AmberGlowShare/Capture`) brings back from Safari at the moment a page is shared.
///
/// It is the article as the reader could see it — signed in, past the paywall — which
/// the app, fetching the same address later and signed in to nothing, may not be given.
/// The fields are those of the app's `ExtractionResult` that a saved article keeps, and
/// the same ones the browser extension on the Mac hands to `LibraryDrop`.
struct CapturedPage: Codable {
    var title: String
    var byline: String
    var site: String
    var published: String
    var excerpt: String
    var wordCount: Int
    /// How many minutes the page says it takes to read, when it says.
    var minutes: Int?
    var html: String
    var markdown: String

    /// From the script's answer as Safari delivers it, a dictionary of text and numbers.
    /// Nil when there is no article in it.
    init?(scriptAnswer: Any?) {
        guard let fields = scriptAnswer as? [String: Any],
              let html = fields["html"] as? String, !html.isEmpty else { return nil }
        func text(_ key: String) -> String { fields[key] as? String ?? "" }
        title = text("title")
        byline = text("byline")
        site = text("site")
        published = text("published")
        excerpt = text("excerpt")
        wordCount = (fields["wordCount"] as? NSNumber)?.intValue ?? 0
        minutes = (fields["minutes"] as? NSNumber)?.intValue
        self.html = html
        markdown = text("markdown")
    }

    /// The article's details, as `Library.extract` takes them from a page it fetched.
    func describe(_ article: inout SavedArticle) {
        if !title.isEmpty { article.title = title }
        article.byline = byline.isEmpty ? nil : byline
        article.siteName = site.isEmpty ? nil : site
        article.excerpt = excerpt.isEmpty ? nil : String(excerpt.prefix(320))
        article.wordCount = wordCount
        article.statedMinutes = minutes.flatMap { $0 > 0 ? $0 : nil }
        article.publishedAt = PublishedDate.parse(published)
    }

    /// Stores the page as the article, ready to read: `Library.extract` from the point
    /// it has the page — the pictures pulled down, the body, the record, the note, in
    /// that order — and the same as `LibraryDrop.fill` does on the Mac.
    ///
    /// Nil when the body could not be written, or when the task was cancelled while the
    /// pictures were coming down. Either way the article is left as it was, still
    /// waiting, with the page beside it (see `ArticleStore.writeCapture`) for the app to
    /// finish from.
    ///
    /// The page is left beside the article when this succeeds, too. The share extension
    /// cannot see the library, only what it has put in the app group; if the address
    /// turns out to be one the library already has, the page is what the app fills that
    /// article in from (`ArticleStore.drainInbox`), and otherwise the app drops it.
    ///
    /// `pictures` is told how far through the page's pictures it has got, for a card
    /// that is showing the save as it goes.
    func fill(_ article: SavedArticle, in store: ArticleStore,
              pictures: ((_ done: Int, _ total: Int) -> Void)? = nil) async -> SavedArticle? {
        var updated = article
        describe(&updated)
        // Queued as a bare address, it is named after one. Now it has a title, its note
        // and folder take that name before anything more is written into them.
        await store.rename(updated)
        let offline = await OfflineAssets.localize(html: html, article: updated, store: store,
                                                   progress: pictures)
        guard !Task.isCancelled, store.writeBody(offline.html, for: updated) else { return nil }
        updated.state = .ready
        // The record before the note: a note that reaches another device before its
        // record is read there as an article that failed, until the record lands.
        store.save(updated)
        let body = MarkdownSidecar.body(article: updated, markdown: markdown,
                                        assets: offline.assets,
                                        assetsPath: store.assetsLinkPath(for: updated))
        await store.writeNote(updated, body: body)
        await store.flush()
        return updated
    }
}

extension ArticleStore {
    /// Keeps a captured page beside an article, as `capture.json` in its folder, so
    /// whatever finishes the article — the share extension in the next few seconds, or
    /// the app when it is next opened, if the extension was stopped first — finishes it
    /// from the page and not from the address. An article that is waiting, with a page
    /// beside it, is stored from the page: that is the whole of the arrangement.
    @discardableResult
    func writeCapture(_ page: CapturedPage, for article: SavedArticle) -> Bool {
        let dir = folder(for: article)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(page).write(to: dir.appendingPathComponent(Self.captureName),
                                                 options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// The page captured for an article that is still waiting, if there is one and it
    /// is on this device.
    func capture(for article: SavedArticle) -> CapturedPage? {
        let url = folder(for: article).appendingPathComponent(Self.captureName)
        guard FileManager.default.fileExists(atPath: url.path), isReadable(url),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CapturedPage.self, from: data)
    }

    /// Whether there is a page beside the article, here or still on its way down.
    func hasCapture(for article: SavedArticle) -> Bool {
        FileManager.default.fileExists(
            atPath: folder(for: article).appendingPathComponent(Self.captureName).path)
    }

    /// Once the article is stored, the page it was stored from is only a second copy.
    func removeCapture(for article: SavedArticle) {
        try? FileManager.default.removeItem(
            at: folder(for: article).appendingPathComponent(Self.captureName))
    }
}
