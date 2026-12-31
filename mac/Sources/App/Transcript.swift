import SwiftUI
import EarshotCore

/// The open transcript, kept apart from the rest of the app's state.
@MainActor final class Page: ObservableObject {
  @Published var session: Session? { didSet { if session?.id != oldValue?.id, flag != nil { flag = nil } } }
  @Published var live = false
  /// The marked moment the reader went to last.
  @Published var flag: Double?
  var setMark: (_ time: Double, _ on: Bool) -> Void = { _, _ in }
  let guess = Guess()
}
/// The words still being guessed. They change many times a second, and only the text view watches them.
@MainActor final class Guess: ObservableObject {
  var partial = [Speaker: (open: [Word], tail: [Word])]() { didSet { if visible { objectWillChange.send() } } }
  var visible = true { didSet { if visible, !oldValue { objectWillChange.send() } } }
}

/// One text view for the whole transcript: selection, find, right-to-left text and VoiceOver come with it, and hours of
/// words stay cheap because only what changed is replaced.
struct TranscriptText: NSViewRepresentable {
  @ObservedObject var page: Page
  @ObservedObject var guess: Guess
  let player: Player
  let still: Bool, toast: CGRect
  var clear = EdgeInsets()
  @Environment(\.isEnabled) private var enabled

  func makeNSView(context: Context) -> TranscriptScroll { TranscriptScroll(player: player) }
  func updateNSView(_ v: TranscriptScroll, context: Context) {
    v.covered = !enabled; v.toast = toast; v.clear(clear.top, clear.bottom)
    // Commits also publish session changes. Catch up once when the window is visible again.
    guard !page.live || guess.visible else { return }
    v.text.still = still; v.text.page = page
    v.show(page.session, partial: guess.partial, live: page.live)
  }
}

final class TranscriptScroll: NSScrollView {
  let text: WordView
  private let newest = Newest()
  private(set) var following = true
  var hasNewWords: Bool { newest.dot }
  var offersJump: Bool { !newest.isHidden }
  // SwiftUI hit testing does not unregister AppKit tracking areas or cursor rectangles.
  var covered = false {
    didSet {
      guard covered != oldValue else { return }
      newest.toolTip = covered ? nil : "Go to the newest words"
      text.refreshPointer()
      // Nor does it take the keyboard from the text or its find bar: Return would play, arrows would scroll.
      if covered { DispatchQueue.main.async { [weak self] in
        guard let self, self.covered, (self.window?.firstResponder as? NSView)?.isDescendant(of: self) == true else { return }
        self.window?.makeFirstResponder(nil)
      } }
    }
  }
  var toast = CGRect.zero { didSet { if toast != oldValue { text.refreshPointer() } } }
  /// With the find bar, which hangs below what floats above.
  private var above: CGFloat { contentView.contentInsets.top }
  /// The part between what floats above and below. Only there the transcript takes the pointer; it scrolls everywhere.
  var open: NSRect {
    let below = contentInsets.bottom
    return NSRect(x: bounds.minX, y: bounds.minY + above, width: bounds.width, height: max(0, bounds.height - above - below))
  }
  func clear(_ top: CGFloat, _ below: CGFloat) {
    guard contentInsets.top != top || contentInsets.bottom != below else { return }
    keepStart { contentInsets = NSEdgeInsets(top: top, left: 0, bottom: below, right: 0) }
    if anchor != nil { readingTop = self.top; anchor = text.anchor(at: y + above) }  // the lines stay where they are
    text.refreshPointer(); needsLayout = true
  }
  override var isFindBarVisible: Bool {
    get { super.isFindBarVisible }
    set { keepStart { super.isFindBarVisible = newValue; tile() } }
  }
  /// Whoever is at the first line stays there when more or less floats over it. Elsewhere no line moves.
  private func keepStart(_ change: () -> Void) {
    let old = contentView.bounds.minY, start = !live && old <= 0.5 - above, was = changing
    changing = true; change(); changing = was
    move(start ? -above : max(-above, min(old, end)))
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !covered, !toast.contains(superview?.convert(point, to: nil) ?? point) else { return nil }
    let p = convert(point, from: superview)
    guard open.contains(p) || newest.frame.contains(p) || isFindBarVisible && findBarView?.frame.contains(p) == true || NSApp.currentEvent?.type == .scrollWheel else { return nil }
    return super.hitTest(point)
  }
  override func scrollWheel(with event: NSEvent) {
    if !covered && !toast.contains(event.locationInWindow) { super.scrollWheel(with: event) }
  }

  private var rtl = false, live = false, changing = false, y: CGFloat = 0
  private var placed = false  // before the first layout only macOS moves the text
  private var anchor: WordView.Anchor?, slide: Timer?
  private var lastWords = [Word]()
  /// A notice can move the top of the transcript as well as shorten it.
  private var readingTop: CGFloat?
  private var top: CGFloat? {
    guard let window else { return nil }
    return window.convertPoint(toScreen: contentView.convert(contentView.bounds.origin, to: nil)).y
  }

