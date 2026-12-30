import SwiftUI

/// The page-side half of the scrubber: measures the document in screenfuls, and runs
/// the continuous scroll. Shared by the reader and the browser so a page is the same
/// thing in both. The velocity loop lives here rather than being ticked from Swift so
/// the movement lands on the page's own animation frames.
enum DocumentPager {
    static func script(handler: String) -> String {
        """
        (function () {
          if (window.__agPager) return;
          var post = function (payload) {
            payload.name = "pages";
            try { window.webkit.messageHandlers.\(handler).postMessage(payload); } catch (e) {}
          };
          // Set as a spread (see `ReaderRenderer`), the document runs sideways: a page
          // is a screen's width rather than its height, and two of them show at once.
          var paged = function () {
            return document.documentElement.classList.contains("ag-paged");
          };
          var pager = {
            velocity: 0, raf: null, lastFrame: 0,
            report: function () {
              if (paged()) {
                var w = window.innerWidth || 1;
                var width = document.documentElement.scrollWidth;
                var spreads = Math.max(1, Math.round(width / w));
                var at = Math.min(spreads - 1, Math.max(0, Math.round(window.scrollX / w)));
                post({ page: 2 * at + 1, total: 2 * spreads,
                       percent: spreads > 1 ? at / (spreads - 1) : 0,
                       spread: true, length: width });
                return;
              }
              var h = window.innerHeight || 1;
              var doc = document.documentElement.scrollHeight;
              var total = Math.max(1, Math.ceil(doc / h));
              var page = Math.min(total, Math.floor(window.scrollY / h) + 1);
              var max = doc - h;
              var pct = max > 0 ? Math.min(1, Math.max(0, window.scrollY / max)) : 0;
              post({ page: page, total: total, percent: pct, spread: false, length: doc });
            },
            // One page on or back, exactly: the next pair in a spread, a screenful in
            // a column.
            step: function (direction) {
              if (paged() && window.__ag && window.__ag.turn) { window.__ag.turn(direction); return; }
              window.scrollBy({ top: direction * (window.innerHeight || 1), behavior: "smooth" });
            },
            autoScroll: function (v) {
              pager.velocity = v;
              if (v === 0) {
                if (pager.raf) { cancelAnimationFrame(pager.raf); pager.raf = null; }
                // Let go between pages, the spread settles onto the nearer one.
                if (paged() && window.__ag && window.__ag.snap) { window.__ag.snap(); }
                return;
              }
              if (pager.raf) return;
              pager.lastFrame = performance.now();
              var step = function (t) {
                var dt = Math.min(0.05, (t - pager.lastFrame) / 1000);
                pager.lastFrame = t;
                if (paged()) { window.scrollBy(pager.velocity * dt, 0); }
                else { window.scrollBy(0, pager.velocity * dt); }
                pager.raf = requestAnimationFrame(step);
              };
              pager.raf = requestAnimationFrame(step);
            }
          };
          window.__agPager = pager;

          var pending;
          var schedule = function () {
            if (pending) return;
            pending = requestAnimationFrame(function () { pending = null; pager.report(); });
          };
          window.addEventListener("scroll", schedule, { passive: true });
          window.addEventListener("resize", schedule, { passive: true });
          window.addEventListener("load", schedule);
          document.addEventListener("DOMContentLoaded", schedule);
          schedule();
        })();
        """
    }
}

