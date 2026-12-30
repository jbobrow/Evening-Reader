import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// "Save to Evening Reader" in the share sheet — the supported way to get a page out of
/// Safari (including one opened from the Reading List) and into the library.
///
/// From Safari the page is saved as the reader has it open. Safari runs the extension's
/// script in the page first (`Capture/capture.js`), which reads the article out of it
/// with the app's own extraction scripts — so a page behind a sign-in is saved with
/// what the reader could see, where the app, fetching the address later and signed in
/// to nothing, would be given the wall. The article is stored here and now, pictures
/// and all, and the app only has to carry it into the library. When the article can't
/// be read out of the page, or not in the time there is, its address is saved instead.
///
/// From anywhere else there is only an address, and it is queued for the app to fetch
/// when it next opens, as it always has been.
final class ShareViewController: UIViewController {

    private var phase: SavePhase = .working() {
        didSet {
            host?.rootView = SaveCard(phase: phase, palette: palette)
            // The card changes under VoiceOver's finger without it moving, so the
            // outcome is said aloud. The steps on the way to it are not: they would
            // talk over one another, and over the outcome.
            if UIAccessibility.isVoiceOverRunning, !phase.isWorking {
                UIAccessibility.post(notification: .announcement, argument: phase.spoken)
            }
        }
    }

    /// Moves the card on while the save is under way: the step it has reached, and how
    /// far along the whole save that is. Only ever forwards, and never once the outcome
    /// is up — word of a picture can arrive after the card has said Saved.
    private func advance(to fraction: Double, _ step: String? = nil, over seconds: Double = 0.25) {
        guard case .working(let current, let reached, _) = phase,
              fraction >= (reached ?? 0) else { return }
        phase = .working(step: step ?? current, progress: fraction, over: seconds)
    }

    /// How the line on the card is shared out between the steps of saving a page from
    /// Safari. Reading the page is Safari's to do, and says nothing of how far it has
    /// got, so the line is drawn out across its share over about as long as a page
    /// takes; the pictures are counted.
    private enum Mark {
        static let reading = 0.4
        static let read = 0.45
        static let pictures = 0.95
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
        /// With the article read out of it, when it came from Safari and there was one
        /// to read.
        case link(URL, title: String?, page: CapturedPage?)
        case book(URL)   // a temporary file URL; read before this run ends
        /// A PDF as a file: the same kind of temporary URL, what the file was called,
        /// and the address it came from when the app sharing it gave that too.
        /// `page` is where it was open, when it was open in Safari: what is saved
        /// instead if the file itself can't be.
        case pdf(URL, name: String?, source: URL?, page: URL? = nil)
    }

    private func save() async {
        // Safari is about to run the script in the page; nothing comes back until it has.
        if comesFromSafari {
            advance(to: Mark.reading, String(localized: "Reading the page…"), over: 4)
        }
        guard let shared = await resolveShared() else {
            if comesFromSafari {
                phase = .failed(String(localized: "This page isn't responding."),
                                detail: String(localized: "Reload it in Safari, then share it again."))
                finish(after: 2.5)
            } else {
                phase = .failed(String(localized: "Nothing to save from here."))
                finish(after: 1.5)
            }
            return
        }

        switch shared {
        case .link(let url, let title, let page):
            await saveLink(url, title: title, page: page)
        case .book(let fileURL):
            await saveBook(fileURL)
        case .pdf(let fileURL, let name, let source, let page):
            await savePDF(fileURL, name: name, source: source, page: page)
        }
    }