  init(player: Player) {
    text = WordView(player: player)
    super.init(frame: .zero)
    drawsBackground = false; hasVerticalScroller = true; autohidesScrollers = true; scrollerStyle = .overlay
    automaticallyAdjustsContentInsets = false
    documentView = text
    findBarPosition = .aboveContent
    newest.target = self; newest.action = #selector(resumeFollowing)
    newest.isHidden = true; addSubview(newest)
  }
  required init?(coder: NSCoder) { fatalError() }

  private var end: CGFloat { max(-above, text.frame.height + contentInsets.bottom - contentView.bounds.height) }
  private func move(_ target: CGFloat) {
    let was = changing; changing = true
    if abs(contentView.bounds.minY - target) > 0.01 {
      contentView.scroll(to: NSPoint(x: 0, y: target))
      reflectScrolledClipView(contentView)
    }
    y = contentView.bounds.minY
    changing = was
  }
  private func button() {
    let show = live && !following
    guard newest.isHidden == show else { return }
    newest.isHidden = !show
    if show && !text.still { newest.alphaValue = 0; newest.animator().alphaValue = 1 }
    else { newest.alphaValue = 1 }
  }
  /// All native scrolling (including Find and selection autoscroll) moves the clip view.
  /// Only changes outside our text and geometry updates count as the reader moving it.
  override func reflectScrolledClipView(_ clip: NSClipView) {
    super.reflectScrolledClipView(clip)
    guard live, !changing, placed, clip === contentView, clip.bounds.minY != y else { return }
    let down = clip.bounds.minY > y
    y = clip.bounds.minY
    slide?.invalidate(); slide = nil
    following = down && y >= end - 0.5
    readingTop = top; anchor = following ? nil : text.anchor(at: y + above)
    if following { newest.dot = false }
    button()
  }
  func readingUpward() {
    guard live, following, !changing else { return }
    slide?.invalidate(); slide = nil
    following = false; readingTop = top; anchor = text.anchor(at: y + above); button()
  }
  override func setFrameOrigin(_ origin: NSPoint) {
    super.setFrameOrigin(origin)
    if live && !following { needsLayout = true }
  }
  override func setFrameSize(_ size: NSSize) {
    let was = changing; changing = true
    super.setFrameSize(size)
    changing = was
  }
  override func layout() {
    let was = changing; changing = true
    defer { changing = was }
    super.layout()
    let w = contentSize.width
    if text.frame.width != w { text.setFrameSize(NSSize(width: w, height: text.frame.height)) }
    text.fit(w); placed = placed || w > 0
    if live { position() }
    let box = contentView.frame
    let margin = max(17, (w - 696)/4 - 18)
    // above the fade over the last line, and above a message
    newest.frame = NSRect(x: rtl ? box.minX + margin : box.maxX - margin - 36, y: max(box.minY, box.maxY - (contentInsets.bottom > 0 ? contentInsets.bottom + 48 : 80)), width: 36, height: 36)
  }
  func show(_ s: Session?, partial: [Speaker: (open: [Word], tail: [Word])], live: Bool) {
    changing = true
    defer { changing = false }
    let start = !self.live && live, finish = self.live && !live
    self.live = live
    let right = isRTL(s?.lang) || s?.lang == nil && isRTL(s?.langOthers)
    if rtl != right { rtl = right; needsLayout = true }
    let fresh = text.show(s, partial: partial, live: live)
    let words = [s?.me.last, s?.others.last].compactMap { $0 } + Speaker.allCases.compactMap { partial[$0]?.tail.last ?? partial[$0]?.open.last }
    if fresh || start || finish {
      slide?.invalidate(); slide = nil
      if fresh || start { following = true; anchor = nil }
      newest.dot = false
    } else if live, !following, words != lastWords, !words.isEmpty { newest.dot = true }
    lastWords = words
    button()
    // macOS copies the picture of the whole visible text for every new word. Its default depth doubles that work, and these colours do not need it.
    for l in text.layer?.sublayers ?? [] where l.contentsFormat != .RGBA8Uint { l.contentsFormat = .RGBA8Uint }
    if live || fresh || finish { position(ending: finish && !fresh) }
  }
  private func position(ending: Bool = false) {
    guard slide == nil, contentSize.width > 0 else { return }
    text.layoutManager?.ensureLayout(for: text.textContainer!)
    text.sizeToFit()
    if following { move(live || ending ? end : -above) }
    else if let anchor, let offset = text.offset(for: anchor) {
      let shift = readingTop.flatMap { old in top.map { old - $0 } } ?? 0
      move(offset + shift - above)
    } else { move(y) }
  }
  @objc func resumeFollowing() {
    guard live else { return }
    following = true; anchor = nil; newest.dot = false; button()
    slide?.invalidate(); slide = nil
    if text.still { return position() }
    let start = ProcessInfo.processInfo.systemUptime, origin = y
    slide = Timer.scheduledTimer(withTimeInterval: 1/60, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else { return timer.invalidate() }
        let t = (ProcessInfo.processInfo.systemUptime - start) / 0.24
        if t >= 1 { timer.invalidate(); self.slide = nil; self.position() }
        else { self.move(self.end - (self.end - origin) * pow(1 - t, 3)) }
      }
    }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !covered else { return false }
    if live, event.keyCode == 125, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
      resumeFollowing(); return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

private final class Newest: NSButton {
  var dot = false { didSet { if dot != oldValue { needsDisplay = true } } }
  init() {
    super.init(frame: .zero)
    isBordered = false; title = ""; toolTip = "Go to the newest words"; setAccessibilityLabel(toolTip)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ dirtyRect: NSRect) {
    (isHighlighted ? Theme.ink : Theme.string).ns.setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    Theme.card.ns.setStroke()
    // Lucide arrow-down, centred in the 36-point button.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 18, y: 11)); arrow.line(to: NSPoint(x: 18, y: 25))
    arrow.move(to: NSPoint(x: 11, y: 18)); arrow.line(to: NSPoint(x: 18, y: 25)); arrow.line(to: NSPoint(x: 25, y: 18))
    arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round; arrow.lineWidth = 2; arrow.stroke()
    if dot {
      let mark = NSBezierPath(ovalIn: NSRect(x: 24, y: 2, width: 10, height: 10))
      Theme.primary.ns.setFill(); mark.fill(); mark.lineWidth = 2; mark.stroke()
    }
  }
}

/// Draws a soft rounded mark behind the word being played and the one pointed at.
private final class MarkLayout: NSLayoutManager {
  struct Mark { var range: NSRange, tone: Tone, alpha: Double }
  var marks = [Mark]()
  /// Where the recording was paused: an empty line each, and what is drawn on it. Not text, so that nobody copies or finds it.
  var pauses = [(range: NSRange, text: String)]()
  override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
    super.drawBackground(forGlyphRange: glyphs, at: origin)
    guard let box = textContainers.first, let length = textStorage?.length else { return }
    for p in pauses where NSMaxRange(p.range) <= length {
      let g = glyphRange(forCharacterRange: p.range, actualCharacterRange: nil)
      guard NSIntersectionRange(g, glyphs).length > 0 else { continue }
      let line = lineFragmentRect(forGlyphAt: g.location, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
      let words = NSAttributedString(string: p.text, attributes: [.font: Fonts.ns(13, 400, tabular: true), .foregroundColor: Theme.muted.ns])
      let size = words.size(), x = (line.midX - size.width / 2).rounded(), y = (line.midY - size.height / 2).rounded()
      words.draw(at: NSPoint(x: x, y: y))
      Theme.muted.ns.withAlphaComponent(0.3).setFill()
      let rule = (line.midY + 1).rounded()
      NSRect(x: line.minX, y: rule, width: max(0, x - 12 - line.minX), height: 1).fill()
      NSRect(x: x + size.width + 12, y: rule, width: max(0, line.maxX - x - size.width - 12), height: 1).fill()
    }
    for m in marks where NSMaxRange(m.range) <= length {
      let g = glyphRange(forCharacterRange: m.range, actualCharacterRange: nil)
      guard NSIntersectionRange(g, glyphs).length > 0 else { continue }
      enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: box) { r, _ in
        let font = self.textStorage!.attribute(.font, at: m.range.location, effectiveRange: nil) as! NSFont
        let base = self.lineFragmentRect(forGlyphAt: g.location, effectiveRange: nil).minY + self.location(forGlyphAt: g.location).y
        let line = NSRect(x: r.minX, y: base - font.pointSize * 1.02, width: r.width, height: font.pointSize * 1.46)
        m.tone.ns.withAlphaComponent(m.alpha).setFill()
        NSBezierPath(roundedRect: line.insetBy(dx: -3, dy: 0).offsetBy(dx: origin.x, dy: origin.y), xRadius: 6, yRadius: 6).fill()
      }
    }
  }
}

