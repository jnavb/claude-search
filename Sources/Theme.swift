import AppKit
import SwiftUI

extension Color {
  init(hex: UInt32, alpha: Double = 1) {
    self.init(nsColor: NSColor(hex: hex, alpha: alpha))
  }

  /// Resolves per appearance: light frosted glass with ink, or deep ink-violet with paper-white text.
  init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
    self.init(nsColor: NSColor(name: nil) { a in
      a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(hex: dark, alpha: darkAlpha) : NSColor(hex: light, alpha: lightAlpha)
    })
  }
}

extension NSColor {
  convenience init(hex: UInt32, alpha: Double = 1) {
    self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
              blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
  }
}

/// Your words are set in the serif; everything the machine says is small sans.
/// The only saturated colour is the highlighter, and it only marks why a session matched.
enum Theme {
  static let ink = Color(light: 0x1D1B29, dark: 0xEEEAE1)
  static let graphite = Color(light: 0x676378, dark: 0xA29DB0)
  static let faint = Color(light: 0x9C98A8, dark: 0x6D6880)
  static let rule = Color(light: 0x1D1B29, dark: 0xEEEAE1, lightAlpha: 0.09, darkAlpha: 0.08)
  static let wash = Color(light: 0x1D1B29, dark: 0xEEEAE1, lightAlpha: 0.055, darkAlpha: 0.06)
  static let paper = Color(light: 0xF6F6FA, dark: 0x1D1A2A, lightAlpha: 0.72, darkAlpha: 0.74)
  static let highlighter = Color(light: 0xFFE14D, dark: 0xF2D54A, lightAlpha: 0.85, darkAlpha: 0.92)
  static let onHighlighter = Color(hex: 0x1D1B29)
  static let open = Color(light: 0x23794A, dark: 0x86D6A3)
  static let caution = Color(light: 0x9A5B00, dark: 0xE8B566)

  static func words(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .serif)
  }
  static func machine(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight)
  }
}

struct VisualEffect: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .popover
    v.blendingMode = .behindWindow
    v.state = .active
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Sheet: ViewModifier {
  var radius: CGFloat = 14
  func body(content: Content) -> some View {
    content
      .background(ZStack { VisualEffect(); Theme.paper })
      .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
  }
}

extension View {
  func sheet(radius: CGFloat = 14) -> some View { modifier(Sheet(radius: radius)) }
}
