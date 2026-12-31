import SwiftUI
import EarshotCore

// Sea mist and vermilion by day, deep water and ember by night. The same values as src/index.css.
struct RGB {
  var r: Double, g: Double, b: Double
  init(_ hex: Int) { r = Double(hex >> 16 & 255) / 255; g = Double(hex >> 8 & 255) / 255; b = Double(hex & 255) / 255 }
  func mix(_ o: RGB, _ k: Double) -> RGB { var c = self; c.r += (o.r - r) * k; c.g += (o.g - g) * k; c.b += (o.b - b) * k; return c }
  func color(_ a: Double = 1) -> Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
  var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

struct Tone {
  let light: RGB, dark: RGB
  let ns: NSColor, color: Color  // made once: views ask for them all the time
  init(_ l: Int, _ d: Int, _ la: Double = 1, _ da: Double = 1) {
    let light = RGB(l), dark = RGB(d)
    self.light = light; self.dark = dark
    ns = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark.ns.withAlphaComponent(da) : light.ns.withAlphaComponent(la) }
    color = Color(nsColor: ns)
  }
  func rgb(_ s: ColorScheme) -> RGB { s == .dark ? dark : light }
}

enum Theme {
  static let shadow = Color(red: 0, green: 0.12, blue: 0.1)
  static let background = Tone(0xeff4f2, 0x071614), ink = Tone(0x0c2623, 0xe4f0ed), card = Tone(0xffffff, 0x0e2320)
  static let primary = Tone(0xcf3a14, 0xff7a56), onPrimary = Tone(0xffffff, 0x2a0b02)
  static let secondary = Tone(0xdfe9e6, 0x12302b), accent = Tone(0xdfe9e6, 0x173b35)
  static let danger = Tone(0xb32c0c, 0xff9a7d), border = Tone(0xcddad6, 0x1c3b36), string = Tone(0x0d5a53, 0x7fd6c7), lit = Tone(0xffd98f, 0x7a4a00)
  static let sea = Tone(0x9fe3d3, 0x7fd6c7), ember = Tone(0xffc9b0, 0xff7a56)  // the lights behind the glass
  static let muted = GlassPreference.now ? Tone(0x425d58, 0xa8c6c0) : Tone(0x4a6561, 0x93b3ad)  // stronger where something shines through
  /// Me is the vermilion voice, Others the petrol one: in the string, in labels, and in words as they settle.
  static func voice(_ s: Speaker) -> Tone { s == .me ? danger : string }

  static let key = Animation.spring(response: 0.31, dampingFraction: 0.73)
  static let sink = Animation.spring(response: 0.48, dampingFraction: 0.92)
  static let panel = Animation.spring(response: 0.34, dampingFraction: 0.96)
  static let row = Animation.spring(response: 0.33, dampingFraction: 0.88)
}

struct GlassPreference: DynamicProperty {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorSchemeContrast) private var contrast

  var enabled: Bool {
    if #available(macOS 26, *) { return !opaque && contrast == .standard }
    return false
  }
  /// The same, for windows.
  static var now: Bool {
    guard #available(macOS 26, *) else { return false }
    return !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
  }
}

/// Set for everything that lies on a sheet of glass: it gets fills that let the glass show, never glass of its own.
private struct OnGlass: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var onGlass: Bool { get { self[OnGlass.self] } set { self[OnGlass.self] = newValue } } }

/// A sheet of glass on macOS 26, nothing otherwise. The wash keeps the words on it readable, the rim keeps its edge in sight.
struct Sheet<S: InsettableShape>: ViewModifier {
  let shape: S
  var wash = Glass.wash, interactive = false
  private var glass = GlassPreference()
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var still

  func body(content: Content) -> some View {
    if #available(macOS 26, *), glass.enabled {
      let dark = scheme == .dark
      content.environment(\.onGlass, true)
        .background(wash.color, in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.34 : 0.9), .white.opacity(dark ? 0.08 : 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1).allowsHitTesting(false))
        .glassEffect(.regular.interactive(interactive && !still), in: shape)
    } else { content }
  }
}
enum Glass {
  static let wash = Tone(0xffffff, 0x7fd6c7, 0.12, 0.09), firm = Tone(0xffffff, 0x12302b, 0.5, 0.5)
  /// How far everything beside an open panel or question goes out of focus. 0 turns it off.
  static let haze: CGFloat = 3.5
}

