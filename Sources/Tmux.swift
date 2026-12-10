import AppKit

enum Tmux {
  static var bin: String? { findInPath("tmux") }

  private static func iTerm() -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.googlecode.iterm2" }
  }

  /// Bring iTerm forward and show the pane (same approach as claude-alert's focusTerminal).
  static func focus(pane: String) {
    iTerm()?.activate()
    guard let bin else { return }
    for args in [["switch-client", "-t", pane], ["select-window", "-t", pane], ["select-pane", "-t", pane]] {
      run(bin, args)
    }
  }
}
