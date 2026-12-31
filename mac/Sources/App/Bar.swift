import SwiftUI
import EarshotCore

/// One clock for both surfaces. A silent microphone leaves a flat row of dots.
@MainActor final class Bar: ObservableObject {
  enum Face: String, CaseIterable {
    case idle = "Earshot", starting = "Earshot, starting", live = "Earshot, recording", paused = "Earshot, paused", stopping = "Earshot, finishing"
    case dictating = "Earshot, dictating", file = "Earshot, transcribing", attention = "Earshot needs attention"
  }
  @Published private(set) var image = Bar.ear
  private(set) var face = Face.idle
  var muted = false { didSet { if muted != oldValue { update() } } }
  var resuming = false { didSet { if resuming != oldValue { update() } } }  // the devices are opening again: not paused any more
  var dictating = false { didSet { if dictating != oldValue { mic = 0; update() } } }
  @Published var unread = false
  private(set) var flagged = false  // a moment was marked just now
  private var flagging: Task<Void, Never>?
  func flag() {
    flagging?.cancel(); flagged = true; tick()
    flagging = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { flagged = false; tick() } }
  }
  var alert = false { didSet { if alert != oldValue { pulse = alert && !still ? 12 : 0; update() } } }
  var still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { didSet { if still != oldValue { update() } } }
  var checkSilence: () -> Void = {}
  private var timer: Timer?, mode = AppModel.Mode.idle, progress = 0, pulse = 0
  private var me: Float = 0, others: Float = 0
  var mic: Float = 0
  private let icon = RecordingIcon()
  var ticking: Bool { timer != nil }
  var dockFace: Face { icon.face }

  func level(_ side: Speaker, _ value: Float) { if side == .me { me = value } else { others = value } }
  func show(_ mode: AppModel.Mode, progress: Double) {
    let percent = Int(progress * 100)
    guard mode != self.mode || mode == .file && self.progress != percent else { return }
    self.mode = mode; self.progress = percent
    if mode != .live { me = 0; others = 0 }
    update()
  }
  private func update() {
    timer?.invalidate(); timer = nil
    face = alert ? .attention : dictating && (mode == .idle || mode == .file || mode == .paused) ? .dictating : recordingFace
    if still { pulse = 0 }
    tick()
    if mode == .live || dictating && !still || pulse > 0 {
      let interval = still || alert && pulse == 0 ? 1 : 1.0 / 6
      let t = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
        MainActor.assumeIsolated {
          guard let self else { return timer.invalidate() }
          self.checkSilence()
          guard timer.isValid else { return }
          if self.pulse > 0 {
            self.pulse -= 1
            if self.pulse == 0 { return self.update() }
          }
          self.tick()
        }
      }
      timer = t; RunLoop.main.add(t, forMode: .common)
    }
  }
  private var recordingFace: Face {
    switch mode { case .idle: .idle; case .starting: .starting; case .live: .live; case .paused: resuming ? .starting : .paused; case .stopping: .stopping; case .file: .file }
  }
  private var last = ""
  private func tick() {
    let raw = mode == .live ? max(muted ? 0 : me, others) : dictating ? mic : 0
    let level = still ? 0 : Int(min(1, sqrt(max(0, raw - 0.001) * 9)) * 12)
    // The picture changes with the voice only, never with the clock: the time is in the menu.
    let flagged = flagged && face != .idle
    let key = flagged ? "flag" : "\(muted) \(face) \(pulse) \(still)" + (face == .live ? " \(level)" : "")
    if key != last {
      last = key
      image = face == .idle ? Self.ear : flagged ? Self.draw(face, flagged: true) : Self.draw(face, still ? Self.calm : level, pulse, muted: muted)
    }
    let strength = face == .live || face == .dictating ? level : face == .file ? progress : 0
    if icon.face != face || icon.strength != strength {
      icon.face = face; icon.strength = strength
      let tile = NSApp.dockTile
      if face == .idle { tile.contentView = nil }
      else if tile.contentView !== icon { tile.contentView = icon }
      tile.display()
    }
  }

  static let red = RGB(0xc92d28).ns, amber = RGB(0xffb636).ns, grey = RGB(0x6c7573).ns
  /// The level at which the key is as large as on the app icon. With Reduce Motion it stays so.
  nonisolated static let calm = 10
  /// The app's ear: the string in `box`, and inside it the key as large as the voice is loud, or two bars for a pause.
  nonisolated private static func drawEar(in box: NSRect, _ ink: NSColor, level: Int?) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.saveGState(); defer { c.restoreGState() }
    let k = box.width / 24
    c.translateBy(x: box.minX, y: box.maxY); c.scaleBy(x: k, y: -k)
    c.setStrokeColor(ink.cgColor); c.setFillColor(ink.cgColor); c.setLineWidth(Mark.width); c.setLineCap(.round)
    c.addPath(Mark.string.cgPath); c.strokePath()
    if let level {
      let r = 2.1 + 0.22 * CGFloat(level)
      c.fillEllipse(in: CGRect(x: Mark.key.midX - r, y: Mark.key.midY - r, width: 2 * r, height: 2 * r))
    } else {
      for x in [9.6, 14.0] { c.addPath(CGPath(roundedRect: CGRect(x: x, y: 6.6, width: 2.7, height: 7.8), cornerWidth: 1, cornerHeight: 1, transform: nil)) }
      c.fillPath()
    }
  }
  /// When nothing happens: in the menu bar's own colour, like the icons around it.
  static let ear: NSImage = {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      drawEar(in: NSRect(x: 0.5, y: 0.5, width: 17, height: 17), .black, level: calm); return true
    }
    image.isTemplate = true
    return image
  }()
  /// As narrow as other icons: macOS hides a wide item when the menu bar is nearly full. The time is in the menu.
  static func draw(_ state: Face, _ level: Int = calm, _ pulse: Int = 0, muted: Bool = false, flagged: Bool = false) -> NSImage {
    NSImage(size: NSSize(width: 26, height: 18), flipped: false) { rect in
      let urgent = state == .attention
      let color = urgent ? amber.blended(withFraction: (1 - cos(Double(pulse) * .pi / 3)) * 0.19, of: .white)! :
        state == .file ? Theme.string.light.ns : state == .paused ? grey : red
      color.setFill(); NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
      let ink: NSColor = urgent ? Theme.ink.light.ns : .white
      ink.setFill()
      func symbol(_ name: String, _ box: NSRect) {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [ink]))?.draw(in: box)
      }
      func write(_ value: String) {
        let s = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .heavy), .foregroundColor: ink])
        s.draw(at: NSPoint(x: ((26 - s.size().width) / 2).rounded(), y: ((18 - s.size().height) / 2).rounded()))
      }
      let box = NSRect(x: 6, y: 2, width: 14, height: 14)
      if flagged { symbol("flag.fill", box); return true }
      switch state {
      case .idle: break
      case .attention: write("!")
      case .starting: write("•••")
      case .stopping: write("▪")
      case .dictating: symbol("mic.fill", NSRect(x: 7, y: 2, width: 12, height: 14))
      case .file: symbol("doc.fill", NSRect(x: 7, y: 2, width: 12, height: 14))
      case .paused: drawEar(in: box, ink, level: nil)
      case .live:
        drawEar(in: box, ink, level: level)
        if muted {  // a line through the ear, as through a microphone that is off
          let line = NSBezierPath(); line.move(to: NSPoint(x: 6.5, y: 15.5)); line.line(to: NSPoint(x: 19.5, y: 2.5)); line.lineCapStyle = .round
          color.setStroke(); line.lineWidth = 4; line.stroke()
          ink.setStroke(); line.lineWidth = 1.75; line.stroke()
        }
      }
      return true
    }
  }
}

