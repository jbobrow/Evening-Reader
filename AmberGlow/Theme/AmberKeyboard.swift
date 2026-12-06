import SwiftUI
import UIKit

/// The keys the panel's own keyboard can send.
enum AmberKey: Hashable {
    case char(String)
    /// A key that joins with what stands before the caret: a jamo into its syllable, a
    /// Telex key onto its word. The rule names how — see `AmberComposer`.
    case composed(String, rule: String)
    /// Backspace taking the last piece of a letter rather than the whole of it.
    case uncompose(rule: String)
    case shift
    case backspace
    case plane(AmberKeyboard.Plane)
    case space
    case dotCom
    case go
    case hide
    /// Editing actions. These live on the keyboard because the system edit callout is
    /// suppressed in the app's own fields — it is presented in its own window in system
    /// chrome and cannot be given a colour.
    case selectAll
    case cut
    case copy
    /// Carries the text: the key is the system's own paste control (see
    /// `AmberPasteControl`), which hands the clipboard over itself rather than
    /// reporting a tap — that is what lets it be read without the system asking first.
    case paste(String)
    /// Hand this field to the system keyboard, whose bar is where Password AutoFill
    /// lives. Offered on web fields only.
    case autofill
    /// Words heard by the board's mic, settled and ready to type in — see
    /// `AmberDictation.insert`, which also spaces them off from the word before.
    case dictation(String)
}

/// A keyboard drawn by the app, on the app's ramp.
///
/// The system keyboard is rendered by another process and composited by the window
/// server, so no filter the app can apply will ever reach it — it stays stubbornly grey
/// and blue above an amber panel. A `UITextField` will however accept any view as its
/// `inputView`, which is a far smaller thing than a keyboard extension: no install, no
/// "Allow Full Access", no system-wide switch, and it only appears for this app's fields.
struct AmberKeyboard: View {
    enum Plane: Hashable { case letters, numbers, symbols }

    var palette: AmberPalette
    var showsTexture: Bool
    var showsDotCom: Bool
    var goLabel: String
    /// Whether to offer the way to the system keyboard for AutoFill. The app's own fields
    /// have nothing to fill; a login form on a web page does.
    var showsAutofill: Bool = false
    /// Width of the board, handed down from UIKit. The keyboard is a field's `inputView`,
    /// so it is not in the app's view tree and has no size class to read — and measuring
    /// itself from the inside feeds a layout change back into the layout being computed,
    /// which is enough to stop the input view being presented at all.
    var boardWidth: CGFloat
    var onKey: (AmberKey) -> Void

    @State private var plane: Plane = .letters
    @State private var shifted = false
    @State private var capsLocked = false
    /// The character the last key with accents typed, as it was typed — capital or not —
    /// so a hold on it offers its accents in the same case. Shift has let go by then.
    @State private var lastTyped: String?
    @State private var accents: AccentPopup?
    /// Chinese typed by its sounds, in Zhuyin — see `ZhuyinComposer`. It is one of the
    /// board's languages, reached by the globe like any other; what sets it apart is
    /// that its keys spell into the strip, and a word is chosen from there.
    @StateObject private var zhuyin = ZhuyinComposer()
    /// Japanese, typed in romaji and chosen from the strip the same way.
    @StateObject private var kana = KanaComposer()
    @ObservedObject private var wordLists = KeyboardWordLists.shared
    /// Whether the strip's candidates have been opened out over the keys.
    @State private var candidatesOpen = false
    /// The letter under the finger, drawn large above it. Kept apart from the board's
    /// own state so that a key going down redraws the one balloon and not forty keys.
    @StateObject private var preview = KeyPreview()
    /// The list of languages a hold on the globe opens.
    @State private var languages: LanguagePopup?
    @StateObject private var dictation = AmberDictation()
    /// The languages on offer, and the one the board is in — which every field's board
    /// shares, and which is still the one it is in tomorrow.
    @State private var layouts = AmberKeyboardLayout.enabled()
    @AppStorage("keyboardLanguage") private var language = ""

    private var layout: AmberKeyboardLayout {
        layouts.first { $0.id == language } ?? layouts.first ?? .english
    }

    /// How many pieces have been typed into the letter at the caret, which is how many
    /// backspace will take one at a time before it goes back to taking letters whole.
    @State private var pieces = 0

    /// How the layout's keys join up, if they do. An address is not Vietnamese, and
    /// Telex would put marks on it; Korean has no other way to be typed at all.
    private var composeRule: String? {
        guard let rule = layout.compose else { return nil }
        return rule == "telex" && showsDotCom ? nil : rule
    }

    private var usesZhuyin: Bool { composeRule == "zhuyin" }
    private var usesRomaji: Bool { composeRule == "romaji" }

    /// Whichever of the two the board is in. Out of both, it is one that is idle.
    private var composer: any CandidateComposing { usesRomaji ? kana : zhuyin }

    /// What the rows of keys and the bottom row stand in, below the strip — which the
    /// candidates take over when they are opened out.
    private static let keysHeight: CGFloat = 4 * keyHeight + 3 * 7

    /// A letter key.
    private func type(_ letter: String) {
        if usesZhuyin, plane == .letters {
            typeZhuyin(letter)
        } else if usesRomaji, let key = romajiKey(letter) {
            typeZhuyin(String(key))
        } else if let rule = composeRule, plane == .letters {
            pieces += 1
            send(.composed(letter, rule: rule))
        } else {
            send(.char(letter))
        }
    }

    /// The board's own coordinate space, which the keys report their holds in and the
    /// accent popup is laid out in.
    static let space = "amberBoard"

    private var amber: AmberPalette { palette }

    /// The language the mic listens for. Where the board has several, the one it is in:
    /// a reader on the French keys is about to speak French. Where it has one, that says
    /// nothing — English is also what the board falls back to — so the system's.
    private var spokenLanguage: String? { layouts.count > 1 ? layout.id : nil }

