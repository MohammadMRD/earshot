import SwiftUI

struct AttentionCard: View {
  let notice: Notice, app: AppModel, close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Mark().frame(width: 24)
        Text("Earshot").font(.ui(15, 650))
        Spacer()
        Button(action: close) { Icon.x.view() }
          .buttonStyle(Pill(icon: true)).accessibilityLabel("Dismiss message")
      }
      Text(notice.text).font(.ui(15)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.trailing, 10)
      if notice.call != nil { LanguageMenu(card: true).environmentObject(app).fixedSize() }
      if !notice.actions.isEmpty {
        let buttons = ForEach(Array(notice.actions.enumerated()), id: \.offset) { i, action in
          Button(action.0, action: action.1).buttonStyle(Pill(kind: i == 0 ? .filled : .ghost))
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: notice.call == nil ? 4 : 0) { buttons }.fixedSize()
          VStack(alignment: .leading, spacing: 4) { buttons }
        }.padding(.top, 4)
      }
    }
    .foregroundStyle(Theme.ink.color).padding(.leading, 18).padding(.trailing, 10).padding(.top, 8).padding(.bottom, 16)
    .frame(width: 360).modifier(FloatingCard(radius: 20))
    .fixedSize().padding(glass.enabled ? Self.room : 0)
  }
  static let room: CGFloat = 28  // around the glass, for its shadow
  private var glass = GlassPreference()
  init(notice: Notice, app: AppModel, close: @escaping () -> Void) { self.notice = notice; self.app = app; self.close = close }
}

final class AttentionWindow: NSPanel {
  private final class Hosting: NSHostingView<AttentionCard> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    level = .statusBar; collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    isOpaque = false; backgroundColor = .clear; hasShadow = true; hidesOnDeactivate = false; isReleasedWhenClosed = false; animationBehavior = .none
  }
  func show(_ notice: Notice, _ app: AppModel, close: @escaping () -> Void) {
    guard let screen = NSScreen.main?.visibleFrame else { return }
    let view = Hosting(rootView: AttentionCard(notice: notice, app: app, close: close)), room = GlassPreference.now ? AttentionCard.room : 0
    hasShadow = room == 0  // glass brings its own, and macOS would frame that one with a line
    contentView = view
    let size = view.fittingSize
    setFrame(NSRect(x: screen.maxX - size.width - 16 + room, y: screen.maxY - size.height - 12 + room, width: size.width, height: size.height), display: true)
    if Launch.has("--check") || Launch.shots != nil { return }
    alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
    orderFrontRegardless()
    animator().alphaValue = 1
  }
}