/// Where the reader is, and a way to travel.
///
/// This stands in for the scroll indicator, which is the one piece of furniture the ramp
/// could not reach — a grey bar over an amber page. It says the same thing in the app's
/// own terms (a page count rather than a bar), and unlike an indicator it can be used:
/// press and drag, and the distance from where you started sets the speed. Direction
/// comes from whether you pull up or down, speed from how far — so a small pull nudges
/// a page at a time and a long one covers a chapter, without ever leaving the control.
/// Where the reader is, and a way to travel.
///
/// This stands in for the scroll indicator, which is the one piece of furniture the ramp
/// could not reach — a grey bar over an amber page. At rest it is only a readout. Tapped,
/// or pulled upward, the readout rises out of the corner and becomes the thumb of a scrub
/// track, with guide lines running above and below, so the axis you can pull along is
/// visible before you pull it. Down goes forward, up goes back, and how far you pull sets
/// the speed. Raising the thumb first is what makes downward travel possible at all —
/// anchored in a corner, a drag toward the bezel has nowhere to go.
///
/// The readout and the thumb are one view, at two ends of `lift`. A pull that opens the
/// track is then the same touch that goes on to use it: nothing is swapped under the
/// finger on the way up.
struct PageScrubber: View {
    @Environment(\.amber) private var amber
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let page: Int
    let total: Int
    let percent: Double
    /// The switch under the open track sets this, so the choice lives on the thing it
    /// describes rather than in a settings panel two taps away.
    @Binding var style: DisplaySettings.ProgressStyle
    /// Height of the page the control has to live in.
    var available: CGFloat
    /// How long the document is, in points, where the page knows. Zero means "work it
    /// out from the page count", which is right for an article, where a page *is* a
    /// screenful. It is not right for a PDF, whose pages are its own and, set to the
    /// width of a phone, are a good deal shorter than the glass.
    var documentLength: CGFloat = 0
    /// The page is a two-page spread — see `DisplaySettings.bookView` — so `page` is
    /// the left-hand one of the pair on the glass, and the readout names both.
    var spread = false
    /// The bar is up over the page. Asking for it is asking where you are as well, so the
    /// readout comes with it — and then goes its own way, since the bar is there to be
    /// used and this only to be read.
    var summoned = false
    /// One page on (1) or back (−1), exactly, where the page can be asked for that —
    /// VoiceOver's swipe. Without it a page is approximated from `scroll`; see `step`.
    var turn: ((Int) -> Void)? = nil
    /// Points per second, signed. Zero stops.
    var scroll: (Double) -> Void

    @State private var isOpen = false
    /// How far the readout has risen out of the corner: nothing at rest, one when it is
    /// the thumb of an open track. Set by the finger while it is being pulled up.
    @State private var lift: CGFloat = 0
    /// The readout is being drawn up by a finger and has not reached the track yet.
    @State private var isPulling = false
    /// Where in the touch the pull began, and where the track opened under it — travel is
    /// measured from there, not from where the finger first came down.
    @State private var pullStart: CGFloat = 0
    @State private var travelStart: CGFloat = 0
    /// Where in the touch the finger would be on the thumb exactly, after a pull that
    /// opened the track a little before it got there.
    @State private var travelTop: CGFloat = 0
    /// How wide the large number is just now — see `trimNow`.
    @State private var numberWidth: CGFloat = 84
    /// Vertical travel of the thumb from its resting place.
    @State private var travel: CGFloat = 0
    @State private var isDragging = false
    /// Held for as long as a finger is really down. A touch the system takes away — a
    /// call, the app switcher — never reaches the gesture's `onEnded`, and the page
    /// went on travelling with nobody holding it.
    @GestureState private var isHeld = false
    @State private var lastTouch = Date()
    @State private var idleTimer: Task<Void, Never>?
    /// Whether the readout is up. It follows the page: present while the reading moves,
    /// gone once it settles.
    @State private var showing = true
    @State private var fadeTimer: Task<Void, Never>?
    /// A page's worth of travel asked for by VoiceOver, running until it has covered it.
    @State private var stepTimer: Task<Void, Never>?
    /// When VoiceOver last asked for a page, and the word on where it landed — said once
    /// the page has stopped, since the swipe itself is answered before it has moved.
    @State private var steppedAt = Date.distantPast
    @State private var landing: Task<Void, Never>?

    /// Seconds of stillness before the readout goes. Shorter than the track's own idle
    /// timeout, since this is only a number going away rather than a control closing.
    private let fadeTimeout: Double = 1.6
    /// The same, for a readout asked for with a tap. Nothing on the page moved to draw
    /// the eye to it, and it may be wanted for its own tap, so it waits longer.
    private let summonedTimeout: Double = 3.0