    // MARK: - Metrics

    /// Width available to a row of keys, once the board's own padding is taken off.
    private var rowWidth: CGFloat { max(0, boardWidth - 12) }

    /// What one letter key comes out at: the layout's longest row — ten keys, in English —
    /// and the gaps between them, filling the width.
    private var keyWidth: CGFloat {
        let columns = CGFloat(layout.columns)
        return max(0, (rowWidth - (columns - 1) * gap) / columns)
    }

    private let gap: CGFloat = 6

    /// How tall the board stands, from the hairline at its top to the foot of the bottom
    /// row: the edit strip, four rows of keys, the gaps between them and the padding
    /// around them. The container is sized to this, so no slack is left to be shared out
    /// above and below the keys.
    static let height: CGFloat = 8 + 31 + 4 * keyHeight + 4 * 7 + 6
    static let keyHeight: CGFloat = 46

    /// A fourth row of letters does not make the board taller — the field above it
    /// would lose a row of its own — so the keys give up a little height each instead,
    /// and the five rows stand where four did.
    private var isTall: Bool { plane == .letters && layout.letters.count > 3 }
    private var rowHeight: CGFloat { isTall ? 36.4 : Self.keyHeight }
    private var rowGap: CGFloat { isTall ? 6 : 7 }

    /// Shift and backspace take whatever is left of the third row once its letters — seven,
    /// in English — have kept the width the top row gave them, so a key is the same size
    /// wherever it sits. On a wide panel that would leave two enormous slabs, so they stop
    /// at 74.
    private var modifierWidth: CGFloat {
        // The numbers and symbols are the same rows in every language.
        guard plane == .letters else { return footModifierWidth }
        guard keyWidth > 0 else { return 74 }
        let letters = CGFloat(layout.letters[layout.letters.count - 1].count)
        // Twelve keys across leaves the last row's letters little enough as it is.
        let least: CGFloat = layout.columns >= 12 ? 32 : 38
        return max(least, min(74, (rowWidth - (letters + 1) * gap - letters * keyWidth) / 2))
    }

    /// The bottom row is the same in every language — the globe is pressed again and
    /// again to go round them, and must not move from under the finger. So its keys are
    /// sized as the English board's are, whatever the letters above are doing.
    private var footKeyWidth: CGFloat { max(0, (rowWidth - 9 * gap) / 10) }

    private var footModifierWidth: CGFloat {
        guard footKeyWidth > 0 else { return 74 }
        return max(38, min(74, (rowWidth - 8 * gap - 7 * footKeyWidth) / 2))
    }

    /// Backspace alone on the third row, where the script has no Shift, takes what Shift
    /// would have had as well — up to the same limit.
    private var backspaceWidth: CGFloat {
        guard plane == .letters, !layout.hasShift, keyWidth > 0 else { return modifierWidth }
        let letters = CGFloat(layout.letters[layout.letters.count - 1].count)
        return max(38, min(74, rowWidth - letters * gap - letters * keyWidth))
    }

    /// True where the bottom row's fixed keys would not leave the space bar room to be
    /// a space bar — every phone in portrait.
    private var isNarrow: Bool { boardWidth > 0 && boardWidth < 500 }

    // MARK: - Layout

    private var rows: [[String]] {
        switch plane {
        case .letters:
            return layout.letters
        case .numbers where usesRomaji:
            // Japanese has its own full-width marks, and the yen where the dollar was.
            return [["1","2","3","4","5","6","7","8","9","0"],
                    ["-","/","：","；","（","）","¥","@","「","」"],
                    ["。","、","？","！","・"]]
        case .symbols where usesRomaji:
            return [["【","】","｛","｝","#","%","^","*","+","="],
                    ["_","—","\\","｜","〜","《","》","〈","〉","$"],
                    ["…","『","』","＆","々"]]
        case .numbers where usesZhuyin:
            // Chinese is punctuated full width, the way the system's Zhuyin board does.
            return [["1","2","3","4","5","6","7","8","9","0"],
                    ["-","/","：","；","（","）","$","@","「","」"],
                    ["。","，","、","？","！"]]
        case .symbols where usesZhuyin:
            return [["【","】","｛","｝","#","%","^","*","+","="],
                    ["_","—","\\","｜","～","《","》","〈","〉","·"],
                    ["…","『","』","‧","＆"]]
        case .numbers:
            return [["1","2","3","4","5","6","7","8","9","0"],
                    ["-","/",":",";","(",")","$","&","@","\""],
                    layout.marks ?? Self.footMarks]
        case .symbols:
            return [["[","]","{","}","#","%","^","*","+","="],
                    ["_","\\","|","~","<",">","€","£","¥","•"],
                    layout.marks ?? Self.footMarks]
        }
    }

    private static let footMarks = [".", ",", "?", "!", "'"]

    /// How far a row of letters is set in from both edges. A row a key short of the
    /// longest is set in as a typewriter's is; one shorter still is centred, its keys the
    /// width the longest row gave them. The third row is flanked, not set in.
    private func inset(of row: [String], at index: Int) -> CGFloat {
        guard plane == .letters, index < layout.letters.count - 1 else { return 0 }
        let short = layout.columns - row.count
        guard short > 1 else { return short == 1 ? 22 : 0 }
        // A row three or more short has room to spare, and the scripts that have such
        // rows have the widest letters — a Tamil vowel sign is drawn beside the dotted
        // circle it would sit by — so its keys take some of the room.
        let count = CGFloat(row.count)
        let width = short > 2 ? min(keyWidth * 1.4, (rowWidth - (count - 1) * gap) / count) : keyWidth
        return max(0, (rowWidth - count * width - (count - 1) * gap) / 2)
    }