    /// A PDF needs no unpacking, so all that is left for the app is its note. The file
    /// is checked here — that it opens, and without a password — and copied on disk.
    private func savePDF(_ fileURL: URL, name: String?, source: URL?, page: URL?) async {
        switch PDFFile.article(for: fileURL, name: name, source: source) {
        case .success(let article):
            let store = ArticleStore.shared
            // Shared before and still waiting in the app group: `append` keeps that one,
            // so the file goes into its folder rather than a second one's.
            let kept = store.append(article).first { $0.url == article.url } ?? article
            guard store.adoptDocument(from: fileURL, for: kept) else {
                if let page {
                    store.delete(kept)
                    await saveLink(page, title: nil, page: nil)
                    return
                }
                phase = .failed(String(localized: "Couldn't save that PDF."))
                finish(after: 1.6)
                return
            }
            phase = .saved(kept.title)
            finish(after: 1.1)
        // Damaged on its way out of Safari, perhaps, and whole where it came from. One
        // that is locked is locked there too, and is refused as it always was.
        case .failure(.unreadable) where page != nil:
            if let page { await saveLink(page, title: nil, page: nil) }
        case .failure(let problem):
            phase = .failed(problem.title, detail: problem.detail)
            finish(after: 3.2)
        }
    }

    /// How long the card waits on an article's pictures before leaving the rest of the
    /// save to the app. The text is safe before the first of them is asked for.
    private static let patience: UInt64 = 10_000_000_000

