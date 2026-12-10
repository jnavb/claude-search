import AppKit
import SwiftUI

// MARK: command line

let args = CommandLine.arguments

func value(after flag: String) -> String? {
  guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
  return args[i + 1]
}

if args.contains("--set-key") {
  var key = value(after: "--set-key")
  if key == nil {
    print("Paste your TypeSafe API key and press Enter:", terminator: " ")
    key = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  guard let key, !key.isEmpty else { print("no key given"); exit(1) }
  print(Keychain.setApiKey(key) ? "saved to Keychain (service ClaudeSearch)" : "failed to save")
  exit(0)
}

if args.contains("--reindex") {
  let t = Date()
  let r = Index.shared.sync()
  print("indexed \(r.changed) changed files, \(r.total) sessions, \(Int(Date().timeIntervalSince(t) * 1000)) ms")
  exit(0)
}

if let q = value(after: "--search") {
  Index.shared.sync()
  let live = Live.scan()
  func show(_ hits: [Hit]) {
    for (i, h) in hits.enumerated() {
      let s = h.session
      let jev = h.jev.map { String(format: " jev=%.2f", $0) } ?? ""
      let tag = h.live != nil ? " [LIVE]" : ""
      print(String(format: "%2d. %@%@%@\n    %@ · %@ · %@ · %@", i + 1, s.title, tag, jev, s.place, s.branch,
                   relativeTime(s.lastDate), s.id))
    }
  }
  print("— keyword —")
  show(Search.keyword(q, live: live, limit: 8))
  if Keychain.apiKey() != nil {
    let done = DispatchSemaphore(value: 0)
    Task {
      let r = await Search.smart(q, live: live)
      print("\n— jev — \(r.timing) present=\(r.present.map { String(format: "%.2f", $0) } ?? "-") \(r.error ?? "")")
      show(Array(r.hits.prefix(8)))
      done.signal()
    }
    done.wait()
  } else {
    print("\n(no TypeSafe key — run --set-key to enable Jev)")
  }
  exit(0)
}

/// Debug: render the panel for a query to a PNG (no blur — ImageRenderer can't draw NSVisualEffectView).
if let out = value(after: "--snapshot") {
  Index.shared.sync()
  let m = SearchModel()
  m.hasKey = Keychain.apiKey() != nil
  m.query = value(after: "--query") ?? ""
  m.hits = Search.keyword(m.query, live: Live.scan())
  m.task?.cancel()
  if let q = value(after: "--query"), !q.isEmpty, Keychain.apiKey() != nil {
    let done = DispatchSemaphore(value: 0)
    let live = Live.scan()
    Task { let r = await Search.smart(q, live: live); m.hits = r.hits; m.present = r.present
      m.jev = r.error.map { .failed($0) } ?? .done(r.timing); done.signal() }
    done.wait()
  }
  m.selected = 0
  let img = MainActor.assumeIsolated { () -> NSImage? in
    _ = NSApplication.shared
    let dark = value(after: "--appearance") == "dark"
    let host = NSHostingView(rootView: SearchView(m: m).background(Color(hex: dark ? 0x3A3F4E : 0xB9C0CE)))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.borderless],
                     backing: .buffered, defer: false)
    w.contentView = host
    host.frame.size = host.fittingSize
    w.setContentSize(host.fittingSize)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    let img = NSImage(size: host.bounds.size)
    img.addRepresentation(rep)
    return img
  }
  if let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
     let png = rep.representation(using: .png, properties: [:]) {
    try? png.write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")
  }
  exit(0)
}

/// Debug: `--eval file.tsv` with lines "idprefix[,idprefix]<TAB>query"; prints where the target ranks.
if let file = value(after: "--eval"), let text = try? String(contentsOfFile: file, encoding: .utf8) {
  Index.shared.sync()
  let live = Live.scan()
  var kwTop1 = 0, jevTop1 = 0, jevTop3 = 0, n = 0
  var presents: [Double] = []
  for line in text.split(separator: "\n") {
    let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { continue }
    let targets = parts[0].split(separator: ",").map(String.init)
    let q = parts[1]
    func rank(_ hits: [Hit]) -> Int? {
      hits.firstIndex { h in targets.contains { h.id.hasPrefix($0) } }.map { $0 + 1 }
    }
    let kw = rank(Search.keyword(q, live: live, limit: 40))
    let done = DispatchSemaphore(value: 0)
    var r = SmartResult(hits: [], present: nil)
    Task { r = await Search.smart(q, live: live); done.signal() }
    done.wait()
    let jr = rank(r.hits)
    let target = r.hits.first { h in targets.contains { h.id.hasPrefix($0) } }
    n += 1
    if kw == 1 { kwTop1 += 1 }
    if jr == 1 { jevTop1 += 1 }
    if let jr, jr <= 3 { jevTop3 += 1 }
    if let p = r.present { presents.append(p) }
    let fmt = { (v: Int?) in v.map { String($0) } ?? "-" }
    print(String(format: "kw %@  jev %@  p=%.2f  present=%.2f  %@%@", fmt(kw).padding(toLength: 2, withPad: " ", startingAt: 0),
                 fmt(jr).padding(toLength: 2, withPad: " ", startingAt: 0), target?.jev ?? 0, r.present ?? -1, q,
                 r.error.map { "  [\($0)]" } ?? ""))
  }
  let avg = presents.isEmpty ? 0 : presents.reduce(0, +) / Double(presents.count)
  print("\nkeyword top1 \(kwTop1)/\(n)   jev top1 \(jevTop1)/\(n)   jev top3 \(jevTop3)/\(n)   " +
        "mean present \(String(format: "%.2f", avg))   present<0.3: \(presents.filter { $0 < 0.3 }.count)")
  exit(0)
}

// MARK: app

final class AppDelegate: NSObject, NSApplicationDelegate {
  private var statusItem: NSStatusItem!

  func applicationWillFinishLaunching(_ n: Notification) {
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(handleURL(_:reply:)),
      forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
  }

  func applicationDidFinishLaunching(_ n: Notification) {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let img = Bundle.main.url(forResource: "MenuBar", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
      ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Claude Search")
    img?.size = NSSize(width: 18, height: 18)
    img?.isTemplate = true
    statusItem.button?.image = img
    let menu = NSMenu()
    menu.addItem(withTitle: "Search sessions…", action: #selector(showSearch), keyEquivalent: "").target = self
    menu.addItem(withTitle: "Reindex now", action: #selector(reindex), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    statusItem.menu = menu

    DispatchQueue.global(qos: .utility).async {
      let r = Index.shared.sync()
      log("startup sync: \(r.changed) changed, \(r.total) sessions")
      _ = Live.scan()
    }
    Watcher.shared.start()
    if args.contains("--show") { showSearch() }
  }

  /// `open claudesearch://show` (Raycast), or `claudesearch://toggle`.
  @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    let url = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue.flatMap(URL.init(string:))
    DispatchQueue.main.async {
      if url?.host == "toggle" { SearchPresenter.shared.toggle() } else { SearchPresenter.shared.show() }
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    SearchPresenter.shared.show()
    return false
  }

  @objc func showSearch() { SearchPresenter.shared.show() }

  @objc func reindex() {
    DispatchQueue.global(qos: .userInitiated).async {
      let r = Index.shared.sync()
      Toast.show("Indexed \(r.total) sessions")
    }
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