    var body: some View {
        VStack(spacing: rowGap) {
            editStrip
            if candidatesOpen && !composer.candidates.isEmpty {
                candidateGrid
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: gap) {
                        if index == rows.count - 1 { leadingRowKey }
                        ForEach(row, id: \.self) { key in
                            AmberKeyCap(label: display(key), palette: amber,
                                        hold: hold(for: key)) {
                                lastTyped = display(key)
                                type(display(key))
                                if shifted && !capsLocked { shifted = false }
                            }
                            // A hold is no way in to the accents with VoiceOver; they are the
                            // key's actions instead, and type the accented letter outright.
                            .accents(alternates(for: display(key))) { accent in
                                lastTyped = accent
                                send(.char(accent))
                                if shifted && !capsLocked { shifted = false }
                            }
                        }
                        if index == rows.count - 1 { backspaceKey }
                    }
                    .padding(.horizontal, inset(of: row, at: index))
                }
                bottomRow
            }
        }
        .environment(\.amberKeyHeight, rowHeight)
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            if let accents {
                AccentPopupView(popup: accents, palette: amber)
                    .offset(x: accents.frame.minX, y: accents.frame.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            KeyPreviewBalloon(preview: preview, palette: amber, boardWidth: boardWidth)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .environment(\.amberKeyPreview, preview)
        .overlay(alignment: .topLeading) {
            if let languages {
                LanguagePopupView(popup: languages, palette: amber)
                    .offset(x: languages.frame.minX, y: languages.frame.minY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: Self.space)
        // Put away with the mic still open: there is no field left to type into.
        // The same goes for Chinese still being composed, which has nowhere left to go.
        .onDisappear {
            dictation.cancel()
            zhuyin.reset()
            kana.reset()
            candidatesOpen = false
        }
        .onChange(of: composer.isComposing) { _, composing in
            if !composing { candidatesOpen = false }
        }
        // A keyboard added in Settings is on the board by the time the reader is back.
        .onAppear { layouts = AmberKeyboardLayout.enabled() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            layouts = AmberKeyboardLayout.enabled()
        }
        .background {
            ZStack {
                amber.color(0.80)
                if showsTexture { PixelGrid(opacity: 0.05) }
                // A hairline where the keyboard meets the page, so it reads as a
                // separate plane without introducing a second background colour.
                VStack { amber.color(0.60, opacity: 0.5).frame(height: 1); Spacer() }
            }
            .ignoresSafeArea()
        }
    }

    /// Every key goes out through here. A key pressed while the mic is open types what
    /// has been heard first, so the words land before the key and not after it.
    private func send(_ key: AmberKey) {
        switch key {
        case .shift, .plane: break
        default:
            dictation.commitNow()
            // Any key that is not part of the Chinese being composed settles it first,
            // as the likeliest sentence, so it lands before the key does.
            commitComposition()
        }
        switch key {
        case .composed, .uncompose, .shift, .plane: break
        default: pieces = 0
        }
        onKey(key)
    }

    private func commitComposition() {
        guard composer.isComposing, let text = composer.commitAll() else { return }
        candidatesOpen = false
        if !text.isEmpty { onKey(.char(text)) }
    }

    /// What the strip says while the layout's word list is not on the device yet, in
    /// place of the edit keys: there is nothing to choose from until it is.
    private var wordListNote: String? {
        guard let name = layout.wordList else { return nil }
        switch wordLists.state(of: name) {
        case .ready: return nil
        case .downloading(let fraction) where fraction > 0:
            return String(localized: "Downloading \(layout.name)… \(Int(fraction * 100))%")
        case .absent, .waiting, .downloading:
            return String(localized: "Downloading \(layout.name)…")
        case .failed:
            return String(localized: "\(layout.name) couldn't be downloaded. Tap to try again.")
        }
    }

    /// What a key is to the Japanese composer, if anything: the small letters spell
    /// kana, and so does the hyphen once a word is under way, as its long mark. A
    /// capital is a Latin letter and goes in as one.
    private func romajiKey(_ letter: String) -> Character? {
        guard letter.count == 1, let key = letter.first else { return nil }
        if plane == .letters, key.isLowercase, key.isASCII { return key }
        if key == "-", kana.isComposing { return key }
        return nil
    }

    /// A key that spells into the strip — Zhuyin's, or a letter of romaji.
    private func typeZhuyin(_ symbol: String) {
        guard wordListNote == nil else { return }
        dictation.commitNow()
        guard let character = symbol.first else { return }
        if let settled = composer.type(character) { onKey(.char(settled)) }
    }

    private func take(_ candidate: ZhuyinComposer.Candidate) {
        onKey(.char(composer.choose(candidate)))
    }

    private func pressSpace() {
        if composer.isComposing {
            if let text = composer.space(), !text.isEmpty { onKey(.char(text)) }
            return
        }
        send(.space)
    }

    private func pressGo() {
        // Return settles what is being composed; a second one is the field's own.
        if composer.isComposing { commitComposition(); return }
        send(.go)
    }

    /// Where Select All / Cut / Copy / Paste live, in place of the grey shortcuts bar —
    /// and where the mic is, which turns the strip into what it is hearing.
    private var editStrip: some View {
        Group {
            if dictation.isActive {
                listeningStrip
            } else if composer.isComposing {
                compositionStrip
            } else if let note = wordListNote {
                Button {
                    if let name = layout.wordList { wordLists.want(name) }
                } label: {
                    Text(note)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(amber.inkMuted)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if case .refused(let reason) = dictation.state {
                Text(reason)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(amber.inkMuted)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
            } else {
                HStack(spacing: gap) {
                    stripKey(String(localized: "Select All"), .selectAll)
                    stripKey(String(localized: "Cut"), .cut)
                    stripKey(String(localized: "Copy"), .copy)
                    pasteKey
                    if showsAutofill {
                        stripKey(String(localized: "AutoFill"), symbol: "key.fill", .autofill)
                    }
                    if AmberDictation.isOffered(in: spokenLanguage) {
                        micKey
                    }
                }
            }
        }
        .padding(.bottom, 1)
    }

    private var micKey: some View {
        Button {
            dictation.start(in: spokenLanguage) { send(.dictation($0)) }
        } label: {
            Image(systemName: "mic")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(amber.ink)
                .frame(width: 44, height: 30)
                .background { stripKeyFace }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dictate")
    }

    /// The strip while the mic is open: what has been heard so far, newest words kept in
    /// view, and the way to stop. Stopping types it in.
    private var listeningStrip: some View {
        HStack(spacing: gap) {
            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(amber.color(0.92))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(amber.color(0.30)))
                    .symbolEffect(.pulse, isActive: dictation.state == .listening)
                Text(dictation.transcript.isEmpty
                     ? (dictation.state == .starting ? String(localized: "Starting…") : String(localized: "Listening…"))
                     : dictation.transcript)
                    .font(.system(size: 13.5, weight: dictation.transcript.isEmpty ? .medium : .regular))
                    .foregroundStyle(dictation.transcript.isEmpty ? amber.inkMuted : amber.ink)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 2)
            .padding(.trailing, 8)
            .frame(height: 30)
            .background { stripKeyFace }

            Button { dictation.stop() } label: {
                Text("Done")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(amber.color(0.92))
                    .frame(width: 64, height: 30)
                    .background {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(amber.color(0.30))
                    }
            }
            .buttonStyle(.plain)
            .disabled(dictation.state == .finishing)
            .opacity(dictation.state == .finishing ? 0.6 : 1)
        }
    }

    private func stripKey(_ label: String, symbol: String? = nil, _ key: AmberKey) -> some View {
        Button { send(key) } label: {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(amber.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background { stripKeyFace }
        }
        .buttonStyle(.plain)
    }

    /// The Paste key is the system's control in the app's clothes: it is the one way to
    /// take the clipboard without the system putting up its own grey question first.
    private var pasteKey: some View {
        AmberPasteControl(palette: amber, fill: 0.86, fontSize: 12.5, cornerStyle: .medium) {
            send(.paste($0))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background { stripKeyFace }
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(amber.color(0.66, opacity: 0.4), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var stripKeyFace: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(amber.color(0.86))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(amber.color(0.66, opacity: 0.4), lineWidth: 1)
            }
    }

    @ViewBuilder
    private var leadingRowKey: some View {
        if plane == .letters && !layout.hasShift {
            // One case, so nothing for Shift to do: the row is letters and backspace.
            EmptyView()
        } else if plane == .letters {
            AmberKeyCap(symbol: capsLocked ? "capslock.fill" : (shifted ? "shift.fill" : "shift"),
                        palette: amber, kind: .modifier, width: modifierWidth,
                        isActive: shifted || capsLocked) {
                if capsLocked { capsLocked = false; shifted = false }
                else if shifted { capsLocked = true }
                else { shifted = true }
                send(.shift)
            }
            .spoken(String(localized: "Shift"),
                    value: capsLocked ? String(localized: "Caps lock") : (shifted ? String(localized: "On") : nil))
        } else {
            AmberKeyCap(label: plane == .numbers ? "#+=" : "123",
                        palette: amber, kind: .modifier, width: modifierWidth) {
                plane = plane == .numbers ? .symbols : .numbers
                send(.plane(plane))
            }
            .spoken(plane == .numbers ? String(localized: "More symbols") : String(localized: "Numbers"))
        }
    }

    private var backspaceKey: some View {
        AmberKeyCap(symbol: "delete.left", palette: amber, kind: .modifier,
                    width: backspaceWidth, repeats: true) {
            // Chinese being spelt loses its last key; nothing has reached the field yet.
            if composer.isComposing {
                composer.backspace()
            // A syllable just typed comes apart the way it went together.
            } else if pieces > 0, composeRule == "hangul" {
                pieces -= 1
                send(.uncompose(rule: "hangul"))
            } else {
                send(.backspace)
            }
        }
            .spoken(String(localized: "Delete"))
    }

    private var bottomRow: some View {
        // On a phone the fixed keys add up to more than the row has, and the space bar is
        // what gets squeezed out. The keys that stay step down, and the one that puts the
        // keyboard away goes entirely: on a phone it is the least earned key on the board,
        // since the Go key already finishes the field and a tap outside already dismisses
        // it. What it leaves behind goes to the space bar.
        HStack(spacing: gap) {
            AmberKeyCap(label: plane == .letters ? "123" : (usesZhuyin ? "ㄅㄆㄇ" : "ABC"),
                        palette: amber, kind: .modifier, width: footModifierWidth) {
                plane = plane == .letters ? .numbers : .letters
                send(.plane(plane))
            }
            .spoken(plane == .letters ? String(localized: "Numbers") : String(localized: "Letters"))
            // Only where there is somewhere to go: with one language, no key.
            if layouts.count > 1 {
                // A tap goes on to the next language; a hold lists them all, to be slid
                // to. So the tap waits for the finger to lift — it may be a hold yet.
                AmberKeyCap(symbol: "globe", palette: amber, kind: .modifier,
                            width: isNarrow ? footKeyWidth : 52,
                            hold: languageHold, actsOnRelease: true) {
                    let index = layouts.firstIndex { $0.id == layout.id } ?? 0
                    choose(layouts[(index + 1) % layouts.count])
                }
                .spoken(String(localized: "Next keyboard"), value: layout.name)
                // With VoiceOver the list is the key's actions, one to a language.
                .accents(layouts.map(\.name)) { name in
                    if let chosen = layouts.first(where: { $0.name == name }) { choose(chosen) }
                }
            }
            if showsDotCom {
                AmberKeyCap(label: ".", palette: amber, kind: .modifier,
                            width: isNarrow ? footKeyWidth : 52) {
                    send(.char("."))
                }
            }
            // With more than one language the space bar says which the board is in.
            AmberKeyCap(label: layouts.count > 1 ? layout.name : String(localized: "space"),
                        palette: amber, kind: .space) { pressSpace() }
                .spoken(String(localized: "space"))
            if showsDotCom {
                AmberKeyCap(label: ".com", palette: amber, kind: .modifier,
                            width: isNarrow ? 62 : 74) {
                    send(.dotCom)
                }
            }
            AmberKeyCap(label: composer.isComposing ? String(localized: "Confirm") : goLabel,
                        palette: amber, kind: .go,
                        width: isNarrow ? 72 : 92) { pressGo() }
            if !isNarrow {
                AmberKeyCap(symbol: "keyboard.chevron.compact.down",
                            palette: amber, kind: .modifier, width: 60) { send(.hide) }
                    .spoken(String(localized: "Hide keyboard"))
            }
        }
    }

    // MARK: - Zhuyin

    /// The strip while Chinese is being composed: the likeliest sentence first, with the
    /// syllable still being spelt after it, then the other ways to write the leading
    /// syllables. Tapping one types it in.
    private var compositionStrip: some View {
        HStack(spacing: gap) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        if composer.candidates.isEmpty {
                            compositionCell(text: "", trailing: composer.trailing)
                                .id(0)
                        }
                        ForEach(Array(composer.candidates.prefix(60).enumerated()),
                                id: \.offset) { index, candidate in
                            Button { take(candidate) } label: {
                                if index == 0 {
                                    compositionCell(text: candidate.value,
                                                    trailing: composer.trailing)
                                } else {
                                    Text(candidate.value)
                                        .font(.system(size: 18))
                                        .foregroundStyle(amber.inkStrong)
                                        .padding(.horizontal, 10)
                                        .frame(minWidth: 36)
                                        .frame(height: 30)
                                        .contentShape(Rectangle())
                                }
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                }
                .onChange(of: composer.candidates) { _, _ in
                    proxy.scrollTo(0, anchor: .leading)
                }
            }
            if composer.candidates.count > 1 {
                Button { candidatesOpen.toggle() } label: {
                    Image(systemName: candidatesOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(amber.ink)
                        .frame(width: 40, height: 30)
                        .background { stripKeyFace }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(candidatesOpen ? Text("Fewer Candidates")
                                                   : Text("More Candidates"))
            }
        }
    }

    /// The first cell: the sentence as it would be typed in, and after it, fainter, the
    /// syllable that is not a syllable yet.
    private func compositionCell(text: String, trailing: String) -> some View {
        HStack(spacing: 1) {
            Text(text).foregroundStyle(amber.inkStrong)
            if !trailing.isEmpty {
                Text(trailing).foregroundStyle(amber.inkMuted)
            }
        }
        .font(.system(size: 18, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minWidth: 36)
        .frame(height: 30)
        .background { stripKeyFace }
    }

    /// Every candidate, opened out over the keys, for the ones the strip has no room for.
    private var candidateGrid: some View {
        ScrollView(.vertical, showsIndicators: false) {
            FlowRows(spacing: 6) {
                ForEach(Array(composer.candidates.enumerated()), id: \.offset) { index, candidate in
                    Button { take(candidate) } label: {
                        Text(candidate.value)
                            .font(.system(size: 20))
                            .foregroundStyle(index == 0 ? amber.color(0.92) : amber.inkStrong)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 42)
                            .background {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(amber.color(index == 0 ? 0.30 : 0.90))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(amber.color(0.66, opacity: 0.45),
                                                          lineWidth: 1)
                                    }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
        .frame(height: Self.keysHeight)
    }

    private func display(_ key: String) -> String {
        guard plane == .letters, shifted || capsLocked else { return key }
        return layout.shifted(key)
    }

    // MARK: - Languages

    private func choose(_ layout: AmberKeyboardLayout) {
        // Chinese still being composed belongs to the board being left.
        commitComposition()
        shifted = false
        capsLocked = false
        language = layout.id
        plane = .letters
        pieces = 0
    }

    private var languageHold: KeyHold {
        KeyHold(
            begin: { key in openLanguages(over: key) },
            move: { point in
                guard var popup = languages else { return }
                popup.select(at: point)
                if popup.selected != languages?.selected { languages = popup }
            },
            end: {
                defer { languages = nil }
                guard let popup = languages, layouts.indices.contains(popup.selected) else { return }
                choose(layouts[popup.selected])
            }
        )
    }

    /// The list stands on the globe key and has only the board to stand in — the
    /// keyboard's window ends where the board does — so past a handful of languages it
    /// goes to a second column rather than off the top.
    private func openLanguages(over key: CGRect) {
        let inset: CGFloat = 4
        let row: CGFloat = 36
        let rows = max(1, min(layouts.count, Int((key.minY - 6 - inset * 2) / row)))
        let columns = Int((Double(layouts.count) / Double(rows)).rounded(.up))
        let cell = min(168, (boardWidth - 8 - inset * 2) / CGFloat(columns))
        let size = CGSize(width: cell * CGFloat(columns) + inset * 2,
                          height: row * CGFloat(rows) + inset * 2)
        let x = max(4, min(key.minX - inset, boardWidth - 4 - size.width))
        let y = max(2, key.minY - 4 - size.height)
        languages = LanguagePopup(names: layouts.map(\.name),
                                  frame: CGRect(origin: CGPoint(x: x, y: y), size: size),
                                  rows: rows, cell: CGSize(width: cell, height: row), inset: inset,
                                  selected: layouts.firstIndex { $0.id == layout.id } ?? 0)
    }

    // MARK: - Accents

    /// What a hold on a number or a mark offers, after the system keyboard's own. A
    /// letter's accents are its language's, and come with the layout. The key has already
    /// typed its own character by the time the popup is up — keys go on touch down, so
    /// fast typing never comes out of order — and choosing one swaps it.
    private static let marks: [String: [String]] = [
        "0": ["°"],
        "-": ["–", "—", "•"],
        "/": ["\\"],
        "$": ["€", "£", "¥", "¢", "₩", "₹", "₽"],
        "&": ["§"],
        "\"": ["“", "”", "„", "«", "»"],
        "'": ["‘", "’", "‚", "‹", "›"],
        ".": ["…"],
        "?": ["¿"],
        "!": ["¡"],
        "%": ["‰"]
    ]

    private func alternates(for typed: String) -> [String] {
        let lower = layout.lowercased(typed)
        guard let options = layout.accents[lower] ?? Self.marks[lower] else { return [] }
        guard typed != lower else { return options }
        // Capitals, where a letter has one of its own — ß does not.
        return options.compactMap {
            let capital = layout.uppercased($0)
            return capital.count == 1 ? capital : nil
        }
    }

    private func hold(for key: String) -> KeyHold? {
        // Under Shift a key may be another letter altogether, with its own to offer.
        let shown = display(key)
        guard layout.accents[key] != nil || Self.marks[key] != nil
                || layout.accents[shown] != nil || Self.marks[shown] != nil else { return nil }
        return KeyHold(
            begin: { keyFrame in openAccents(over: keyFrame) },
            move: { point in
                guard var popup = accents else { return }
                popup.select(at: point)
                if popup.selected != accents?.selected { accents = popup }
            },
            end: {
                defer { accents = nil }
                guard let popup = accents, let index = popup.selected else { return }
                send(.backspace)
                send(.char(popup.options[index]))
                lastTyped = popup.options[index]
            }
        )
    }

    private func openAccents(over key: CGRect) {
        guard let typed = lastTyped else { return }
        var options = alternates(for: typed)
        guard !options.isEmpty else { return }

        let inset: CGFloat = 4
        let cell = max(keyWidth, 30)
        let width = cell * CGFloat(options.count) + inset * 2
        let height: CGFloat = 46
        // Over the key, reading rightward from it — or leftward from it where the board
        // runs out, the way the system's popup turns at the right-hand keys.
        // Turned, it runs backwards too, so the likeliest accents stay nearest the finger.
        var x = key.minX - inset
        if x + width > boardWidth - 4 {
            x = key.maxX + inset - width
            options.reverse()
        }
        x = max(4, min(x, boardWidth - 4 - width))
        // The bottom tucks onto the key's top edge. Over the top row it sits on the edit
        // strip, which is what that strip's height leaves room for.
        let y = max(2, key.minY + 3 - height)

        var popup = AccentPopup(options: options,
                                frame: CGRect(x: x, y: y, width: width, height: height),
                                key: key, cell: cell, inset: inset)
        popup.select(at: CGPoint(x: key.midX, y: key.midY))
        accents = popup
    }
}

/// The letter being pressed and where its key is, for the balloon drawn over it.
@MainActor
final class KeyPreview: ObservableObject {
    struct Shown: Equatable {
        var label: String
        var key: CGRect
    }

    @Published private(set) var shown: Shown?

    func show(_ label: String, over key: CGRect) {
        shown = Shown(label: label, key: key)
    }

    /// Lets go of the balloon — if it is still this key's. A second finger may already
    /// be down on another key, and its balloon is not this one's to take away.
    func hide(from key: CGRect) {
        if shown?.key == key { shown = nil }
    }
}

/// The pressed letter, large, standing on its key: the finger hides the key it is on,
/// so what it is about to type is shown above it, as the system's keyboard shows it.
private struct KeyPreviewBalloon: View {
    @ObservedObject var preview: KeyPreview
    var palette: AmberPalette
    var boardWidth: CGFloat

    var body: some View {
        if let shown = preview.shown {
            let width = max(shown.key.width + 18, 48)
            // It stands a little into the key, so the two read as one shape. It is the
            // same height on every row: over the top row, where the board ends before
            // there is room for it, it stands further into the key instead of shorter.
            let height: CGFloat = 58
            let top = max(2, shown.key.minY + 6 - height)
            let x = max(3, min(shown.key.midX - width / 2, boardWidth - 3 - width))
            Text(shown.label)
                .font(.system(size: shown.label.count > 1 ? 24 : 32))
                .foregroundStyle(palette.inkStrong)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 4)
                .frame(width: width, height: height)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.color(0.95))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.color(0.60, opacity: 0.6), lineWidth: 1)
                        }
                        .shadow(color: palette.color(0.2, opacity: 0.3), radius: 6, y: 2)
                }
                .offset(x: x, y: top)
        }
    }
}

private struct AmberKeyPreviewKey: EnvironmentKey {
    static let defaultValue: KeyPreview? = nil
}

extension EnvironmentValues {
    /// Where a key says it is being pressed, for the balloon over it.
    var amberKeyPreview: KeyPreview? {
        get { self[AmberKeyPreviewKey.self] }
        set { self[AmberKeyPreviewKey.self] = newValue }
    }
}

private struct AmberKeyHeightKey: EnvironmentKey {
    static let defaultValue = AmberKeyboard.keyHeight
}

extension EnvironmentValues {
    /// How tall the board's keys stand, which is less where it has a fourth row.
    var amberKeyHeight: CGFloat {
        get { self[AmberKeyHeightKey.self] }
        set { self[AmberKeyHeightKey.self] = newValue }
    }
}

/// How a key that has a hold behaviour reports it, in the board's coordinate space.
struct KeyHold {
    var begin: (CGRect) -> Void
    var move: (CGPoint) -> Void
    var end: () -> Void
}

/// The row of accents shown over a held key.
struct AccentPopup: Equatable {
    var options: [String]
    var frame: CGRect
    /// The key it was opened over — drawing the finger well clear of it, downward, is
    /// how a choice is let go of.
    var key: CGRect
    var cell: CGFloat
    var inset: CGFloat
    var selected: Int?

    mutating func select(at point: CGPoint) {
        guard point.y < key.maxY + 36 else { selected = nil; return }
        let index = Int(((point.x - frame.minX - inset) / cell).rounded(.down))
        selected = min(max(index, 0), options.count - 1)
    }
}

private struct AccentPopupView: View {
    var popup: AccentPopup
    var palette: AmberPalette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(popup.options.enumerated()), id: \.offset) { index, option in
                let chosen = index == popup.selected
                Text(option)
                    .font(.system(size: 21))
                    .foregroundStyle(chosen ? palette.color(0.92) : palette.inkStrong)
                    .frame(width: popup.cell, height: popup.frame.height - popup.inset * 2)
                    .background {
                        if chosen {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.color(0.30))
                        }
                    }
            }
        }
        .padding(popup.inset)
        .frame(width: popup.frame.width, height: popup.frame.height)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.color(0.95))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(palette.color(0.60, opacity: 0.6), lineWidth: 1)
                }
                .shadow(color: palette.color(0.2, opacity: 0.25), radius: 6, y: 2)
        }
    }
}