    /// The readout earns its place while you are moving and not otherwise. A readout with
    /// nothing to report is furniture, and this app puts its furniture away — the chrome
    /// already goes on a tap. Open, it stays: a control being used is not idle, whatever
    /// the page is doing.
    ///
    /// Under VoiceOver it stays. A faded control is not there to be found by a finger
    /// moving over the glass, and nothing else says where the reader is.
    private var isShowing: Bool { showing || isOpen || isPulling || voiceOver }

    /// How far above the corner the thumb settles, where there is room for it.
    private let restAtFullSize: CGFloat = 188
    /// Travel at which the speed curve tops out — reached as the thumb meets the
    /// outermost guide line, so the marks read as the speed range. Held short of `rest`
    /// so a full downward pull still stops clear of the switch rather than landing on it.
    private let travelAtFullSize: CGFloat = 110
    /// The guide track's full span. Its gap is symmetric, so its centre is the thumb's,
    /// and it is sized so the outermost mark sits at `fullTravel`.
    private let trackAtFullSize: CGFloat = 264

    /// Everything above the switch, drawn full size where the page can hold it and shrunk
    /// where it cannot. A phone in landscape leaves barely 330pt of page, and the track
    /// wants 376 — unscaled it would climb over the chrome at the top. The parts scale
    /// together, so the guide marks go on reading as the speed range rather than drifting
    /// away from the travel they describe.
    private var scale: CGFloat {
        let needed = restAtFullSize + trackAtFullSize / 2 + 56
        guard available > 0, available < needed else { return 1 }
        return max(0.55, available / needed)
    }

    private var rest: CGFloat { restAtFullSize * scale }
    private var fullTravel: CGFloat { travelAtFullSize * scale }
    private var trackHeight: CGFloat { trackAtFullSize * scale }
    /// The least the large number is given across, so the thumb keeps its shape as the
    /// digits come and go.
    private let largeWidth: CGFloat = 84
    /// The readout's own middle at rest, above the foot of the control.
    private let restingMiddle: CGFloat = 18
    /// How far a finger draws the readout up before it is the thumb: the whole way, so
    /// that it stays under the finger that is drawing it.
    private var pullLength: CGFloat { max(1, rest - restingMiddle) }
    /// How much of the pull, thrown or carried, is enough to go the rest of the way.
    private let pullToOpen: CGFloat = 0.3
    /// How much of the pull brings the track open under the finger. Short of the whole of
    /// it: nearly there looks like there, and a finger that stopped a few points early and
    /// turned back to scroll was only lowering the readout again.
    private let pullToCatch: CGFloat = 0.82
    /// How far the readout reaches leftward while held, to clear the finger.
    private let reach: CGFloat = 118
    private let deadZone: CGFloat = 10
    /// Seconds of stillness before the track puts itself away.
    private let idleTimeout: Double = 3.0

    /// Roughly how long a full pull takes to cross the whole document.
    ///
    /// Speed cannot be a fixed number of points per second. The same article set to a
    /// phone's column is several times the scroll extent it has on a wide panel — the
    /// measure is half as wide, so the text is twice as long — and a rate that reads as
    /// brisk on the iPad barely moves the page on the phone. Tying the speed to the
    /// length of the document instead makes a full pull mean the same thing on both.
    private let fullPullSeconds: Double = 5

    /// Points per second at the end of the pull.
    private var maxSpeed: Double {
        let viewport = max(320, Double(available))
        let length = documentLength > 0 ? Double(documentLength) : viewport * Double(total)
        return max(1500, length / fullPullSeconds)
    }

