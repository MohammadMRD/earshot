import SwiftUI
import EarshotCore

/// The recording waveform. Flat and still when idle. While recording, the voice leaves the key and travels to
/// the edges; in a call Others go left and Me goes right, each in its own colour. While the app works, small waves run
/// inwards; for files and downloads it fills left to right. The rings of the key are drawn here too, so that nothing
/// but this canvas changes with the level.
@MainActor final class StringMotion: ObservableObject {
  enum Mode: Equatable { case idle, live(call: Bool), busy, progress(Double) }
  @Published private(set) var awake = false
  @Published private(set) var redraw = 0
  @Published var slow = false  // out of focus behind a panel, where every picture is also blurred
  var mode = Mode.idle { didSet { if mode != oldValue { wake() } } }
  var still = false { didSet { if still != oldValue { hist = Self.flat; env = [0, 0]; busy = 0; mix = 0; wake() } } }
  var visible = true { didSet { if visible != oldValue { visible ? wake() : (awake = false) } } }
  var muted = false { didSet {
    if muted { target[0] = 0; hist[0] = Self.flat[0]; env[0] = 0; redraw += 1 }
  } }
  private var target = [0.0, 0.0]  // me, others

  static let step = 1.0 / 60, speed = 340.0, span = 240, flat = [[Double]](repeating: Array(repeating: 0, count: span), count: 2)
  private var hist = flat, head = 0, env = [0.0, 0.0], swing = 0.0, busy = 0.0, mix = 0.0, two = 0.0, fill = 0.0, shown = 0.0
  private var t = 0.0, debt = 0.0, last: Date?, width = 1000.0

  func level(_ s: Speaker, _ rms: Float) {
    let v = min(1, max(0, Double(rms)).squareRoot() * 1.7), i = s == .me ? 0 : 1
    let changed = Int(v * 60) != Int(target[i] * 60)
    target[i] = v
    if still, changed, visible { redraw += 1 }
  }
  /// One soft swing: something just finished.
  func pluck() { swing = 0.5; wake() }
  func wake() {
    guard visible else { return }
    if still { redraw += 1 } else if !awake { last = nil; awake = true }
  }

  func advance(to now: Date) {
    if still { settle(); return }
    guard awake else { return }
    debt = min(0.1, debt + (last.map { now.timeIntervalSince($0) } ?? Self.step)); last = now
    while debt >= Self.step { tick(); debt -= Self.step }
    let seen = min(Self.span, Int(width / 2 / Self.speed / Self.step) + 2)
    let loud = (0..<seen).contains { i in hist[0][(head + i) % Self.span] > 0.004 || hist[1][(head + i) % Self.span] > 0.004 }
    if mode == .idle, !loud, swing < 0.01, busy < 0.01, mix < 0.01, fill < 0.01 {
      env = [0, 0]; hist = Self.flat; busy = 0; mix = 0; fill = 0
      DispatchQueue.main.async { if self.mode == .idle, self.swing < 0.01 { self.awake = false } }
    }
  }
  private func tick() {  // fixed step: the same motion on every display
    t += Self.step
    var live = false, call = false, to: Double?
    switch mode { case .live(let c): live = true; call = c; case .progress(let p): to = p; default: break }
    swing *= 0.95
    head = (head + Self.span - 1) % Self.span
    for i in 0..<2 {
      let goal = max(swing, live ? target[call ? i : 0] : 0)
      env[i] += (goal - env[i]) * (goal > env[i] ? (swing > 0.02 ? 0.1 : 0.2) : 0.09)
      hist[i][head] = env[i]
    }
    busy += ((mode == .busy ? 1 : 0) - busy) * 0.08
    mix += ((live ? 1 : 0) - mix) * 0.08
    if live { two += ((call ? 1 : 0) - two) * 0.08 }
    fill += ((to != nil ? 1 : 0) - fill) * 0.1
    if let to { shown += (to - shown) * 0.12 } else if fill < 0.02 { shown = 0 }
  }
  private func settle() {  // reduced motion: no waves, only a level bar and a progress line
    swing = 0
    if case .live(let call) = mode { env = [target[0], call ? target[1] : target[0]]; two = call ? 1 : 0; mix = 1 } else { env = [0, 0]; mix = 0 }
    if case .progress(let p) = mode { shown = p; fill = 1 } else { fill = 0 }
  }