/// The list of languages shown over the held globe key, in columns read downward.
struct LanguagePopup: Equatable {
    var names: [String]
    var frame: CGRect
    var rows: Int
    var cell: CGSize
    var inset: CGFloat
    /// Starts on the language the board is in, so letting go without going anywhere
    /// changes nothing.
    var selected: Int

    /// The finger starts on the key, below the list, and chooses nothing until it is
    /// on the list; once there, the nearest name to it is the one chosen.
    mutating func select(at point: CGPoint) {
        guard frame.insetBy(dx: -10, dy: -10).contains(point) else { return }
        let column = max(0, Int((point.x - frame.minX - inset) / cell.width))
        let row = min(max(0, Int((point.y - frame.minY - inset) / cell.height)), rows - 1)
        selected = min(column * rows + row, names.count - 1)
    }
}

private struct LanguagePopupView: View {
    var popup: LanguagePopup
    var palette: AmberPalette

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(stride(from: 0, to: popup.names.count, by: popup.rows)), id: \.self) { start in
                VStack(spacing: 0) {
                    ForEach(start..<min(start + popup.rows, popup.names.count), id: \.self) { index in
                        let chosen = index == popup.selected
                        Text(popup.names[index])
                            .font(.system(size: 15, weight: chosen ? .semibold : .regular))
                            .foregroundStyle(chosen ? palette.color(0.92) : palette.inkStrong)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 10)
                            .frame(width: popup.cell.width, height: popup.cell.height, alignment: .leading)
                            .background {
                                if chosen {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(palette.color(0.30))
                                }
                            }
                    }
                }
            }
        }
        .padding(popup.inset)
        .frame(width: popup.frame.width, height: popup.frame.height, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.color(0.95))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(palette.color(0.60, opacity: 0.6), lineWidth: 1)
                }
                .shadow(color: palette.color(0.2, opacity: 0.25), radius: 6, y: 2)
        }
    }
}