    private func saveLink(_ url: URL, title: String?, page: CapturedPage?) async {
        var article = SavedArticle(url: url, title: title ?? "")
        if article.title.isEmpty {
            article.title = url.host?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString
        }
        article.siteName = url.host?.replacingOccurrences(of: "www.", with: "")
        article.state = .pending
        page?.describe(&article)

        let store = ArticleStore.shared
        // Shared before and still waiting in the app group: `append` keeps that one.
        let kept = store.append(article).first { $0.url == url } ?? article

        // Only an address, or an article already stored: queued, or brought back to the
        // top, and the app does the rest.
        guard let page, kept.state != .ready else {
            phase = .saved(article.title)
            finish(after: 1.1)
            return
        }

        // The page first, beside the article, where it survives this extension being
        // stopped: whatever happens after this line, the article is stored from what
        // the reader saw, here or by the app.
        var waiting = kept
        page.describe(&waiting)
        store.save(waiting)
        store.writeCapture(page, for: waiting)
        await store.flush()

        // Then the article itself, as the app would store it. The pictures are the slow
        // part, on a slow connection; past a point the card stops waiting for them, and
        // the app finishes from the page kept above.
        advance(to: Mark.read)
        let storing = Task {
            await page.fill(waiting, in: store) { [weak self] done, total in
                guard total > 0 else { return }
                Task { @MainActor in
                    self?.advance(to: Mark.read + (Mark.pictures - Mark.read) * Double(done) / Double(total),
                                  String(localized: "Saving pictures, \(done) of \(total)"))
                }
            }
        }
        let limit = Task {
            try? await Task.sleep(nanoseconds: Self.patience)
            storing.cancel()
        }
        let stored = await storing.value
        limit.cancel()

        phase = .saved(stored?.title ?? article.title)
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

    /// Whether this is a page from Safari, which answers with what its script read
    /// rather than with an address or a file.
    private var comesFromSafari: Bool {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        return items.contains { item in
            (item.attachments ?? []).contains {
                $0.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier)
            }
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
            // Safari's answer from the script it ran in the page: the article, read
            // while the reader has it open. The address is Safari's own when it gives
            // one, as it always has been, so the same page is the same article however
            // it was saved.
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier),
                   let answer = await Self.scriptAnswer(provider) {
                    // A PDF open in Safari: the file, fetched by the script where the
                    // reader's sign-in applies, and saved the way Safari's own copy of
                    // it was before there was a script.
                    if let fileURL = Self.pdfFile(answer) {
                        return .pdf(fileURL, name: fileURL.lastPathComponent, source: nil,
                                    page: Self.webAddress(answer["url"]))
                    }
                    let page = CapturedPage(scriptAnswer: answer["capture"])
                    let named = (answer["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if let url = await Self.webAddress(in: item) ?? Self.webAddress(answer["url"]) {
                        return .link(url, title: sharedTitle ?? named, page: page)
                    }
                }
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                   url.scheme?.hasPrefix("http") == true {
                    return .link(url, title: sharedTitle, page: nil)
                }
            }
            // Safari sometimes hands over the page as text; find a link inside it.
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
                   let url = Self.firstLink(in: text) {
                    return .link(url, title: sharedTitle, page: nil)
                }
            }
        }
        return nil
    }

    /// What `Capture.js` answered with, out of the property list Safari wraps it in.
    ///
    /// Safari gives the script about two seconds and then answers for it, with nothing.
    /// A long page takes longer to read than that, so the script answers in time with
    /// the page's address and goes on reading, and is asked again — each asking has
    /// Safari run it again — until it has the article to give. If it never does, the
    /// address is what comes back from here, and it is saved as a link from any other
    /// app is, for the app to fetch.
    ///
    /// Nil only when the page never answered at all, which is a page that has locked up.
    private static func scriptAnswer(_ provider: NSItemProvider) async -> [String: Any]? {
        // Longer than the script gives itself to fetch a PDF, the slowest thing it does.
        let deadline = Date.now.addingTimeInterval(24)
        var address: [String: Any]?
        var silences = 0
        while Date.now < deadline, silences < 4 {
            let asked = Date.now
            let item = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier)
            let answer = (item as? [String: Any])?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
            if let answer {
                guard let waiting = answer["waiting"] as? NSNumber else { return answer }
                // The same answer over again: nothing is being run, and nothing will
                // come of asking.
                if waiting == address?["waiting"] as? NSNumber { break }
                address = answer
                silences = 0
            } else {
                silences += 1
            }
            // Never asked in a tight loop, should an answer ever come straight back.
            if Date.now.timeIntervalSince(asked) < 0.5 {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        return address
    }

    /// The PDF the script fetched, written out as a file under the name its address
    /// gives it. Nil when the script answered with no PDF, or with something that is
    /// not one — a sign-in page served in a PDF's place.
    private static func pdfFile(_ answer: [String: Any]) -> URL? {
        guard let text = answer["pdf"] as? String,
              let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
              data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else { return nil }
        var name = webAddress(answer["url"])?.lastPathComponent ?? ""
        if name.isEmpty || name == "/" { name = "PDF" }
        if !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private static func webAddress(_ text: Any?) -> URL? {
        guard let text = text as? String, let url = URL(string: text),
              url.scheme?.hasPrefix("http") == true else { return nil }
        return url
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
    /// On the way. For a page from Safari, which is saved in steps that can take a
    /// moment each, with the step it has reached and how far along the save is, from
    /// nothing to one; `over` is how long the line takes to get there.
    case working(step: String? = nil, progress: Double? = nil, over: Double = 0.25)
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

    var isWorking: Bool {
        if case .working = self { return true }
        return false
    }

    var detail: String? {
        switch self {
        case .saved(let title): return title
        case .working(let step, _, _): return step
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
                    // The count of pictures goes by without the words shifting about.
                    .monospacedDigit()
                    // More lines when the type is large, so a long explanation still fits.
                    .lineLimit(typeSize.isAccessibilitySize ? 12 : 5)
            }
            if case .working(_, let progress?, let seconds) = phase {
                ProgressLine(fraction: progress, seconds: seconds, palette: palette)
                    .padding(.top, 2)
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

/// How far the save has got, as a line of the card's own ink filling a track of its
/// edge colour. It is drawn towards each new mark rather than set on it, so a save that
/// is over in a second is still seen to have gone from one end to the other.
private struct ProgressLine: View {
    let fraction: Double
    let seconds: Double
    let palette: AmberPalette

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(palette.color(0.62))
            .frame(width: 180, height: 3)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(palette.color(0.10))
                    .frame(width: 180 * min(max(shown, 0), 1), height: 3)
            }
            // The step beside it says the same thing in words.
            .accessibilityHidden(true)
            .onAppear { move(to: fraction) }
            .onChange(of: fraction) { _, mark in move(to: mark) }
    }

    private func move(to mark: Double) {
        // A line sliding for four seconds is motion for its own sake to a reader who
        // has asked for less of it; it steps instead.
        withAnimation(reduceMotion ? nil : .easeOut(duration: seconds)) { shown = mark }
    }
}
