import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// "Save to Evening Reader" in the share sheet — the supported way to get a page out of
/// Safari (including one opened from the Reading List) and into the library.
final class ShareViewController: UIViewController {

    private var phase: SavePhase = .working {
        didSet {
            host?.rootView = SaveCard(phase: phase, palette: palette)
            // The card changes under VoiceOver's finger without it moving, so the
            // outcome is said aloud.
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: phase.spoken)
            }
        }
    }

    private var host: UIHostingController<SaveCard>?

    /// Follow whatever warmth the user last set in the app.
    private lazy var palette: AmberPalette = {
        let defaults = UserDefaults(suiteName: ArticleStore.appGroupID) ?? .standard
        let warmth = defaults.object(forKey: "display.warmth") as? Double ?? 0.62
        let glow = defaults.object(forKey: "display.glow") as? Double ?? 0.85
        let polarity = AmberPalette.Polarity(
            rawValue: defaults.string(forKey: "display.polarity") ?? "") ?? .paper
        return AmberPalette(warmth: warmth, glow: glow, contrast: 0.5, polarity: polarity)
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let controller = UIHostingController(rootView: SaveCard(phase: phase, palette: palette))
        controller.view.backgroundColor = .clear
        addChild(controller)
        view.addSubview(controller.view)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            controller.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controller.view.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            controller.view.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor)
        ])
        controller.didMove(toParent: self)
        host = controller

        Task { await save() }
    }

    /// What was actually handed over: a web page (the extension's original and still
    /// primary job), or a book or PDF file, now that the activation rule accepts them.
    private enum Shared {
        case link(URL, title: String?)
        case book(URL)   // a temporary file URL; read before this run ends
        /// A PDF as a file: the same kind of temporary URL, what the file was called,
        /// and the address it came from when the app sharing it gave that too.
        case pdf(URL, name: String?, source: URL?)
    }

    private func save() async {
        guard let shared = await resolveShared() else {
            phase = .failed(String(localized: "Nothing to save from here."))
            finish(after: 1.5)
            return
        }

        switch shared {
        case .link(let url, let title):
            saveLink(url, title: title)
        case .book(let fileURL):
            await saveBook(fileURL)
        case .pdf(let fileURL, let name, let source):
            savePDF(fileURL, name: name, source: source)
        }
    }

    /// A PDF needs no unpacking, so all that is left for the app is its note. The file
    /// is checked here — that it opens, and without a password — and copied on disk.
    private func savePDF(_ fileURL: URL, name: String?, source: URL?) {
        switch PDFFile.article(for: fileURL, name: name, source: source) {
        case .success(let article):
            let store = ArticleStore.shared
            // Shared before and still waiting in the app group: `append` keeps that one,
            // so the file goes into its folder rather than a second one's.
            let kept = store.append(article).first { $0.url == article.url } ?? article
            guard store.adoptDocument(from: fileURL, for: kept) else {
                phase = .failed(String(localized: "Couldn't save that PDF."))
                finish(after: 1.6)
                return
            }
            phase = .saved(kept.title)
            finish(after: 1.1)
        case .failure(let problem):
            phase = .failed(problem.title, detail: problem.detail)
            finish(after: 3.2)
        }
    }

    private func saveLink(_ url: URL, title: String?) {
        var article = SavedArticle(url: url, title: title ?? "")
        if article.title.isEmpty {
            article.title = url.host?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString
        }
        article.siteName = url.host?.replacingOccurrences(of: "www.", with: "")
        article.state = .pending
        ArticleStore.shared.append(article)

        phase = .saved(article.title)
        finish(after: 1.1)
    }

    /// Reads only enough of the file to know whether it can be saved at all — the central
    /// directory and a couple of small package files — and says so plainly if not, rather
    /// than queuing something that can only fail later, silently, in the app.
    ///
    /// The extension deliberately goes no further than this: it has no iCloud entitlement
    /// and a tight memory budget, so the actual unpacking happens in the app, off the
    /// share sheet, once `drainInbox()` carries this item the rest of the way over.
    private func saveBook(_ fileURL: URL) async {
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
            phase = .failed(String(localized: "Couldn't read that file."))
            finish(after: 1.6)
            return
        }

        do {
            let (_, package) = try EpubInspector.open(data: data)
            var article = SavedArticle(kind: .book,
                                       url: BookIdentity.url(package: package, fileData: data),
                                       title: package.title, state: .pending)
            article.byline = package.creator
            article.siteName = package.publisher
            let store = ArticleStore.shared
            store.append(article)
            guard store.adoptDocument(from: fileURL, for: article) else {
                phase = .failed(String(localized: "Couldn't save that book."))
                finish(after: 1.6)
                return
            }
            phase = .saved(article.title)
            finish(after: 1.1)
        } catch let failure as EpubInspector.Failure {
            phase = .failed(failure.problem.title, detail: failure.problem.detail)
            finish(after: 3.2)
        } catch {
            phase = .failed(String(localized: "That doesn't look like a book Evening Reader can open."))
            finish(after: 1.8)
        }
    }

    private func resolveShared() async -> Shared? {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return nil }
        let sharedTitle = items.compactMap { $0.attributedContentText?.string }
            .first { !$0.isEmpty && URL(string: $0) == nil }

        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.epub.identifier),
                   let fileURL = await Self.loadFile(provider, type: UTType.epub) {
                    return .book(fileURL)
                }
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier),
                   let fileURL = await Self.loadFile(provider, type: UTType.pdf) {
                    return .pdf(fileURL, name: provider.suggestedName,
                                source: await Self.webAddress(in: item))
                }
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                   url.scheme?.hasPrefix("http") == true {
                    return .link(url, title: sharedTitle)
                }
            }
            // Safari sometimes hands over the page as text; find a link inside it.
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
                   let url = Self.firstLink(in: text) {
                    return .link(url, title: sharedTitle)
                }
            }
        }
        return nil
    }

    /// `loadFileRepresentation` hands over a URL to a file that is deleted the moment the
    /// completion handler returns, so the copy has to happen inside it — there is no safe
    /// way to hop back to this scope first and read it later.
    private static func loadFile(_ provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { continuation.resume(returning: nil); return }
                // In a folder of its own, under the name it came with: that name is the
                // only title a PDF with none of its own has.
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// The address that came along with a file, if the app sharing it gave one.
    private static func webAddress(in item: NSExtensionItem) async -> URL? {
        for provider in item.attachments ?? []
        where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
               url.scheme?.hasPrefix("http") == true { return url }
        }
        return nil
    }

    private static func firstLink(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = detector?.firstMatch(in: text, options: [], range: range),
              let url = match.url, url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    private func finish(after seconds: Double) {
        // Long enough, with VoiceOver on, for the outcome to be said before the card goes.
        let seconds = UIAccessibility.isVoiceOverRunning ? max(seconds, 3) : seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}

// MARK: - Card

enum SavePhase: Equatable {
    case working
    case saved(String)
    /// A headline and, for a book that was refused (locked, or a loan ticket rather than
    /// a book), the fuller explanation — too long to fit as the headline itself.
    case failed(String, detail: String? = nil)

    var symbol: String {
        switch self {
        case .working: return "text.viewfinder"
        case .saved: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        }
    }

    var headline: String {
        switch self {
        case .working: return String(localized: "Saving…")
        case .saved: return String(localized: "Saved to Evening Reader")
        case .failed(let message, _): return message
        }
    }

    var detail: String? {
        switch self {
        case .saved(let title): return title
        case .working: return nil
        case .failed(_, let detail): return detail ?? String(localized: "Try sharing the page itself.")
        }
    }

    /// The headline and what follows it, as one thing for VoiceOver to say.
    var spoken: String {
        [headline, detail].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct SaveCard: View {
    let phase: SavePhase
    let palette: AmberPalette

    var body: some View {
        SaveCardFace(phase: phase, palette: palette)
            // Past the largest sizes the card would outgrow the share sheet it sits in.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

private struct SaveCardFace: View {
    let phase: SavePhase
    let palette: AmberPalette

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The card's sizes, grown with the reader's text size from what they are at the
    /// default: the headline as body text, the detail as a caption.
    @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var headlineSize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var detailSize: CGFloat = 12

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: phase.symbol)
                .font(.system(size: symbolSize, weight: .light))
                .foregroundStyle(palette.color(0.10))
                .accessibilityHidden(true)
            Text(phase.headline)
                .font(.system(size: headlineSize, weight: .medium, design: .serif))
                .foregroundStyle(palette.color(0.02))
                .multilineTextAlignment(.center)
            if let detail = phase.detail {
                Text(detail)
                    .font(.system(size: detailSize))
                    .foregroundStyle(palette.color(0.34))
                    .multilineTextAlignment(.center)
                    // More lines when the type is large, so a long explanation still fits.
                    .lineLimit(typeSize.isAccessibilitySize ? 12 : 5)
            }
        }
        // One card, one thing said: "Saved to Evening Reader, the article's title".
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 30)
        .padding(.vertical, 28)
        .frame(minWidth: 280, maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(palette.color(0.88))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(palette.color(0.62), lineWidth: 1)
                )
                .shadow(color: palette.color(0.95, opacity: 0.5), radius: 30)
        )
        .padding(24)
    }
}