/// One key. Kinds differ only in where they sit on the ramp — never in hue.
struct AmberKeyCap: View {
    enum Kind { case letter, modifier, space, go }

    var label: String?
    var symbol: String?
    var palette: AmberPalette
    var kind: Kind = .letter
    var width: CGFloat?
    var isActive: Bool = false
    var repeats: Bool = false
    /// What a long press does, for keys with accents. The tap still happens on touch
    /// down; the hold comes after it.
    var hold: KeyHold?
    /// Whether the key waits for the finger to lift. A key goes on touch down so that
    /// fast typing never comes out of order — but where a hold is a different thing to
    /// do, not a refinement of the tap, the tap cannot already have happened.
    var actsOnRelease = false
    var action: () -> Void
    /// What VoiceOver calls the key, where its face is a symbol or an abbreviation, and
    /// what state it is in — Shift on, or locked.
    private var spokenName: String?
    private var spokenValue: String?
    /// The accented letters the key offers, and what typing one of them does.
    private var accentOptions: [String] = []
    private var typeAccent: ((String) -> Void)?

    func spoken(_ name: String, value: String? = nil) -> AmberKeyCap {
        var key = self
        key.spokenName = name
        key.spokenValue = value
        return key
    }

    func accents(_ options: [String], type: @escaping (String) -> Void) -> AmberKeyCap {
        var key = self
        key.accentOptions = options
        key.typeAccent = type
        return key
    }

