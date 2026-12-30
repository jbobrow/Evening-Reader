import Foundation

/// A page the reader has saved. Shared between the app and the share extension.
struct SavedArticle: Codable, Identifiable, Hashable {
    enum State: String, Codable {
        /// Queued by the share extension; body has not been extracted yet.
        case pending
        /// Reader text was extracted and cached on disk.
        case ready
        /// Extraction failed; the page can still be opened in the live web view.
        case failed
    }

    /// What the folder holds. Absent on anything saved before PDFs existed, which is
    /// why it is optional rather than defaulted — a synthesised default is not applied
    /// when the key is simply missing from the JSON.
    enum Kind: String, Codable {
        case article, pdf, book
    }

    var id: UUID = UUID()
    var kind: Kind?
    var url: URL
    var title: String
    var byline: String?
    var siteName: String?
    var excerpt: String?
    var wordCount: Int = 0
    /// How many minutes the page itself says it takes to read. Nil when it doesn't say,
    /// and on anything saved before this was kept.
    var statedMinutes: Int?
    var addedAt: Date = .now
    var publishedAt: Date?
    var readAt: Date?
    /// When it was last opened to read, whatever its state. `readAt` is set once and
    /// stays; this one moves, and is what makes an article the one to continue.
    var openedAt: Date?
    var lastScroll: Double = 0
    var isArchived: Bool = false
    /// The note's tags. The app writes none of its own; these are the reader's, from the
    /// note's front matter, kept so they can be searched and are never written over.
    var tags: [String]?
    var state: State = .pending
    /// File name (not a full path) of the cached reader HTML inside the store's `Bodies` folder.
    var bodyFile: String?

    /// Pages, for a PDF. Nothing else has one.
    var pageCount: Int?

    /// Chapters, for a book. Set once at import, from the flattened spine.
    var chapterCount: Int?
    /// The asset file name of the cover image, if the book had one — resolved as
    /// `amber-asset://<id>/<name>`, same as any other picture pulled out of it.
    var coverAsset: String?
    /// `"ag-line"` or `"ag-photo"` — the same drawing-or-photograph judgment every other
    /// picture in a book gets, so the cover is treated correctly at night too.
    var coverAssetClass: String?

    var isPDF: Bool { kind == .pdf }
    var isBook: Bool { kind == .book }

    /// What to show where a reading time would go. A page count is the honest unit for a
    /// PDF: its text is not ours to count, so a minute estimate would be a guess. A book's
    /// word count is real, but minutes read as absurd past the first hour — nobody thinks
    /// of a novel as "412 minutes".
    var lengthLabel: String {
        if isPDF {
            guard let pages = pageCount, pages > 0 else { return "PDF" }
            return pages == 1 ? String(localized: "1 page") : String(localized: "\(pages) pages")
        }
        if isBook {
            let minutes = estimatedMinutes
            guard minutes >= 60 else { return String(localized: "\(minutes) min") }
            let hours = minutes / 60
            let rest = minutes % 60
            return rest == 0 ? String(localized: "\(hours) hr") : String(localized: "\(hours) hr \(rest) min")
        }
        return String(localized: "\(estimatedMinutes) min")
    }

    /// The publisher's figure where the page gave one, so the reader is never shown two;
    /// otherwise counted from the words.
    var estimatedMinutes: Int { statedMinutes ?? max(1, Int((Double(wordCount) / 235.0).rounded())) }

    /// What is left, for something part-way through: "14 min left", "3 pages left". Nil
    /// for anything not yet begun, where the whole length is the honest figure.
    var remainingLabel: String? {
        guard lastScroll > 0.02 else { return nil }
        let fraction = max(0, 1 - lastScroll)
        if isPDF {
            guard let pages = pageCount, pages > 0 else { return nil }
            let left = max(1, Int((Double(pages) * fraction).rounded()))
            return left == 1 ? String(localized: "1 page left") : String(localized: "\(left) pages left")
        }
        let minutes = max(1, Int((Double(estimatedMinutes) * fraction).rounded()))
        guard minutes >= 60 else { return String(localized: "\(minutes) min left") }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? String(localized: "\(hours) hr left") : String(localized: "\(hours) hr \(rest) min left")
    }

    var host: String {
        guard var h = url.host else { return url.absoluteString }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// Where `host` would go in the library row and the reader chrome, for something that
    /// was never fetched from a host. A book's synthetic identity url has no host worth
    /// printing; its author is what belongs there instead.
    var sourceLabel: String {
        if isBook { return byline ?? String(localized: "Book") }
        if !hasWebAddress { return byline ?? String(localized: "PDF") }
        return host
    }

    /// Whether `url` is somewhere on the web. A book never is, and neither is a PDF that
    /// came in as a file: each is saved under an identity made up for it, which is
    /// nothing to copy as a link or open in the browser.
    var hasWebAddress: Bool { url.scheme?.lowercased().hasPrefix("http") == true }

    var displayTitle: String { title.isEmpty ? host : title }
}
