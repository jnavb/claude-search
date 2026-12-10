import AppKit
import SwiftUI

final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  static func make() -> KeyPanel {
    let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                     backing: .buffered, defer: false)
    p.isFloatingPanel = true
    p.level = .modalPanel
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.backgroundColor = .clear
    p.isOpaque = false
    p.hasShadow = true
    p.hidesOnDeactivate = false
    return p
  }
}

func screenUnderMouse() -> NSScreen {
  NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
}

/// Hosting view that reports when its SwiftUI content changes size.
final class SizingHost<V: View>: NSHostingView<V> {
  var onSizeChange: (() -> Void)?
  override func invalidateIntrinsicContentSize() {
    super.invalidateIntrinsicContentSize()
    DispatchQueue.main.async { [weak self] in self?.onSizeChange?() }
  }
}

/// The Spotlight-style search bar: top edge fixed a fifth of the way down the screen, grows downward.
final class SearchPresenter {
  static let shared = SearchPresenter()

  let model = SearchModel()
  private var panel: KeyPanel?
  private var host: SizingHost<SearchView>?
  private var monitor: Any?
  private var resignObserver: Any?
  private var top: CGFloat = 0
  private var screen: NSScreen?

  var isShown: Bool { panel?.isVisible ?? false }

  func toggle() { isShown ? close() : show() }

  func show() {
    if panel == nil { build() }
    guard let p = panel else { return }
    let s = screenUnderMouse()
    screen = s
    top = s.frame.maxY - s.frame.height * 0.2
    model.open()
    layout()
    p.alphaValue = 0
    p.makeKeyAndOrderFront(nil)
    NSAnimationContext.runAnimationGroup { $0.duration = 0.12; p.animator().alphaValue = 1 }
  }

  func close() {
    guard let p = panel, p.isVisible else { return }
    model.cancel()
    NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; p.animator().alphaValue = 0 },
                                         completionHandler: { p.orderOut(nil) })
  }

  private func build() {
    let p = KeyPanel.make()
    let h = SizingHost(rootView: SearchView(m: model))
    h.onSizeChange = { [weak self] in self?.layout() }
    p.contentView = h
    panel = p
    host = h
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      guard let self, e.window === self.panel else { return e }
      return self.handle(e) ? nil : e
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in self?.close() }
  }

  private func layout() {
    guard let p = panel, let h = host, let s = screen else { return }
    let size = h.fittingSize
    p.setFrame(NSRect(x: s.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height),
               display: true)
  }

  private func handle(_ e: NSEvent) -> Bool {
    let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if flags.contains(.control), chars == "n" { model.move(1); return true }
    if flags.contains(.control), chars == "p" { model.move(-1); return true }
    switch e.keyCode {
    case 53: close(); return true
    case 125: model.move(1); return true
    case 126: model.move(-1); return true
    case 36, 76: model.activate(); return true
    default: return false
    }
  }
}

enum Toast {
  private static var panel: NSPanel?

  static func show(_ message: String, caution: Bool = false) {
    DispatchQueue.main.async {
      panel?.orderOut(nil)
      let p = KeyPanel.make()
      p.ignoresMouseEvents = true
      p.level = .statusBar
      p.contentView = NSHostingView(rootView: ToastView(message: message, caution: caution))
      let size = p.contentView!.fittingSize
      let vf = screenUnderMouse().visibleFrame
      p.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.minY + vf.height * 0.16,
                        width: size.width, height: size.height), display: true)
      p.alphaValue = 0
      p.orderFrontRegardless()
      panel = p
      NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
      DispatchQueue.main.asyncAfter(deadline: .now() + (caution ? 3.2 : 1.8)) {
        guard panel === p else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 },
                                             completionHandler: { p.orderOut(nil); if panel === p { panel = nil } })
      }
    }
  }
}

struct ToastView: View {
  let message: String
  let caution: Bool
  var body: some View {
    Text(message)
      .font(Theme.machine(13, .medium))
      .foregroundStyle(caution ? Theme.caution : Theme.ink)
      .lineLimit(2).frame(maxWidth: 520)
      .padding(.horizontal, 18).padding(.vertical, 11)
      .sheet(radius: 11)
      .padding(24)
  }
}