    var body: some View {
        Rising(lift: lift) { lift in
            ScrubberLayout(lift: lift, rest: rest, height: rest + trackHeight / 2 + 56) {
                track
                    .scaleEffect(0.9 + 0.1 * lift)
                    .opacity(Self.fade(lift, from: 0.3, to: 0.95))
                styleSwitch
                    .scaleEffect(0.7 + 0.3 * lift)
                    .opacity(Self.fade(lift, from: 0.35, to: 0.9))
                    .allowsHitTesting(isOpen)
                readout(lift: lift)
            }
            // How far it has risen, for the ground drawn beneath it. Given out from here,
            // where `lift` is what is on the glass this frame, so the ground comes and
            // goes with the readout, under the finger or on the spring.
            //
            // Nothing while the readout is at rest. The ground is for the open track — a
            // tall thing standing over a page it has to be read against. The readout on
            // its own is a small enough mark to carry its own border, and a pool sitting
            // under it always would be a permanent bright patch in the corner of every
            // page.
            .preference(key: ScrubberFootprint.self,
                        value: max(0, lift) * (rest + trackHeight / 2 + 56))
        }
        .opacity(isShowing ? 1 : 0)
        // Nothing invisible should be tappable. Faded out, the readout is not there at
        // all — a nudge of the page brings it back, which is the same move that would
        // have made you want it.
        .allowsHitTesting(isShowing)
        .onChange(of: page) { _, _ in reveal() }
        .onChange(of: summoned) { _, up in
            // A tap on the page puts an open track away.
            if isOpen, !isDragging { close(); return }
            // The bar put away, whatever is left of the longer wait is cut short.
            if up { reveal(for: summonedTimeout) } else if showing { reveal() }
        }
        .onChange(of: isHeld) { _, held in
            guard !held else { return }
            if isPulling { settle(open: lift > pullToOpen) }
            if isDragging { letGo() }
        }
        .onChange(of: percent) { _, _ in
            reveal()
            // A scroll the reader made themselves — put the track away.
            guard isOpen, !isDragging,
                  Date().timeIntervalSince(lastTouch) > 0.6 else { return }
            close()
        }
        // Shown when the page arrives, so it is known to be there, then away.
        .onAppear { reveal() }
        .onDisappear {
            idleTimer?.cancel(); fadeTimer?.cancel()
            landing?.cancel()
            if stepTimer != nil { stepTimer?.cancel(); stepTimer = nil; scroll(0) }
        }
        // Drawn to fixed proportions — a thumb that rides between guide lines — so it
        // grows with the reader's text size only so far. Past that, holding a finger on
        // it shows the readout large, as the system's own bars do.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // To VoiceOver it is one control: where the reader is, swiped up or down a page
        // at a time, with the percent/pages switch offered as an action instead.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue(spokenPosition)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text(style == .percent ? String(localized: "Pages")
                                                           : String(localized: "Percent"))) {
            choose(style == .percent ? .pages : .percent)
        }
        .onChange(of: spokenPosition) { _, now in
            guard Date().timeIntervalSince(steppedAt) < 1.5 else { return }
            landing?.cancel()
            landing = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                Speech.announce(now)
            }
        }
    }

    /// The readout, as it is read aloud.
    private var spokenPosition: String {
        style == .percent
            ? String(localized: "\(Int((percent * 100).rounded())) percent")
            : String(localized: "Page \(page) of \(total)")
    }

    // MARK: - Percent or pages

    /// Percent on the left, pages on the right, and a knob that slides to the one in use.
    /// It stands where the readout was, under the open track, and a tap anywhere on it
    /// throws it over, as a switch does.
    private var styleSwitch: some View {
        HStack(spacing: 0) {
            switchIcon("percent", .percent)
            switchIcon("book.pages", .pages)
        }
        .background {
            Capsule()
                .fill(amber.color(0.26))
                .frame(width: switchCell.width, height: switchCell.height)
                .offset(x: style == .percent ? -switchCell.width / 2 : switchCell.width / 2)
        }
        .padding(3)
        .background { Capsule().fill(amber.color(0.86)) }
        .overlay { Capsule().strokeBorder(amber.color(0.62, opacity: 0.5), lineWidth: 1) }
        .shadow(color: amber.color(0.0, opacity: 0.16), radius: 10, y: 4)
        .contentShape(Capsule().inset(by: -6))
        // A zero-distance drag rather than a tap, for the reason given at `readout`. It
        // can be pushed across as well.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in lastTouch = Date() }
                .onEnded { value in
                    let across = value.translation.width
                    if abs(across) >= 12 {
                        choose(across > 0 ? .pages : .percent)
                    } else if abs(value.translation.height) < 12 {
                        choose(style == .percent ? .pages : .percent)
                    }
                }
        )
    }

    private let switchCell = CGSize(width: 42, height: 30)

    private func switchIcon(_ symbol: String, _ value: DisplaySettings.ProgressStyle) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(style == value ? amber.color(0.92) : amber.inkMuted)
            .frame(width: switchCell.width, height: switchCell.height)
    }

    /// Current leftward reach of the readout.
    private var reachNow: CGFloat { reach * heldNow }

    /// How far the readout has gone over to its held shape.
    private var heldNow: CGFloat { isDragging ? 1 : isPulling ? lift : 0 }

    /// What comes off the readout's left-hand side while it is held. At rest the number
    /// stands in the middle of a body wide enough for any of them, centred on the track.
    /// Held, that body runs off under the finger and is centred on nothing, and the room
    /// to the left of a short number is only page covered up.
    private var trimNow: CGFloat { max(0, (largeWidth - numberWidth) / 2) * heldNow }

    // MARK: - Readout

    private var shortLabel: String {
        style == .percent ? "\(Int((percent * 100).rounded()))%" : String(localized: "\(pageLabel) of \(total)")
    }

    /// "12", or "12–13" for the pair of pages a spread shows.
    private var pageLabel: String {
        spread && page < total ? "\(page)–\(page + 1)" : "\(page)"
    }

    /// The readout, and the thumb it becomes.
    ///
    /// Two faces in one body: the line of small type it is in the corner, and the large
    /// number it is on the track. The body is sized between them by `lift`, and one face
    /// goes as the other comes, so it grows into the thing you drag.
    private func readout(lift: CGFloat) -> some View {
        MorphLayout(lift: lift) {
            smallFace
                .scaleEffect(1 + 0.5 * lift)
                .opacity(1 - Self.fade(lift, from: 0.06, to: 0.34))
            largeFace
                .scaleEffect(0.55 + 0.45 * lift)
                .opacity(Self.fade(lift, from: 0.3, to: 0.62))
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: 18 - 2 * lift, style: .continuous)
            ZStack {
                shape.fill(amber.color(0.86 + 0.07 * lift))
                shape.strokeBorder(amber.color(0.62, opacity: 0.5), lineWidth: 1)
            }
            // Reaches back under the finger. Negative padding grows the shape without
            // changing the measured width, so the guide marks stay centred on it.
            .padding(.trailing, -reachNow)
            .padding(.leading, trimNow)
        }
        .shadow(color: amber.color(0.0, opacity: isDragging ? 0.28 : 0.16 + 0.04 * lift),
                radius: isDragging ? 20 : 10 + 2 * lift, y: 4 + lift)
        // Held, the readout slides out to the left so the hand is not sitting on the
        // number it is being used to read.
        .offset(x: -reachNow, y: travel)
        .contentShape(Rectangle().inset(by: -6))
        .accessibilityShowsLargeContentViewer {
            Image(systemName: "book.pages")
            Text(shortLabel)
        }
        // One gesture for all of it — a tap, the pull that opens the track, and the
        // travel along it — so a touch can go from one to the next without being let go.
        // `.onTapGesture` does not survive here: over a web view WebKit's own recognisers
        // take the touch, so a tap is measured from the zero-distance drag that does win.
        .gesture(
            // Measured on the glass. The readout moves under the finger, and a distance
            // taken from it would shrink as fast as it was made.
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($isHeld) { _, held, _ in held = true }
                .onChanged { value in
                    let down = value.translation.height
                    if isOpen {
                        // Still coming up after the track caught it: that is the rest of
                        // the pull, not a wish to go back a page.
                        if down < travelStart { travelStart = max(down, min(travelStart, travelTop)) }
                        drag(to: down - travelStart)
                    } else {
                        pull(value.translation)
                    }
                }
                .onEnded { value in
                    if isPulling {
                        // Thrown counts as carried: where it was going, not where it was.
                        let thrown = pullStart - value.predictedEndTranslation.height
                        settle(open: max(lift, thrown / pullLength) > pullToOpen
                               && thrown > 0)
                    } else if isOpen {
                        letGo()
                    } else if abs(value.translation.width) < 12,
                              abs(value.translation.height) < 12 {
                        open()
                    }
                }
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.76), value: isDragging)
    }

    private var smallFace: some View {
        HStack(spacing: 7) {
            Image(systemName: "book.pages")
                .scaledFont(size: 14)
            Text(shortLabel)
                .scaledFont(size: 12.5, weight: .medium)
                .monospacedDigit()
        }
        .foregroundStyle(amber.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .fixedSize()
    }

    private var largeFace: some View {
        VStack(spacing: 1) {
            if style == .percent {
                Text("\(Int((percent * 100).rounded()))%")
                    .scaledFont(size: 30, weight: .semibold, design: .serif)
                    .monospacedDigit()
                    .foregroundStyle(amber.inkStrong)
            } else {
                Text(pageLabel)
                    .scaledFont(size: spread ? 24 : 30, weight: .semibold, design: .serif)
                    .monospacedDigit()
                    .foregroundStyle(amber.inkStrong)
                Text("of \(total)")
                    .scaledFont(size: 11, weight: .medium)
                    .foregroundStyle(amber.inkMuted)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            // Eased here rather than on the body that is trimmed by it: a page turning as
            // the readout is let go would have the body and its number each keep its own
            // time on the way back.
            withAnimation(.easeOut(duration: 0.15)) { numberWidth = width }
        }
        .frame(minWidth: largeWidth)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .fixedSize()
    }

    /// Nothing before `from`, whole after `to`, and even between them.
    private static func fade(_ lift: CGFloat, from: CGFloat, to: CGFloat) -> Double {
        Double(min(1, max(0, (lift - from) / (to - from))))
    }

    /// Guide lines above and below: the axis, and a hint that further means faster.
    private var track: some View {
        VStack(spacing: 0) {
            chevron("chevron.up")
            marks(reversed: true)
            // Flexible, and the halves above and below it are identical, which is what
            // makes the VStack's centre the centre of this gap.
            Spacer(minLength: 120 * scale)
            marks(reversed: false)
            chevron("chevron.down")
        }
        .frame(height: trackHeight)
        .allowsHitTesting(false)
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name)
            .scaledFont(size: 11, weight: .semibold)
            .foregroundStyle(amber.color(0.52, opacity: 0.7))
            .padding(.vertical, 5)
    }

    /// Lines lengthen as they get further out, so the speed ramp is legible at a glance.
    private func marks(reversed: Bool) -> some View {
        let steps = Array(0..<5)
        return VStack(spacing: 10 * scale) {
            ForEach(reversed ? steps.reversed() : steps, id: \.self) { i in
                let t = Double(i) / 4.0
                Capsule()
                    .fill(amber.color(0.5, opacity: 0.28 + 0.34 * t))
                    .frame(width: 10 + 20 * t, height: 2)
            }
        }
    }

    // MARK: - Behaviour

    /// Bring the readout up, and start it going away again.
    private func reveal(for seconds: Double? = nil) {
        if !showing { withAnimation(.easeOut(duration: 0.16)) { showing = true } }
        fadeTimer?.cancel()
        fadeTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((seconds ?? fadeTimeout) * 1_000_000_000))
            guard !Task.isCancelled, !isOpen, !isPulling, !isDragging else { return }
            withAnimation(.easeInOut(duration: 0.45)) { showing = false }
        }
    }

    /// The thumb is let go: the page stops, and the thumb springs back to its rest.
    private func letGo() {
        isDragging = false
        travelStart = 0
        travelTop = 0
        lastTouch = Date()
        scroll(0)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.7)) { travel = 0 }
        startIdleTimer()
    }

    private func choose(_ value: DisplaySettings.ProgressStyle) {
        lastTouch = Date()
        guard value != style else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(reduceMotion ? .easeOut(duration: 0.18)
                                   : .spring(response: 0.3, dampingFraction: 0.78)) { style = value }
    }

    /// The readout drawn upward by the finger on it.
    private func pull(_ moved: CGSize) {
        if !isPulling {
            guard moved.height < -8, abs(moved.height) > abs(moved.width) else { return }
            isPulling = true
            pullStart = moved.height
            fadeTimer?.cancel()
        }
        let drawn = max(0, (pullStart - moved.height) / pullLength)
        guard drawn >= pullToCatch else {
            lift = drawn
            return
        }
        // Caught by the track, and the same touch is now travelling along it.
        travelStart = moved.height
        travelTop = min(moved.height, pullStart - pullLength)
        withAnimation(reduceMotion ? .easeOut(duration: 0.12)
                                   : .spring(response: 0.26, dampingFraction: 0.82)) {
            isPulling = false
            isOpen = true
            isDragging = true
            lift = 1
        }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        startIdleTimer()
        drag(to: 0)
    }

    private func drag(to distance: CGFloat) {
        isDragging = true
        lastTouch = Date()
        travel = max(-fullTravel, min(fullTravel, distance))
        scroll(velocity(for: travel))
    }

    /// Let go on the way up: the rest of the way, or back down.
    private func settle(open opening: Bool) {
        if opening { open() } else { close() }
    }

    /// The readout's rise and fall when no finger is carrying it.
    private var riseAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.42, dampingFraction: 0.76)
    }

    private func open() {
        reveal()
        travelStart = 0
        travelTop = 0
        lastTouch = Date()
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(riseAnimation) {
            isOpen = true
            isPulling = false
            lift = 1
            travel = 0
        }
        startIdleTimer()
    }

    private func close() {
        reveal()
        idleTimer?.cancel()
        idleTimer = nil
        scroll(0)
        withAnimation(riseAnimation) {
            isOpen = false
            isPulling = false
            isDragging = false
            lift = 0
            travel = 0
        }
    }

    private func startIdleTimer() {
        idleTimer?.cancel()
        idleTimer = Task { @MainActor in
            while !Task.isCancelled {
                let idle = Date().timeIntervalSince(lastTouch)
                if idle >= idleTimeout {
                    if !isDragging { close() }
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64((idleTimeout - idle) * 1_000_000_000))
                if Task.isCancelled { return }
            }
        }
    }

    /// One page on, or one back, for VoiceOver's swipe.
    ///
    /// The control only knows how to set the page moving, not where to put it down, so
    /// a page is asked for as a speed held for a moment: a page's length over a quarter
    /// of a second. Near enough a page in a column; a spread settles onto the nearer
    /// pair when it stops, so there it is exactly one.
    private func step(_ direction: Double) {
        steppedAt = Date()
        if let turn {
            turn(direction > 0 ? 1 : -1)
            return
        }
        let pageLength: Double
        if spread, documentLength > 0, total > 1 {
            pageLength = Double(documentLength) / Double(max(1, total / 2))
        } else if documentLength > 0, total > 0 {
            pageLength = Double(documentLength) / Double(total)
        } else {
            pageLength = max(320, Double(available))
        }
        let seconds = 0.25
        steppedAt = Date()
        stepTimer?.cancel()
        scroll(direction * pageLength / seconds)
        stepTimer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            stepTimer = nil
            scroll(0)
        }
    }

    /// Down is forward. Distance from the resting place sets the speed, squared so the
    /// first half of the pull stays gentle enough to land on a particular page.
    private func velocity(for travel: CGFloat) -> Double {
        let distance = abs(Double(travel))
        guard distance > Double(deadZone) else { return 0 }
        let t = min(1, (distance - Double(deadZone)) / Double(fullTravel - deadZone))
        return t * t * maxSpeed * (travel > 0 ? 1 : -1)
    }
}