    init(label: String, palette: AmberPalette, kind: Kind = .letter, width: CGFloat? = nil,
         isActive: Bool = false, repeats: Bool = false, hold: KeyHold? = nil,
         action: @escaping () -> Void) {
        self.label = label; self.symbol = nil; self.palette = palette; self.kind = kind
        self.width = width; self.isActive = isActive; self.repeats = repeats; self.hold = hold
        self.action = action
    }

    init(symbol: String, palette: AmberPalette, kind: Kind = .letter, width: CGFloat? = nil,
         isActive: Bool = false, repeats: Bool = false, hold: KeyHold? = nil,
         actsOnRelease: Bool = false, action: @escaping () -> Void) {
        self.label = nil; self.symbol = symbol; self.palette = palette; self.kind = kind
        self.width = width; self.isActive = isActive; self.repeats = repeats; self.hold = hold
        self.actsOnRelease = actsOnRelease; self.action = action
    }

    @Environment(\.amberKeyHeight) private var keyHeight
    @Environment(\.amberKeyPreview) private var preview
    @State private var pressed = false
    @State private var repeater: Timer?
    @State private var holdTimer: Task<Void, Never>?
    @State private var holding = false
    /// Where the key sits on the board, for the popup a hold opens over it.
    @State private var frame: CGRect = .zero