/// A marked moment: a flag in the margin, beside the line that was being said. Not text, so that nobody copies or finds it.
private final class Flag: NSButton {
  let time: Double
  var here = false { didSet { if here != oldValue { image = (here ? Icon.flagged : .flag).image } } }
  override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
  init(_ t: Double, _ view: WordView) {
    time = t
    super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    isBordered = false; title = ""; image = Icon.flag.image; imageScaling = .scaleProportionallyDown; contentTintColor = Theme.primary.ns
    target = self; action = #selector(go)
    press = { [weak view] in view?.play(mark: t) }; remove = { [weak view] in view?.removeMark(t) }
    setAccessibilityLabel("Marked at \(clock(t))")
    setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Remove Mark") { [weak self] in self?.remove(); return true }])
    let m = NSMenu()
    for (name, act) in [("Play from Here", #selector(go)), ("Remove Mark", #selector(drop))] { m.addItem(withTitle: name, action: act, keyEquivalent: "").target = self }
    menu = m
  }
  required init?(coder: NSCoder) { fatalError() }
  private var press = {}, remove = {}
  @objc private func go() { press() }
  @objc private func drop() { remove() }
  override func keyDown(with e: NSEvent) { if [51, 117].contains(e.keyCode) { remove() } else { super.keyDown(with: e) } }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

final class WordView: NSTextView {
  private enum Token: Equatable { case label(Speaker, Double, Bool), word(Speaker, Word, String, Bool), pause(Double) }  // Bool: right to left
  private struct Placed { var token: Token, range: NSRange }

  let player: Player
  var still = false
  private let marks = MarkLayout()
  private var placed = [Placed](), committed = 0, shown: UUID?, wide = true, playable = false
  private var fromFile = false
  private var settling = [(range: NSRange, speaker: Speaker, from: Date)](), clockwork: Timer?
  private var lit: Int?, hover: Int?
  var pauseLines: [String] { marks.pauses.map(\.text) }  // for the checks
  weak var page: Page?
  private var flags = [Flag](), guessed = [(start: Double, at: Int)]()
  var flagPlaces: [NSRect] { flags.map(\.frame) }  // for the checks
  var flagMenus: [[String]] { flags.map { $0.menu?.items.map(\.title) ?? [] } }
  private let caret = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 24))

  init(player: Player) {
    self.player = player
    let storage = NSTextStorage(), box = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    box.widthTracksTextView = true; box.lineFragmentPadding = 0
    storage.addLayoutManager(marks); marks.addTextContainer(box); marks.allowsNonContiguousLayout = true
    super.init(frame: .zero, textContainer: box)
    isEditable = false; isSelectable = true; drawsBackground = false; isVerticallyResizable = true; isRichText = true
    minSize = .zero; maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    autoresizingMask = [.width]
    usesFindBar = true; isIncrementalSearchingEnabled = true
    selectedTextAttributes = [.backgroundColor: Theme.string.ns.withAlphaComponent(0.28)]
    setAccessibilityLabel("Transcript")
    caret.wantsLayer = true; caret.isHidden = true; addSubview(caret)
    player.onTime = { [weak self] t in self?.light(t) }
  }
  required init?(coder: NSCoder) { fatalError() }
  override init(frame: NSRect, textContainer: NSTextContainer?) { fatalError() }

  func fit(_ width: CGFloat) {
    let side = max(28, (width - 696) / 2)
    if textContainerInset.width != side { textContainerInset = NSSize(width: side, height: 14); placeCaret() }
    if wide != (width >= 720) { wide.toggle(); if let r = last { shown = nil; _ = show(r.0, partial: r.1, live: r.2) } }
  }

  // ---- text ----
  private var last: (Session?, [Speaker: (open: [Word], tail: [Word])], Bool)?

  /// Returns true when another transcript was opened.
  func show(_ s: Session?, partial: [Speaker: (open: [Word], tail: [Word])], live: Bool) -> Bool {
    last = (s, partial, live)
    let fresh = s?.id != shown || s == nil
    let store = textStorage!
    if fresh { shown = s?.id; placed = []; settling = []; lit = nil; hover = nil; marks.marks = []; undo.removeAllActions() }
    fromFile = s?.kind == .file
    playable = !live && s?.files != nil
    var tokens = [Token](), before: Speaker?, prev: Word?
    let call = s?.kind == .call
    for part in s?.parts ?? [] {
      // a pause that nothing follows is only shown while the recording can go on
      if let at = part.pause, live || !part.turns.isEmpty { tokens.append(.pause(at)); before = nil }
      for turn in part.turns {
        let rtl = isRTL(s!.lang(turn.speaker)) || (s!.lang(turn.speaker) == nil && hasArabic(turn.words.prefix(8).map(\.text).joined()))
        if call { tokens.append(.label(turn.speaker, turn.words[0].start, rtl)) }
        prev = nil
        for w in turn.words { tokens.append(.word(turn.speaker, w, gap(prev, w), rtl)); prev = w }
        before = turn.speaker
      }
    }
    var same = 0
    while same < min(tokens.count, placed.count), tokens[same] == placed[same].token { same += 1 }
    let cut = same == 0 ? 0 : NSMaxRange(placed[same - 1].range)
    let add = NSMutableAttributedString()
    placed.removeSubrange(same...)
    /// Nothing, or a pause with its own line, is before what comes next.
    var top: Bool { if case .pause = placed.last?.token { true } else { placed.isEmpty } }
    for t in tokens[same...] {
      let piece = attributed(t, first: top)
      placed.append(Placed(token: t, range: NSRange(location: cut + add.length, length: piece.length)))
      add.append(piece)
    }
    marks.pauses = placed.compactMap { p in if case .pause(let at) = p.token { (NSRange(location: NSMaxRange(p.range) - 2, length: 1), "Paused at \(clock(at))") } else { nil } }
    if top { prev = nil }
    let done = cut + add.length, paused = top && !placed.isEmpty
    guessed = []
    // the guess so far: grey, its loose end underlined
    let order: [Speaker] = before == .others ? [.others, .me] : [.me, .others]
    var tail = top
    for sp in order {
      guard live, let p = partial[sp], !(p.open.isEmpty && p.tail.isEmpty) else { continue }
      let rtl = isRTL(s?.lang(sp)) || hasArabic((p.open + p.tail).prefix(8).map(\.text).joined())
      if call, sp != before { add.append(attributed(.label(sp, (p.open.first ?? p.tail[0]).start, rtl), first: tail)); prev = nil }
      for (words, loose) in [(p.open, false), (p.tail, true)] { for w in words {
        let g = gap(prev, w), piece = NSMutableAttributedString(attributedString: attributed(.word(sp, w, g, rtl), first: false))
        piece.addAttribute(.foregroundColor, value: Theme.muted.ns, range: NSRange(location: 0, length: piece.length))
        if loose { piece.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue, .underlineColor: Theme.muted.ns],
                                       range: NSRange(location: g.utf16.count, length: piece.length - g.utf16.count)) }
        guessed.append((w.start, cut + add.length + piece.length - 1))
        add.append(piece); prev = w
      } }
      before = sp; tail = false
    }
    if add.length > 0 || cut < store.length {
      let keep = selectedRange()
      store.replaceCharacters(in: NSRange(location: cut, length: store.length - cut), with: add)
      if NSMaxRange(keep) <= cut { setSelectedRange(keep) }
    }
    if live, !fresh, !still, same < placed.count {
      for p in placed[same...] { if case .word(let sp, _, _, _) = p.token { settling.append((p.range, sp, Date())) } }
      if placed.count - same > 200 { settling = [] }  // a whole file at once just appears
      beat()
    }
    settling.removeAll { NSMaxRange($0.range) > done }
    caret.isHidden = !live || paused && cut + add.length == done  // after a pause the caret waits for the first word
    if live { placeCaret() }
    placeFlags()
    return fresh
  }

  // ---- marked moments ----
  /// The character that was being said at `t`, and whether its line runs from right to left.
  private func moment(_ t: Double) -> (at: Int, rtl: Bool)? {
    // Words are in order of time but for a few seconds, where two people speak at once.
    var lo = 0, hi = placed.count
    while lo < hi { let mid = (lo + hi) / 2; if stamp(mid).1 <= t + 20 { lo = mid + 1 } else { hi = mid } }
    var best: (start: Double, at: Int, rtl: Bool)?, i = lo - 1
    while i >= 0, best.map({ stamp(i).1 > $0.start - 20 }) != false {
      if case .word(_, let w, _, let rtl) = placed[i].token, w.start <= t, !isBreak(w), best.map({ w.start > $0.start }) != false { best = (w.start, NSMaxRange(placed[i].range) - 1, rtl) }
      i -= 1
    }
    for g in guessed where g.start <= t && best.map({ g.start > $0.start }) != false { best = (g.start, g.at, best?.rtl ?? false) }
    if let best { return (best.at, best.rtl) }
    return textStorage!.length > 0 ? (0, false) : nil  // marked before the first word
  }
  private func placeFlags() {
    let session = last?.0, times = session?.marks ?? []
    if flags.map(\.time) != times {
      for f in flags { f.removeFromSuperview() }
      flags = times.map { Flag($0, self) }
      for f in flags { addSubview(f) }
      refreshFlags()
    }
    for f in flags { f.here = f.time == page?.flag }
    guard !flags.isEmpty, bounds.width > 0 else { return }
    marks.ensureLayout(for: textContainer!)
    var before = -CGFloat.infinity, side = CGFloat.zero, n: CGFloat = 0
    for f in flags {
      var y = textContainerOrigin.y + 6, x = textContainerInset.width - 25
      if let m = moment(f.time) {
        let g = marks.glyphIndexForCharacter(at: m.at), size: CGFloat = wide ? 22 : 19
        y = textContainerOrigin.y + marks.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + marks.location(forGlyphAt: g).y - size * 0.36 - 10
        if m.rtl { x = bounds.width - textContainerInset.width + 5 }
      }
      n = y == before && x == side ? n + 1 : 0; before = y; side = x  // more than one beside a line: like a fan
      f.setFrameOrigin(NSPoint(x: x + n * 3, y: y + n * 7))
    }
  }
  func refreshFlags() { for f in flags { f.toolTip = scroll?.covered == true ? nil : "Marked at \(clock(f.time)). Click to play from a few seconds before." } }
  override func setFrameSize(_ size: NSSize) { let was = frame.width; super.setFrameSize(size); if size.width != was { needsLayout = true } }
  override func layout() { super.layout(); placeFlags() }
  override func accessibilityChildren() -> [Any]? { (super.accessibilityChildren() ?? []) + flags }

  /// To the next mark (1) or the one before (-1), round and round.
  func goToMark(_ step: Int) {
    let all = flags.map(\.time)
    guard let first = all.first, let end = all.last else { return }
    let now = page?.flag
    show(mark: step > 0 ? all.first { t in now.map { t > $0 } ?? true } ?? first : all.last { t in now.map { t < $0 } ?? true } ?? end)
  }
  private func show(mark t: Double) {
    page?.flag = t
    for f in flags { f.here = f.time == t }
    if let m = moment(t) {
      setSelectedRange(word(at: m.at).map(wordRange) ?? NSRange(location: m.at, length: 0)); keepInView(NSRange(location: m.at, length: 1))
      window?.makeFirstResponder(self)  // Return plays from there
    }
  }
  /// From a few seconds before, because people press late.
  func play(mark t: Double) {
    if playable { page?.flag = t; player.play(from: max(0, t - 5)) } else { show(mark: t) }
  }
  @objc func removeMark(_ t: Double) {
    guard let page, flags.contains(where: { $0.time == t }) else { return }
    if page.flag == t { page.flag = nil }
    let id = page.session?.id
    page.setMark(t, false)
    window?.makeFirstResponder(self)  // so that Undo comes here
    undo.registerUndo(withTarget: page) { p in MainActor.assumeIsolated { if p.session?.id == id { p.setMark(t, true) } } }
    undo.setActionName("Remove Mark")
  }
  private let undo = UndoManager()
  override var undoManager: UndoManager? { undo }

  /// Keep the first visible line at its screen offset, even when the other speaker's
  /// earlier words are replaced. Usually the same token is still at the same index.
  struct Anchor {
    let index: Int, side: Speaker, time: Double, dy: CGFloat
  }
  private func stamp(_ i: Int) -> (Speaker, Double) {
    switch placed[i].token { case .word(let sp, let w, _, _): (sp, w.start); case .label(let sp, let t, _): (sp, t); case .pause(let t): (.me, t) }
  }
  private func line(_ i: Int) -> CGFloat {
    let glyph = marks.glyphIndexForCharacter(at: max(0, NSMaxRange(placed[i].range) - 1))
    return marks.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textContainerOrigin.y
  }
  func anchor(at y: CGFloat) -> Anchor? {
    guard !placed.isEmpty, marks.numberOfGlyphs > 0 else { return nil }
    let g = marks.glyphIndex(for: NSPoint(x: 0, y: max(0, y - textContainerOrigin.y + 1)), in: textContainer!)
    var range = NSRange()
    _ = marks.lineFragmentRect(forGlyphAt: min(g, marks.numberOfGlyphs - 1), effectiveRange: &range)
    let c = marks.characterIndexForGlyph(at: range.location)
    var lo = 0, hi = placed.count - 1
    while lo < hi { let mid = (lo + hi)/2; if NSMaxRange(placed[mid].range) <= c { lo = mid + 1 } else { hi = mid } }
    let (side, time) = stamp(lo)
    return Anchor(index: lo, side: side, time: time, dy: y - line(lo))
  }
  func offset(for a: Anchor) -> CGFloat? {
    var i = a.index
    if i >= placed.count || stamp(i) != (a.side, a.time) {
      guard let match = placed.indices.first(where: { stamp($0) == (a.side, a.time) }) else { return nil }
      i = match
    }
    return line(i) + a.dy
  }

  private func attributed(_ t: Token, first: Bool) -> NSAttributedString {
    let size: CGFloat = wide ? 22 : 19
    switch t {
    case .pause:
      let p = NSMutableParagraphStyle()
      p.minimumLineHeight = 26; p.maximumLineHeight = 26; p.paragraphSpacingBefore = 16; p.paragraphSpacing = 4
      return NSAttributedString(string: (first ? "" : "\n") + " \n", attributes: [.font: Fonts.ns(13, 400), .paragraphStyle: p])
    case .label(let s, let at, let rtl):
      let out = NSMutableAttributedString(string: (first ? "" : "\n") + s.label, attributes: [.font: Fonts.ns(14, 650), .foregroundColor: Theme.voice(s).ns])
      out.append(NSAttributedString(string: "  \(clock(at))\n", attributes: [.font: Fonts.ns(13, 400, tabular: true), .foregroundColor: Theme.muted.ns]))
      let p = NSMutableParagraphStyle()
      p.alignment = rtl ? .right : .left; p.paragraphSpacing = rtl ? 0 : 3; p.paragraphSpacingBefore = 22; p.baseWritingDirection = .leftToRight
      out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: out.length))
      return out
    case .word(_, let w, let gap, let rtl):
      let arabic = hasArabic(w.text) || (rtl && !w.text.contains { $0.isASCII && $0.isLetter })
      let p = NSMutableParagraphStyle()
      p.baseWritingDirection = rtl ? .rightToLeft : .leftToRight; p.alignment = .natural
      p.minimumLineHeight = rtl ? size * 2.1 : size * 1.62; p.maximumLineHeight = p.minimumLineHeight
      p.paragraphSpacing = 8
      return NSAttributedString(string: gap + w.text, attributes: [
        .font: arabic ? Fonts.ns(size * 1.08, 430, arabic: true) : Fonts.ns(size, 400), .foregroundColor: Theme.ink.ns, .paragraphStyle: p,
        .baselineOffset: rtl ? size * 0.28 : size * 0.16])
    }
  }

  // ---- words take ink: from the colour of the voice to that of the text ----
  private func beat() {
    guard clockwork == nil else { return }
    // every step costs a copy of the visible text: enough of them for a soft change, no more
    clockwork = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
  }
  private func step() {
    let scheme: ColorScheme = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    let now = Date(), length = textStorage!.length
    settling.removeAll { item in
      guard NSMaxRange(item.range) <= length else { return true }
      let k = min(1, max(0, now.timeIntervalSince(item.from) / 0.7 - 0.3) / 0.7), ease = 1 - pow(1 - k, 3)
      if k >= 1 { marks.removeTemporaryAttribute(.foregroundColor, forCharacterRange: item.range); return true }
      marks.addTemporaryAttribute(.foregroundColor, value: (fromFile ? Theme.muted : Theme.voice(item.speaker)).rgb(scheme).mix(Theme.ink.rgb(scheme), ease).ns, forCharacterRange: item.range)
      return false
    }
    var moving = !settling.isEmpty
    for i in marks.marks.indices {
      let on = marks.marks[i].range == lit.map(wordRange) || marks.marks[i].range == hover.map(wordRange)
      let goal = on ? 1.0 : 0.0, a = marks.marks[i].alpha, next = abs(goal - a) < 0.04 || still ? goal : a + (goal - a) * 0.65
      if next != a { marks.marks[i].alpha = next; moving = true; redraw(marks.marks[i].range) }
    }
    marks.marks.removeAll { $0.alpha == 0 }
    if !moving { clockwork?.invalidate(); clockwork = nil }
  }
  private func redraw(_ r: NSRange) {
    guard NSMaxRange(r) <= textStorage!.length else { return }
    let g = marks.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
    let box = marks.boundingRect(forGlyphRange: g, in: textContainer!).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    setNeedsDisplay(box.insetBy(dx: -6, dy: -6))
  }
  private func mark(_ i: Int, _ tone: Tone) {
    let r = wordRange(i)
    if !marks.marks.contains(where: { $0.range == r }) { marks.marks.append(.init(range: r, tone: tone, alpha: 0.01)) }
    else if let k = marks.marks.firstIndex(where: { $0.range == r }) { marks.marks[k].tone = tone }
    beat()
  }

  private func placeCaret() {
    guard !caret.isHidden else { return }
    let n = textStorage!.length, size: CGFloat = wide ? 22 : 19
    caret.layer?.backgroundColor = Theme.primary.ns.cgColor; caret.layer?.cornerRadius = 1
    var x = textContainerInset.width, y = textContainerInset.height + 4
    if n > 0 {
      let g = marks.glyphIndexForCharacter(at: n - 1), box = marks.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textContainer!)
      let style = textStorage!.attribute(.paragraphStyle, at: n - 1, effectiveRange: nil) as? NSParagraphStyle
      let base = marks.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + marks.location(forGlyphAt: g).y
      x += style?.baseWritingDirection == .rightToLeft ? marks.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil).minX - 6 : box.maxX + 4
      y = textContainerInset.height + base - size * 0.92
    }
    caret.frame = NSRect(x: x, y: y, width: 2, height: size * 1.2)
    if !still, caret.layer?.animation(forKey: "blink") == nil {
      let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 1; a.toValue = 0.15; a.duration = 0.8; a.autoreverses = true; a.repeatCount = .infinity
      a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); caret.layer?.add(a, forKey: "blink")
    } else if still { caret.layer?.removeAllAnimations() }
  }

  // ---- playing from a word ----
  private func wordRange(_ i: Int) -> NSRange {
    guard i < placed.count, case .word(_, _, let g, _) = placed[i].token else { return NSRange(location: 0, length: 0) }
    let n = g.utf16.count
    return NSRange(location: placed[i].range.location + n, length: placed[i].range.length - n)
  }
  private func word(at char: Int) -> Int? {
    var lo = 0, hi = placed.count - 1
    while lo <= hi {
      let m = (lo + hi) / 2, r = placed[m].range
      if char < r.location { hi = m - 1 } else if char >= NSMaxRange(r) { lo = m + 1 } else { if case .word = placed[m].token { return m }; return nil }
    }
    return nil
  }
  private func word(under event: NSEvent) -> Int? {
    guard playable, textStorage!.length > 0 else { return nil }
    let p = convert(event.locationInWindow, from: nil), q = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
    let g = marks.glyphIndex(for: q, in: textContainer!)
    guard marks.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textContainer!).insetBy(dx: -3, dy: 0).contains(q) else { return nil }
    return word(at: marks.characterIndexForGlyph(at: g))
  }
  private func light(_ t: Double?) {
    var best: Int?
    if let t { var at = -1.0; for (i, p) in placed.enumerated() { if case .word(_, let w, _, _) = p.token, w.start <= t, w.start >= at { best = i; at = w.start } } }
    guard best != lit else { return }
    lit = best
    if let best { mark(best, Theme.lit); if window?.isVisible == true { keepInView(wordRange(best)) } } else { beat() }
  }
  private func keepInView(_ r: NSRange) {
    let g = marks.glyphRange(forCharacterRange: r, actualCharacterRange: nil), box = marks.boundingRect(forGlyphRange: g, in: textContainer!)
    if !visibleRect.intersection(scroll.map { convert($0.open, from: $0) } ?? visibleRect).insetBy(dx: 0, dy: 40).intersects(box) { scrollToVisible(box.insetBy(dx: 0, dy: -120)) }
  }
  /// From the selection, for the keyboard and the menu.
  func playSelection() { if playable, let i = word(at: selectedRange().location), case .word(_, let w, _, _) = placed[i].token { player.play(from: w.start) } }

  override func setSelectedRange(_ range: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
    if stillSelecting, range.length > 0, range.location < selectedRange().location {
      (enclosingScrollView as? TranscriptScroll)?.readingUpward()
    }
    super.setSelectedRange(range, affinity: affinity, stillSelecting: stillSelecting)
  }
  private var scroll: TranscriptScroll? { enclosingScrollView as? TranscriptScroll }
  func refreshPointer() {
    point(nil); refreshFlags()
    updateTrackingAreas()
    window?.invalidateCursorRects(for: self)
  }
  override func resetCursorRects() {
    guard let scroll, !scroll.covered else { return }
    let area = visibleRect.intersection(convert(scroll.open, from: scroll)), cut = area.intersection(convert(scroll.toast, from: nil))
    guard !cut.isEmpty else { return area == visibleRect ? super.resetCursorRects() : addCursorRect(area, cursor: .iBeam) }
    // A toast can stay until dismissed. Keep the exposed text selectable.
    for rect in [
      CGRect(x: area.minX, y: area.minY, width: area.width, height: cut.minY - area.minY),
      CGRect(x: area.minX, y: cut.maxY, width: area.width, height: area.maxY - cut.maxY),
      CGRect(x: area.minX, y: cut.minY, width: cut.minX - area.minX, height: cut.height),
      CGRect(x: cut.maxX, y: cut.minY, width: area.maxX - cut.maxX, height: cut.height)
    ] where !rect.isEmpty { addCursorRect(rect, cursor: .iBeam) }
  }
  private func accepts(_ event: NSEvent) -> Bool {
    guard let scroll, !scroll.covered, !scroll.toast.contains(event.locationInWindow) else { return false }
    return visibleRect.contains(convert(event.locationInWindow, from: nil)) && scroll.open.contains(scroll.convert(event.locationInWindow, from: nil))
  }
  override func mouseDown(with event: NSEvent) {
    guard accepts(event) else { return }
    let i = word(under: event)
    super.mouseDown(with: event)  // returns when the button is released
    if event.clickCount == 1, selectedRange().length == 0, let i, case .word(_, let w, _, _) = placed[i].token { player.play(from: w.start) }
  }
  override func keyDown(with event: NSEvent) { if event.keyCode == 36 { playSelection() } else { super.keyDown(with: event) } }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for a in trackingAreas where a.owner === self && a.userInfo?["words"] != nil { removeTrackingArea(a) }
    guard scroll?.covered == false else { return }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["words": true]))
  }
  override func cursorUpdate(with event: NSEvent) { if accepts(event) { super.cursorUpdate(with: event) } }
  override func mouseMoved(with event: NSEvent) {
    guard accepts(event) else { return point(nil) }
    super.mouseMoved(with: event); point(word(under: event))
  }
  override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); point(nil) }
  private func point(_ i: Int?) {
    guard i != hover else { return }
    hover = i
    if let i, i != lit { mark(i, Theme.accent) } else { beat() }
  }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); if !caret.isHidden { placeCaret() } }
}