/// Draws its content for the lift that is on the glass, frame by frame, rather than for
/// the one it is on its way to. The parts of the scrubber come and go at different points
/// of the rise, and left to animate on their own they would each run straight from one end
/// to the other.
private struct Rising<Content: View>: View, Animatable {
    var lift: CGFloat
    @ViewBuilder var content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    var body: some View { content(lift) }
}

/// Two faces laid one over the other, in a body sized between them.
private struct MorphLayout: Layout {
    var lift: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let small = subviews[0].sizeThatFits(.unspecified)
        let large = subviews[1].sizeThatFits(.unspecified)
        return CGSize(width: small.width + (large.width - small.width) * lift,
                      height: small.height + (large.height - small.height) * lift)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for face in subviews {
            face.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
        }
    }
}

/// The track, the switch and the readout, in that order.
///
/// Track and thumb share one centre, so the handle always lands in the middle of the
/// guide lines; positioning them separately is what let them drift apart. The control is
/// as wide as its readout, which is pinned by its right-hand edge, and only as tall as it
/// has risen, so at rest it takes no more of the page than the readout does.
private struct ScrubberLayout: Layout {
    var lift: CGFloat
    /// The thumb's middle, and the whole height, with the track open.
    var rest: CGFloat
    var height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let readout = subviews[2].sizeThatFits(.unspecified)
        return CGSize(width: readout.width,
                      height: readout.height + (height - readout.height) * max(0, lift))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let readout = subviews[2].sizeThatFits(.unspecified)
        let middle = readout.height / 2 * (1 - lift) + rest * lift
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.maxY - rest),
                          anchor: .center, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.maxY),
                          anchor: .bottom, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.midX, y: bounds.maxY - middle),
                          anchor: .center, proposal: .unspecified)
    }
}