    private var face: Double {
        if isActive { return 0.30 }
        switch kind {
        case .letter: return pressed ? 0.74 : 0.90
        case .modifier, .space: return pressed ? 0.70 : 0.84
        case .go: return pressed ? 0.22 : 0.30
        }
    }

    private var ink: Color {
        (kind == .go || isActive) ? palette.color(0.92) : palette.inkStrong
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.color(face))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.color(0.66, opacity: 0.45), lineWidth: 1)
                }
            if let label {
                Text(label)
                    .font(.system(size: label.count > 1 ? 14 : 21,
                                  weight: label.count > 1 ? .medium : .regular))
                    .foregroundStyle(ink)
                    // No letter is cut off by its key: one too wide for it is drawn
                    // smaller, as far as it needs to be.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 2)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(ink)
            }
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .frame(height: keyHeight)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(AmberKeyboard.space))
        } action: { frame = $0 }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(AmberKeyboard.space))
                .onChanged { value in
                    guard !pressed else {
                        if holding { hold?.move(value.location) }
                        return
                    }
                    pressed = true
                    // A letter is shown large above the finger that is covering it.
                    if kind == .letter, let label { preview?.show(label, over: frame) }
                    if !actsOnRelease { action() }
                    if repeats { startRepeating() }
                    if let hold { startHolding(hold) }
                }
                .onEnded { _ in
                    pressed = false
                    preview?.hide(from: frame)
                    stopRepeating()
                    holdTimer?.cancel()
                    holdTimer = nil
                    if holding {
                        holding = false
                        hold?.end()
                    } else if actsOnRelease {
                        action()
                    }
                }
        )
        .onDisappear {
            stopRepeating()
            holdTimer?.cancel()
            preview?.hide(from: frame)
        }
        // A keyboard key, to VoiceOver: touch typing works on it, and a key goes when the
        // finger lifts rather than on touch down.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName ?? label ?? symbol ?? "")
        .accessibilityValue(spokenValue ?? "")
        .accessibilityAddTraits(isActive ? [.isKeyboardKey, .isSelected] : .isKeyboardKey)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAction { action() }
        // Reversed, since SwiftUI hands actions over last first: the commonest accent,
        // nearest the key on the board, is the first VoiceOver offers.
        .accessibilityActions {
            ForEach(accentOptions.reversed(), id: \.self) { accent in
                Button(accent) { typeAccent?(accent) }
            }
        }
    }

    private func startRepeating() {
        stopRepeating()
        // Hold to run on, the way a hardware key does.
        repeater = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { _ in
            let t = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { _ in
                MainActor.assumeIsolated { action() }
            }
            MainActor.assumeIsolated { repeater = t }
        }
    }

    private func startHolding(_ hold: KeyHold) {
        holdTimer?.cancel()
        holdTimer = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, pressed else { return }
            // The accents take the balloon's place.
            preview?.hide(from: frame)
            holding = true
            hold.begin(frame)
        }
    }

    private func stopRepeating() {
        repeater?.invalidate()
        repeater = nil
    }
}