/// What the glass has to play with: a still field of light. It moves nothing and costs nothing.
struct Depth: View {
  let blank: Bool, height: CGFloat
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let dark = scheme == .dark
    ZStack {
      Theme.background.color
      light(Theme.sea, dark ? 0.36 : 0.85, x: 0.05, y: 0.95, 640)
      light(Theme.ember, dark ? 0.26 : 0.8, x: 0.95, y: 0.9, 540)
      light(Theme.sea, dark ? 0.32 : 0.75, x: 0.9, y: 0.05, 540)
      if blank {  // before there is text: sound, spreading from the key
        Canvas { g, s in
          for i in 1..<7 {
            let r = 40 + Double(i * i) * 24 + Double(i) * 40, box = CGRect(x: s.width / 2 - r, y: height * 0.89 - 126 - r, width: 2 * r, height: 2 * r)
            g.fill(Path(ellipseIn: box), with: .color(.white.opacity(dark ? 0.012 : 0.07)))
            g.stroke(Path(ellipseIn: box), with: .color(.white.opacity(dark ? 0.09 : 0.6)), lineWidth: 1)
          }
        }
        .transition(.opacity)
      }
    }
  }
  private func light(_ tone: Tone, _ strength: Double, x: Double, y: Double, _ reach: CGFloat) -> some View {
    RadialGradient(colors: [tone.color.opacity(strength), .clear], center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: reach)
  }
}

/// Over other apps: a firmer wash, because nobody knows what lies behind.
struct FloatingCard: ViewModifier {
  let radius: CGFloat
  var dictating = false
  private var glass = GlassPreference()

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius)
    if glass.enabled {
      content.clipShape(shape).modifier(Sheet(shape: shape, wash: Glass.firm))
    } else if dictating {
      content.background(Theme.card.color, in: shape).clipShape(shape)
        .overlay(shape.strokeBorder(Theme.border.color.opacity(0.7), lineWidth: 1))
        .shadow(color: Theme.shadow.opacity(0.35), radius: 18, y: 10)
    } else {
      content.background(Theme.card.color, in: shape)
        .overlay(shape.strokeBorder(Theme.border.color, lineWidth: 1))
    }
  }
}

/// Onest, and Vazirmatn for Arabic script: variable fonts, so any weight, each falling back to the other.
enum Fonts {
  static func register() {
    let urls = ["Onest", "Vazirmatn"].compactMap { Bundle.main.url(forResource: $0, withExtension: "ttf", subdirectory: "Fonts") }
    for u in urls { CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil) }
  }
  private static var cache = [String: NSFont]()
  static func ns(_ size: CGFloat, _ weight: Int = 400, arabic: Bool = false, tabular: Bool = false) -> NSFont {
    let id = "\(size) \(weight) \(arabic) \(tabular)"
    if let f = cache[id] { return f }
    func face(_ family: String) -> NSFontDescriptor {
      NSFontDescriptor(fontAttributes: [.family: family, .variation: [NSNumber(value: 0x77676874): weight]])  // 'wght'
    }
    var d = face(arabic ? "Vazirmatn" : "Onest").addingAttributes([.cascadeList: [face(arabic ? "Onest" : "Vazirmatn")]])
    if tabular { d = d.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector]]]) }
    let f = NSFont(descriptor: d, size: size) ?? .systemFont(ofSize: size)
    cache[id] = f
    return f
  }
}
extension Font {
  static func ui(_ size: CGFloat, _ weight: Int = 400, tabular: Bool = false) -> Font { Font(Fonts.ns(size, weight, tabular: tabular) as CTFont) }
}
func hasArabic(_ s: String) -> Bool { s.unicodeScalars.contains { (0x600...0x6ff).contains($0.value) || (0x750...0x77f).contains($0.value) || (0xfb50...0xfeff).contains($0.value) } }