final class RecordingIcon: NSView {
  var face = Bar.Face.idle, strength = 0
  private static let base = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage!
  override func draw(_ dirtyRect: NSRect) { Self.draw(face, strength, in: bounds) }
  static func draw(_ face: Bar.Face, _ strength: Int, in rect: NSRect) {
    base.draw(in: rect)
    guard face != .idle else { return }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let t = NSAffineTransform(); t.scaleX(by: rect.width / 128, yBy: rect.height / 128); t.concat()
    if face == .file {
      NSColor.black.setFill(); NSBezierPath(roundedRect: NSRect(x: 26, y: 18, width: 76, height: 8), xRadius: 4, yRadius: 4).fill()
      Theme.string.dark.ns.setFill(); NSBezierPath(roundedRect: NSRect(x: 28, y: 20, width: 0.72 * CGFloat(strength), height: 4), xRadius: 2, yRadius: 2).fill()
      return
    }
    if strength > 0 {
      // The key swells within its string.
      let radius = 12 + CGFloat(strength) * 0.3
      let key = NSBezierPath(ovalIn: NSRect(x: 66 - radius, y: 68 - radius, width: 2 * radius, height: 2 * radius))
      NSGradient(colors: [RGB(0xffac73).ns, RGB(0xff7145).ns, RGB(0xec3917).ns])?.draw(in: key, relativeCenterPosition: NSPoint(x: -0.3, y: 0.8))
    }
    let urgent = face == .attention, badge = NSBezierPath(ovalIn: NSRect(x: 94, y: 94, width: 28, height: 28))
    NSColor.white.setStroke(); badge.lineWidth = 5; badge.stroke()
    (urgent ? Bar.amber : face == .paused ? Bar.grey : Bar.red).setFill(); badge.fill()
    if face == .paused {
      NSColor.white.setFill()
      for x in [102.5, 109.5] { NSBezierPath(roundedRect: NSRect(x: x, y: 101.5, width: 4, height: 13), xRadius: 1.5, yRadius: 1.5).fill() }
    }
    if urgent || face == .starting || face == .stopping {
      let mark = urgent ? "!" : face == .starting ? "•••" : "▪"
      let s = NSAttributedString(string: mark, attributes: [.font: NSFont.systemFont(ofSize: face == .starting ? 14 : 22, weight: .heavy), .foregroundColor: urgent ? Theme.ink.light.ns : NSColor.white])
      s.draw(at: NSPoint(x: 108 - s.size().width/2, y: 108 - s.size().height/2))
    }
  }
}