/// Lays its children out like words in a paragraph: along a row until it is full, then
/// on to the next. The candidate grid, where a phrase can be four characters wide.
struct FlowRows: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, in: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                       cache: inout ()) {
        let rows = arrange(subviews, in: bounds.width)
        for (number, row) in rows.enumerated() {
            // Every row but the last is stretched to the edge, the slack shared out among
            // its cells, so the grid reads as a block rather than a ragged list.
            let isLast = number == rows.count - 1
            let slack = isLast ? 0 : max(0, bounds.width - row.width) / CGFloat(row.items.count)
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                let width = size.width + slack
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y),
                                      proposal: ProposedViewSize(width: width, height: size.height))
                x += width + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var y: CGFloat; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> [Row] {
        var rows = [Row(y: 0)]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            var row = rows[rows.count - 1]
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.items.isEmpty {
                let y = row.y + row.height + spacing
                rows.append(Row(y: y))
                row = rows[rows.count - 1]
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.items.isEmpty }
    }
}

/// Carries the board's width out to the keyboard. UIKit is what decides how wide an
/// input view is, and it is the only party that knows — the keyboard lives in the
/// keyboard's window, not the app's, so a size class never reaches it.
final class AmberInputContainer: UIInputView {
    var onWidthChange: ((CGFloat) -> Void)?
    private var reported: CGFloat = 0
    /// The glass this board was last on, so it can be parked in the right place on it.
    private var screen: CGRect = .zero

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window { screen = window.screen.bounds }
        invalidateIntrinsicContentSize()
    }

    /// How tall the board stands on the glass it is on: its keys, and below them the
    /// strip under the home indicator, which the keys keep clear of. Before it has a
    /// window, the app's is the best guess at the glass it is about to be on.
    static func height(in window: UIWindow?) -> CGFloat {
        let glass = window ?? UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return AmberKeyboard.height + (glass?.safeAreaInsets.bottom ?? 0)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height(in: window))
    }

    /// Parked where the keyboard stands whenever the board is taken out of the
    /// hierarchy. UIKit animates an input view coming back from wherever it last was,
    /// and a board left at the origin comes back flying in from the top corner — which
    /// is what was seen after AutoFill, as the panel's keyboard returned behind the
    /// system's. Parked at the foot of the glass, it comes back from where it is going.
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard superview == nil, screen.height > 0 else { return }
        let height = bounds.height > 0 ? bounds.height : Self.height(in: nil)
        frame = CGRect(x: 0, y: screen.height - height, width: screen.width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.width != reported else { return }
        reported = bounds.width
        onWidthChange?(bounds.width)
    }
}
