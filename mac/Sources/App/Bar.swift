import SwiftUI
import EarshotCore

/// One clock for both surfaces. A silent microphone leaves a flat row of dots.
@MainActor final class Bar: ObservableObject {
  enum Face: String, CaseIterable {
    case idle = "Earshot", starting = "Earshot, starting", live = "Earshot, recording", stopping = "Earshot, finishing"
    case dictating = "Earshot, dictating", file = "Earshot, transcribing", attention = "Earshot needs attention"
  }
  @Published private(set) var image: NSImage?
  private(set) var face = Face.idle
  var muted = false { didSet { if muted != oldValue { update() } } }
  var dictating = false { didSet { if dictating != oldValue { mic = 0; update() } } }
  @Published var unread = false
  var alert = false { didSet { if alert != oldValue { pulse = alert && !still ? 12 : 0; update() } } }
  var still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { didSet { if still != oldValue { update() } } }
  var checkSilence: () -> Void = {}
  private var timer: Timer?, from: Date?, mode = AppModel.Mode.idle, progress = 0, pulse = 0
  private var me: Float = 0, others: Float = 0
  var mic: Float = 0
  private let icon = RecordingIcon()
  var ticking: Bool { timer != nil }
  var dockFace: Face { icon.face }

  func level(_ side: Speaker, _ value: Float) { if side == .me { me = value } else { others = value } }
  func show(_ mode: AppModel.Mode, from: Date?, progress: Double) {
    let percent = Int(progress * 100)
    guard mode != self.mode || mode == .file && self.progress != percent else { return }
    self.mode = mode; self.from = from; self.progress = percent
    if mode != .live { me = 0; others = 0 }
    update()
  }
  private func update() {
    timer?.invalidate(); timer = nil
    face = alert ? .attention : dictating && (mode == .idle || mode == .file) ? .dictating : recordingFace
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
    switch mode { case .idle: .idle; case .starting: .starting; case .live: .live; case .stopping: .stopping; case .file: .file }
  }
  private var last = "", bars = [Int](repeating: 0, count: 5)
  private func tick() {
    let raw = mode == .live ? max(muted ? 0 : me, others) : dictating ? mic : 0
    let level = still ? 0 : Int(min(1, sqrt(max(0, raw - 0.001) * 9)) * 12)
    if level == 0 { bars = [0,0,0,0,0] } else { bars.removeFirst(); bars.append(level) }
    let time = from.map { clock(Date().timeIntervalSince($0)) }
    let label = face == .file ? "\(progress)%" : time ?? ""
    let key = "\(muted) \(face) \(label) \(pulse)" + (face == .live ? "\(bars)" : "")
    if key != last {
      last = key
      image = face == .idle ? nil : Self.draw(face, label, bars, pulse, muted: muted)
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

  static let red = RGB(0xc92d28).ns, amber = RGB(0xffb636).ns
  static func draw(_ state: Face, _ label: String, _ bars: [Int], _ pulse: Int = 0, muted: Bool = false) -> NSImage {
    let size = NSSize(width: 100, height: 18)
    return NSImage(size: size, flipped: false) { rect in
      let urgent = state == .attention
      let color = urgent ? amber.blended(withFraction: (1 - cos(Double(pulse) * .pi / 3)) * 0.19, of: .white)! :
        state == .file ? Theme.string.light.ns : red
      color.setFill(); NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
      let ink: NSColor = urgent ? Theme.ink.light.ns : .white
      ink.setFill()
      let symbol: String
      switch state {
      case .attention: symbol = "!"
      case .starting: symbol = "•••"
      case .stopping: symbol = "▪"
      case .dictating: symbol = "mic.fill"
      case .file: symbol = "doc.fill"
      default: symbol = ""
      }
      func write(_ value: String, _ center: CGFloat, _ font: NSFont) {
        let s = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: ink])
        s.draw(at: NSPoint(x: (center - s.size().width/2).rounded(), y: ((18 - s.size().height)/2).rounded()))
      }
      let x: CGFloat = label.isEmpty ? 50 : 15
      if state == .live {
        for (i, v) in bars.enumerated() {
          let h = CGFloat(v + 2)
          NSBezierPath(roundedRect: NSRect(x: 6 + CGFloat(i)*4, y: 9 - h/2, width: 2.5, height: h), xRadius: 1.25, yRadius: 1.25).fill()
        }
      } else if state == .dictating || state == .file {
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.white]))
        glyph?.draw(in: NSRect(x: x-6, y: 2, width: 12, height: 14))
      } else { write(symbol, x, .systemFont(ofSize: 14, weight: .heavy)) }
      if muted {
        let glyph = NSImage(systemSymbolName: "mic.slash.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [ink]))
        glyph?.draw(in: NSRect(x: 80, y: 2, width: 14, height: 14))
      }
      write(label, muted ? 52 : 59, .monospacedDigitSystemFont(ofSize: label.count > 7 ? 10 : 12, weight: .semibold))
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
      NSColor.black.setFill(); NSBezierPath(roundedRect: NSRect(x: 26, y: 25, width: 76, height: 8), xRadius: 4, yRadius: 4).fill()
      Theme.string.dark.ns.setFill(); NSBezierPath(roundedRect: NSRect(x: 28, y: 27, width: 0.72 * CGFloat(strength), height: 4), xRadius: 2, yRadius: 2).fill()
      return
    }
    if strength > 0 {
      let radius = 19 + CGFloat(strength) * 0.75
      Theme.string.dark.ns.withAlphaComponent(0.65).setStroke()
      let ring = NSBezierPath(ovalIn: NSRect(x: 64-radius, y: 64-radius, width: 2*radius, height: 2*radius))
      ring.lineWidth = 2; ring.stroke()
    }
    let urgent = face == .attention, badge = NSBezierPath(ovalIn: NSRect(x: 94, y: 94, width: 28, height: 28))
    NSColor.white.setStroke(); badge.lineWidth = 5; badge.stroke()
    (urgent ? Bar.amber : Bar.red).setFill(); badge.fill()
    if urgent || face == .starting || face == .stopping {
      let mark = urgent ? "!" : face == .starting ? "…" : "▪"
      let s = NSAttributedString(string: mark, attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .heavy), .foregroundColor: urgent ? Theme.ink.light.ns : NSColor.white])
      s.draw(at: NSPoint(x: 108 - s.size().width/2, y: 108 - s.size().height/2))
    }
  }
}
