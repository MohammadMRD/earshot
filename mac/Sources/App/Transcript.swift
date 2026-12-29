import SwiftUI
import EarshotCore

/// The open transcript, kept apart from the rest of the app's state.
@MainActor final class Page: ObservableObject {
  @Published var session: Session?
  @Published var live = false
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
  let still: Bool

  func makeNSView(context: Context) -> TranscriptScroll { TranscriptScroll(player: player) }
  func updateNSView(_ v: TranscriptScroll, context: Context) {
    v.text.still = still
    v.show(page.session, partial: guess.partial, live: page.live)
  }
}

final class TranscriptScroll: NSScrollView {
  let text: WordView
  init(player: Player) {
    text = WordView(player: player)
    super.init(frame: .zero)
    drawsBackground = false; hasVerticalScroller = true; autohidesScrollers = true; scrollerStyle = .overlay
    automaticallyAdjustsContentInsets = false
    documentView = text
    findBarPosition = .aboveContent
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let w = contentSize.width
    if text.frame.width != w { text.setFrameSize(NSSize(width: w, height: text.frame.height)) }
    text.fit(w)
  }
  func show(_ s: Session?, partial: [Speaker: (open: [Word], tail: [Word])], live: Bool) {
    let follow = documentVisibleRect.maxY > text.frame.height - 90
    let fresh = text.show(s, partial: partial, live: live)
    if fresh { scrollTop(live) } else if live, follow { scrollTop(true) }
  }
  private func scrollTop(_ end: Bool) {
    text.layoutManager?.ensureLayout(for: text.textContainer!)
    text.sizeToFit()
    contentView.scroll(to: NSPoint(x: 0, y: end ? max(0, text.frame.height - contentView.bounds.height) : 0))
    reflectScrolledClipView(contentView)
  }
}

/// Draws a soft rounded mark behind the word being played and the one pointed at.
private final class MarkLayout: NSLayoutManager {
  struct Mark { var range: NSRange, tone: Tone, alpha: Double }
  var marks = [Mark]()
  override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
    super.drawBackground(forGlyphRange: glyphs, at: origin)
    guard let box = textContainers.first, let length = textStorage?.length else { return }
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

final class WordView: NSTextView {
  private enum Token: Equatable { case label(Speaker, Double, Bool), word(Speaker, Word, String, Bool) }  // Bool: right to left
  private struct Placed { var token: Token, range: NSRange }

  let player: Player
  var still = false
  private let marks = MarkLayout()
  private var placed = [Placed](), committed = 0, shown: UUID?, wide = true, playable = false
  private var fromFile = false
  private var settling = [(range: NSRange, speaker: Speaker, from: Date)](), clockwork: Timer?
  private var lit: Int?, hover: Int?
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
    if fresh { shown = s?.id; placed = []; settling = []; lit = nil; hover = nil; marks.marks = [] }
    fromFile = s?.kind == .file
    playable = !live && s?.files != nil
    var tokens = [Token](), before: Speaker?, prev: Word?
    let call = s?.kind == .call
    for turn in s?.turns ?? [] {
      let rtl = isRTL(s!.lang(turn.speaker)) || (s!.lang(turn.speaker) == nil && hasArabic(turn.words.prefix(8).map(\.text).joined()))
      if call { tokens.append(.label(turn.speaker, turn.words[0].start, rtl)) }
      prev = nil
      for w in turn.words { tokens.append(.word(turn.speaker, w, gap(prev, w), rtl)); prev = w }
      before = turn.speaker
    }
    var same = 0
    while same < min(tokens.count, placed.count), tokens[same] == placed[same].token { same += 1 }
    let cut = same == 0 ? 0 : NSMaxRange(placed[same - 1].range)
    let add = NSMutableAttributedString()
    placed.removeSubrange(same...)
    for t in tokens[same...] {
      let piece = attributed(t, first: placed.isEmpty)
      placed.append(Placed(token: t, range: NSRange(location: cut + add.length, length: piece.length)))
      add.append(piece)
    }
    let done = cut + add.length
    // the guess so far: grey, its loose end underlined
    let order: [Speaker] = before == .others ? [.others, .me] : [.me, .others]
    var tail = placed.isEmpty
    for sp in order {
      guard live, let p = partial[sp], !(p.open.isEmpty && p.tail.isEmpty) else { continue }
      let rtl = isRTL(s?.lang(sp)) || hasArabic((p.open + p.tail).prefix(8).map(\.text).joined())
      if call, sp != before { add.append(attributed(.label(sp, (p.open.first ?? p.tail[0]).start, rtl), first: tail)); prev = nil }
      for (words, loose) in [(p.open, false), (p.tail, true)] { for w in words {
        let g = gap(prev, w), piece = NSMutableAttributedString(attributedString: attributed(.word(sp, w, g, rtl), first: false))
        piece.addAttribute(.foregroundColor, value: Theme.muted.ns, range: NSRange(location: 0, length: piece.length))
        if loose { piece.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue, .underlineColor: Theme.muted.ns],
                                       range: NSRange(location: g.utf16.count, length: piece.length - g.utf16.count)) }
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
    caret.isHidden = !live
    if live { placeCaret() }
    return fresh
  }

  private func attributed(_ t: Token, first: Bool) -> NSAttributedString {
    let size: CGFloat = wide ? 22 : 19
    switch t {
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
    clockwork = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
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
      let goal = on ? 1.0 : 0.0, a = marks.marks[i].alpha, next = abs(goal - a) < 0.04 || still ? goal : a + (goal - a) * 0.35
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
    if !visibleRect.insetBy(dx: 0, dy: 40).intersects(box) { scrollToVisible(box.insetBy(dx: 0, dy: -120)) }
  }
  /// From the selection, for the keyboard and the menu.
  func playSelection() { if playable, let i = word(at: selectedRange().location), case .word(_, let w, _, _) = placed[i].token { player.play(from: w.start) } }

  override func mouseDown(with event: NSEvent) {
    let i = word(under: event)
    super.mouseDown(with: event)  // returns when the button is released
    if event.clickCount == 1, selectedRange().length == 0, let i, case .word(_, let w, _, _) = placed[i].token { player.play(from: w.start) }
  }
  override func keyDown(with event: NSEvent) { if event.keyCode == 36 { playSelection() } else { super.keyDown(with: event) } }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for a in trackingAreas where a.owner === self && a.userInfo?["words"] != nil { removeTrackingArea(a) }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["words": true]))
  }
  override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); point(word(under: event)) }
  override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); point(nil) }
  private func point(_ i: Int?) {
    guard i != hover else { return }
    hover = i
    if let i, i != lit { mark(i, Theme.accent) } else { beat() }
  }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); if !caret.isHidden { placeCaret() } }
}