/// The one button shape: a capsule, quiet until pointed at.
struct Pill: ButtonStyle {
  enum Kind { case ghost, soft, filled, danger }
  var kind = Kind.ghost, tint: Color? = nil, icon = false
  func makeBody(configuration c: Configuration) -> some View { Face(c: c, kind: kind, tint: tint, icon: icon) }
  private struct Face: View {
    let c: Configuration, kind: Kind, tint: Color?, icon: Bool
    @State private var over = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.onGlass) private var onGlass
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
      c.label
        .font(.ui(14, 500)).labelStyle(.tight)
        .foregroundStyle(kind == .filled || kind == .danger ? Theme.onPrimary.color : tint ?? Theme.ink.color)
        .padding(.horizontal, icon ? 0 : 13).frame(minWidth: icon ? 34 : 0, minHeight: 34)
        .background(fill, in: Capsule()).contentShape(Capsule())
        .opacity(enabled ? 1 : 0.45)
        .scaleEffect(c.isPressed && !still ? 0.96 : 1)
        .animation(.easeOut(duration: 0.15), value: over).animation(Theme.key, value: c.isPressed)
        .onHover { over = $0 && enabled }
    }
    private var fill: Color {
      switch kind {
      case .ghost: !enabled || !over ? .clear : onGlass ? Theme.ink.color.opacity(0.1) : Theme.accent.color
      case .soft where onGlass: Theme.ink.color.opacity(enabled && over ? 0.16 : 0.09)
      case .soft: enabled && over ? Theme.border.color : Theme.secondary.color
      case .danger: Theme.danger.color.opacity(over ? 0.88 : 1)
      case .filled: Theme.primary.color.opacity(over ? 0.88 : 1)
      }
    }
  }
}
struct TightLabel: LabelStyle {
  func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 6) { c.icon; c.title.lineLimit(1) } }
}
extension LabelStyle where Self == TightLabel { static var tight: TightLabel { TightLabel() } }

/// Letters swap one after another when a short label changes.
struct Swap: View {
  let text: String
  @Environment(\.accessibilityReduceMotion) private var still
  var body: some View {
    ZStack {
      HStack(spacing: 0) {
        ForEach(Array(text.enumerated()), id: \.offset) { i, c in
          Text(String(c)).transition(.identity).modifier(Rise(delay: still ? 0 : Double(i) * 0.018, still: still))
        }
      }
      .id(text).transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.1))))
    }
    .accessibilityElement().accessibilityLabel(text)
  }
}
struct Rise: ViewModifier {
  var delay = 0.0, still = false, by = 8.0
  @State private var up = Launch.shots != nil && Launch.has("--check")
  func body(content: Content) -> some View {
    content.opacity(up ? 1 : 0).offset(y: up || still ? 0 : by)
      .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.75).delay(delay)) { up = true } }
  }
}
/// Headlines come into focus from slightly below.
struct FocusIn: ViewModifier {
  @State private var here = Launch.shots != nil && Launch.has("--check")
  @Environment(\.accessibilityReduceMotion) private var still
  func body(content: Content) -> some View {
    content.opacity(here ? 1 : 0).blur(radius: here || still ? 0 : 6).offset(y: here || still ? 0 : 16)
      .onAppear { withAnimation(.easeOut(duration: 0.55)) { here = true } }
  }
}
struct Shiny: View {
  let text: String
  @Environment(\.accessibilityReduceMotion) private var still
  @State private var on = false
  var body: some View {
    Text(text).foregroundStyle(Theme.muted.color)
      .overlay { if !still {
        LinearGradient(colors: [.clear, Theme.ink.color, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 60)
          .offset(x: on ? 90 : -90).animation(.linear(duration: 1.6).repeatForever(autoreverses: false), value: on).mask(Text(text))
      } }
      .onAppear { on = true }
  }
}

/// A switch in the app's own colours.
struct Lever: ToggleStyle {
  func makeBody(configuration c: Configuration) -> some View {
    Button { c.isOn.toggle() } label: {
      Capsule().fill(c.isOn ? Theme.string.color : Theme.muted.color.opacity(0.45)).frame(width: 44, height: 26)
        .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(Theme.card.color).padding(3) }.animation(Theme.key, value: c.isOn)
    }
    .buttonStyle(.plain).accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
  }
}