  func draw(_ g: inout GraphicsContext, _ size: CGSize, _ scheme: ColorScheme, rings: Bool, open: Bool, clearing: Double, gap: Double? = nil) {
    let w = size.width, h = size.height, mid = h / 2, cx = w / 2
    width = w
    let line = Theme.string.rgb(scheme), voice = Theme.primary.rgb(scheme)
    // left half is Others in a call; otherwise both halves are the same voice
    func paint(_ a: Double) -> GraphicsContext.Shading {
      let right = line.mix(voice, mix), left = line.mix(voice, mix * (1 - two)), far = line.mix(voice, mix * two * 0.75)
      return .linearGradient(Gradient(stops: [
        .init(color: line.color(0), location: 0), .init(color: line.color(a * 0.7), location: 0.1),
        .init(color: left.color(a), location: 0.499), .init(color: right.color(a), location: 0.501),
        .init(color: far.color(a * 0.7), location: 0.9), .init(color: far.color(0), location: 1)]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
    }
    let all = g
    // the string ends at the buttons that sit on it, and goes on behind them
    for x in gap.map({ [cx - $0, cx + $0] }) ?? [] { g.clip(to: Path(ellipseIn: CGRect(x: x - 25, y: mid - 25, width: 50, height: 50)), options: .inverse) }
    if still {
      g.stroke(Path { $0.move(to: CGPoint(x: 0, y: mid)); $0.addLine(to: CGPoint(x: w, y: mid)) }, with: paint(0.7), lineWidth: 1.5)
      for (i, dir) in [(0, 1.0), (1, -1.0)] where env[i] > 0.01 {
        g.stroke(Path { $0.move(to: CGPoint(x: cx, y: mid)); $0.addLine(to: CGPoint(x: cx + dir * env[i] * cx, y: mid)) },
                 with: .color((i == 1 && two > 0.5 ? line : voice).color(0.9)), lineWidth: 6)
      }
    } else {
      let wavy = env.max()! > 0.004 || busy > 0.01 || hist.contains { $0.contains { $0 > 0.004 } }
      let q = 2 * Double.pi / 170
      for k in 0..<(wavy ? 5 : 1) {
        let side = wavy ? Double(k - 2) / 2 : 0
        var p = Path()
        var x = 0.0
        while x <= w + 3 {
          let d = abs(x - cx), dir = x < cx ? -1.0 : 1.0
          let free = min(1, max(0, (d - clearing) / 70)), ease = free * free * (3 - 2 * free)
          let past = hist[x < cx ? 1 : 0][(head + min(Self.span - 1, Int(d / Self.speed / Self.step))) % Self.span]
          let a = past * ease * (1 - 0.3 * d / cx) * h * 0.44, wave = q * (d - Self.speed * t)
          let y = muted && dir > 0 ? 0 : a * (side * sin(wave) + 0.55 * (1 - abs(side)) * sin(wave * 1.7 + 1)) + busy * ease * 7 * side * sin(q * 1.6 * (d + Self.speed * 0.8 * t))
          let pt = CGPoint(x: x, y: mid + dir * y)
          if x == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
          x += wavy ? 3 : w + 3
        }
        g.stroke(p, with: paint(wavy ? 0.95 - abs(side) * 0.5 : 0.8), style: StrokeStyle(lineWidth: side == 0 ? 1.75 : 1.25, lineJoin: .round))
      }
    }
    g = all
    if fill > 0.01 {
      let from = w * 0.04, tip = from + w * 0.92 * shown
      var p = Path(), x = from
      p.move(to: CGPoint(x: from, y: mid))
      while x < tip {
        let y = still ? 0 : 6 * exp(-pow((tip - x) / 40, 2)) * sin((x - t * 220) / 9) * min(1, (tip - x) / 14)
        p.addLine(to: CGPoint(x: x, y: mid + y)); x += 3
      }
      p.addLine(to: CGPoint(x: tip, y: mid))
      g.stroke(p, with: .color(voice.color(fill)), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
      g.fill(Path(ellipseIn: CGRect(x: tip - 4.5, y: mid - 4.5, width: 9, height: 9)), with: .color(voice.color(fill)))
    }
    if rings {
      let e = still ? 0 : env.max()!, lead = two > 0.5 && env[1] > env[0] ? line : voice
      func disc(_ r: Double) -> Path { Path(ellipseIn: CGRect(x: cx - r, y: mid - r, width: 2 * r, height: 2 * r)) }
      g.fill(disc(44 * (1 + e * 0.62)), with: .color(lead.color(0.2)))
      let bezel = disc(52 * (1 + e * 0.16))
      if !open { g.fill(bezel, with: .color(Theme.background.rgb(scheme).color())) }
      g.stroke(bezel, with: .color(line.color(0.25)), lineWidth: 1)
    }
  }
}

/// In a hosting view of its own: otherwise SwiftUI would walk the whole window's view tree for every frame.
struct SoundString: NSViewRepresentable {
  let motion: StringMotion, rings: Bool
  var open = false  // on glass, the string goes on inside the ring
  var clearing: Double? = nil  // half the width of what sits on the string
  var gap: Double? = nil  // where more buttons sit on it, this far left and right of the middle
  private var canvas: StringCanvas { StringCanvas(motion: motion, rings: rings, open: open, clearing: clearing ?? (rings ? 46 : 100), gap: gap) }
  func makeNSView(context: Context) -> NSHostingView<StringCanvas> {
    let v = Quiet(rootView: canvas)
    v.sizingOptions = []; v.setAccessibilityElement(false)
    return v
  }
  func updateNSView(_ v: NSHostingView<StringCanvas>, context: Context) { if v.rootView.rings != rings || v.rootView.open != open || v.rootView.clearing != canvas.clearing || v.rootView.gap != gap { v.rootView = canvas } }
  private final class Quiet: NSHostingView<StringCanvas> { override func hitTest(_ p: NSPoint) -> NSView? { nil } }  // clicks go to the key
}
struct StringCanvas: View {
  @ObservedObject var motion: StringMotion
  let rings: Bool, open: Bool, clearing: Double, gap: Double?
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    TimelineView(.animation(minimumInterval: motion.slow ? 1.0 / 15 : StringMotion.step, paused: !motion.awake)) { time in
      Canvas { g, size in
        motion.advance(to: time.date)
        motion.draw(&g, size, scheme, rings: rings, open: open, clearing: clearing, gap: gap)
      }
    }
    .accessibilityHidden(true).ignoresSafeArea()
  }
}