/// How much room the scrubber is taking, or zero when it is closed and wants no ground.
/// Reported upward because the ground beneath it has to be drawn by the page rather than
/// by the control — see `ScrubberGround`.
struct ScrubberFootprint: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The ground the scrubber sits on: the panel's own surface, brought back up over the
/// page and masked to a soft pool, so the readout is not left competing with whatever
/// paragraph happens to be behind it.
///
/// It is a second copy of `GlowSurface`, not a fill of the page colour, because the page
/// is not a flat colour. The surface carries the backlight bloom over it and the pixel
/// lattice through it, so it is *brighter* than `color(0.88)` across most of the glass —
/// and painting that colour on top of it therefore comes out darker than the page it is
/// meant to disappear into. Drawing the same surface again cannot drift from it at any
/// glow, warmth or polarity: where the mask is solid the page is replaced by itself, so
/// the text under it goes and nothing else changes, and the falloff is a cross-fade
/// between two identical colours rather than a wash of a third one.
///
/// That is also why it lives out here rather than inside the control. It has to be laid
/// over the page at the page's own size — a copy sized to the pool would centre the bloom
/// on the pool, and come out brighter than its surroundings instead of darker.
struct ScrubberGround: View {
    /// How tall the control is right now, so the pool covers it and no more.
    var height: CGFloat

    var body: some View {
        GlowSurface()
            .compositingGroup()
            .mask(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 70, style: .continuous)
                    .fill(.white)
                    .frame(width: 240, height: height + 120)
                    // Off the right edge and off the bottom rather than curving back in.
                    // There is no page out there to keep, and a shape that closes on
                    // every side reads as an object laid on the page instead of the page
                    // simply being all there is in that corner.
                    .padding(.trailing, -90)
                    .padding(.bottom, -50)
                    .blur(radius: 28)
            }
            // Comes up with the control as it rises, rather than all at once.
            .opacity(Double(min(1, height / 160)))
            .allowsHitTesting(false)
    }
}
