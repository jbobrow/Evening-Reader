import Foundation
import PDFKit

/// A PDF handed over as a file — from Files, Mail, or another app's share sheet — rather
/// than found at an address. Shared by the app and the share extension, so both say the
/// same thing about the same file.
///
/// The counterpart of `EpubInspector` for a book, and much less work: a PDF is already the
/// document the reader shows, so there is nothing to unpack. All that is settled here is
/// whether it can be opened at all, and what to call it.
enum PDFFile {
    enum Problem: Error {
        /// Opens only with a password, which the reader has no way to ask for.
        case locked
        /// Not a PDF, or one too damaged to open.
        case unreadable

        var title: String {
            switch self {
            case .locked: return String(localized: "This PDF is locked with a password.")
            case .unreadable: return String(localized: "That doesn't look like a PDF.")
            }
        }

        var detail: String {
            switch self {
            case .locked:
                return String(localized: "Evening Reader can't open a PDF that asks for a password. Save a copy without one from the app it came from, and share that instead.")
            case .unreadable:
                return String(localized: "This file isn't something Evening Reader knows how to open as a PDF.")
            }
        }
    }

    /// What the file says about itself.
    struct Facts {
        var title: String?
        var author: String?
        var pageCount: Int
    }

    /// By what the file starts with, and failing that by what it is called. A PDF opened
    /// from another app can arrive under a name with no extension at all.
    static func isPDF(_ fileURL: URL) -> Bool {
        if let handle = try? FileHandle(forReadingFrom: fileURL) {
            defer { try? handle.close() }
            // The marker is allowed a little leading junk; real files put it first.
            if let head = try? handle.read(upToCount: 1024),
               head.range(of: Data("%PDF-".utf8)) != nil { return true }
        }
        return fileURL.pathExtension.lowercased() == "pdf"
    }

    static func inspect(_ fileURL: URL) -> Result<Facts, Problem> {
        guard let document = PDFDocument(url: fileURL) else { return .failure(.unreadable) }
        guard !document.isLocked else { return .failure(.locked) }
        guard document.pageCount > 0 else { return .failure(.unreadable) }
        let attributes = document.documentAttributes ?? [:]
        return .success(Facts(title: sensible(attributes[PDFDocumentAttribute.titleAttribute] as? String),
                              author: sensible(attributes[PDFDocumentAttribute.authorAttribute] as? String),
                              pageCount: document.pageCount))
    }

    /// The item to save for this file: under `source` when it also came with the address
    /// it was fetched from, and otherwise under an identity made from the file itself.
    /// `name` is what the file was called where it came from, when the copy in hand has
    /// lost that.
    static func article(for fileURL: URL, name: String? = nil, source: URL? = nil) -> Result<SavedArticle, Problem> {
        switch inspect(fileURL) {
        case .failure(let problem):
            return .failure(problem)
        case .success(let facts):
            guard let url = source ?? BookIdentity.url(pdfAt: fileURL) else { return .failure(.unreadable) }
            var article = SavedArticle(kind: .pdf, url: url,
                                       title: facts.title ?? title(fromFileName: name ?? fileURL.lastPathComponent),
                                       state: .pending)
            article.byline = facts.author
            article.pageCount = facts.pageCount
            return .success(article)
        }
    }

    // MARK: - Contents

    /// The PDF's own outline, flattened into the list a book's contents are kept as.
    /// Read from the file each time it is opened: it is already on the device, and a
    /// PDF's outline is its own to change. Empty for a PDF that has none.
    static func contents(of fileURL: URL) -> [BookChapter] {
        guard let document = PDFDocument(url: fileURL), let root = document.outlineRoot else { return [] }
        var chapters: [BookChapter] = []
        func walk(_ item: PDFOutline, depth: Int) {
            for index in 0..<item.numberOfChildren {
                guard let child = item.child(at: index) else { continue }
                let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // An entry can point by destination or by a go-to action; either is a page.
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                if !title.isEmpty, let page = destination?.page {
                    chapters.append(BookChapter(title: title,
                                                href: pageAnchor(document.index(for: page)),
                                                depth: min(depth, 4)))
                }
                // Deep enough for any real outline, and a stop for one that loops.
                if depth < 8, chapters.count < 2000 { walk(child, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
        return chapters
    }

    /// Where a contents entry leads, in the `href` a book's entry keeps a path in.
    static func pageAnchor(_ pageIndex: Int) -> String { "page:\(pageIndex)" }

    static func pageIndex(of chapter: BookChapter) -> Int? {
        chapter.href.hasPrefix("page:") ? Int(chapter.href.dropFirst(5)) : nil
    }

    /// The entry being read at `pageIndex`: the last one that starts on or before it.
    static func currentAnchor(in chapters: [BookChapter], at pageIndex: Int) -> String? {
        var best: (page: Int, href: String)?
        for chapter in chapters {
            guard let page = Self.pageIndex(of: chapter), page <= pageIndex else { continue }
            if best == nil || page >= best!.page { best = (page, chapter.href) }
        }
        return best?.href
    }

    /// A file name as a title: its extension off, and the separators that stand in for
    /// spaces in a file name turned back into them.
    static func title(fromFileName name: String) -> String {
        let base = name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
        let cleaned = base.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? String(localized: "PDF") : cleaned
    }

    /// A PDF's title field is filled in by whatever made the file, and is as often the
    /// name of the document it was exported from as a title: "Microsoft Word - draft3.docx",
    /// "untitled", "report.indd". Those say less than the file's own name does.
    private static func sensible(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), text.count > 2 else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("microsoft word") || lower.hasPrefix("untitled") { return nil }
        let junkEndings = [".doc", ".docx", ".pdf", ".indd", ".tex", ".dvi", ".ps", ".rtf", ".pages", ".qxd", ".ppt", ".pptx"]
        if junkEndings.contains(where: lower.hasSuffix) { return nil }
        return text
    }
}
