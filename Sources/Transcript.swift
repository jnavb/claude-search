import Foundation

/// What we keep from one `~/.claude/projects/<slug>/<id>.jsonl` transcript.
struct SessionDoc {
  var id: String
  var path: String
  var cwd = ""
  var branch = ""
  var title = ""
  var firstTs: Double = 0
  var lastTs: Double = 0
  var entrypoint = ""
  /// Your own messages, cleaned and truncated. The only transcript text that is ever sent to Jev.
  var prompts: [String] = []
  /// Assistant prose (no tools, no thinking). Local full-text index only.
  var assistant: [String] = []

  var headless: Bool { !entrypoint.isEmpty && entrypoint != "cli" }
}

enum Transcript {
  private static let iso: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()

  private static let maxPrompt = 1500
  private static let maxAssistant = 600
  private static let maxAssistantTotal = 40_000

  static func parse(path: String) -> SessionDoc? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    var doc = SessionDoc(id: id, path: path)
    var customTitle: String?, aiTitle: String?, lastPrompt: String?
    var assistantChars = 0

    let typeUser = Data(#""type":"user""#.utf8)
    let typeAssistant = Data(#""type":"assistant""#.utf8)
    let title = Data(#"title""#.utf8)
    let lastPromptNeedle = Data("last-prompt".utf8)
    let toolResult = Data(#""tool_result""#.utf8)

    for line in data.split(separator: 0x0A) {
      let isUser = line.range(of: typeUser) != nil
      let isAssistant = !isUser && line.range(of: typeAssistant) != nil
      let isTitle = !isUser && !isAssistant && (line.range(of: title) != nil || line.range(of: lastPromptNeedle) != nil)
      guard isUser || isAssistant || isTitle else { continue }
      // User lines that only carry tool output are big and useless for search.
      if isUser, line.range(of: toolResult) != nil, line.count > 4000 { continue }
      guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }

      switch o["type"] as? String {
      case "custom-title": customTitle = o["customTitle"] as? String ?? customTitle
      case "ai-title": aiTitle = o["aiTitle"] as? String ?? aiTitle
      case "last-prompt": lastPrompt = o["lastPrompt"] as? String ?? lastPrompt
      case "user":
        stamp(&doc, o)
        if o["isMeta"] as? Bool == true || o["isSidechain"] as? Bool == true { continue }
        guard let msg = o["message"] as? [String: Any] else { continue }
        for text in texts(msg["content"]) {
          if let p = cleanPrompt(text) { doc.prompts.append(String(p.prefix(maxPrompt))) }
        }
      case "assistant":
        stamp(&doc, o)
        guard assistantChars < maxAssistantTotal, let msg = o["message"] as? [String: Any] else { continue }
        for text in texts(msg["content"]) where !text.isEmpty {
          let t = String(text.prefix(maxAssistant))
          assistantChars += t.count
          doc.assistant.append(t)
        }
      default: break
      }
    }

    guard doc.firstTs > 0 else { return nil }
    doc.title = customTitle ?? aiTitle ?? doc.prompts.first.map { String($0.prefix(80)) }
      ?? lastPrompt.map { String($0.prefix(80)) } ?? "Untitled session"
    return doc
  }

  private static func stamp(_ doc: inout SessionDoc, _ o: [String: Any]) {
    if doc.cwd.isEmpty, let c = o["cwd"] as? String { doc.cwd = c }
    if let b = o["gitBranch"] as? String, !b.isEmpty { doc.branch = b }
    if doc.entrypoint.isEmpty, let e = o["entrypoint"] as? String { doc.entrypoint = e }
    if let ts = o["timestamp"] as? String, let d = iso.date(from: ts) {
      let t = d.timeIntervalSince1970
      if doc.firstTs == 0 || t < doc.firstTs { doc.firstTs = t }
      if t > doc.lastTs { doc.lastTs = t }
    }
  }

  /// Text parts of a message: a plain string, or the `text` blocks of a content array.
  private static func texts(_ content: Any?) -> [String] {
    if let s = content as? String { return [s] }
    guard let blocks = content as? [[String: Any]] else { return [] }
    return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
  }

  /// Drops harness noise; keeps slash-command names and their arguments.
  static func cleanPrompt(_ raw: String) -> String? {
    var s = raw
    if s.contains("<command-name>") {
      let name = between(s, "<command-name>", "</command-name>") ?? ""
      let args = between(s, "<command-args>", "</command-args>") ?? ""
      if args.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
      s = "\(name) \(args)"
    }
    if s.hasPrefix("<local-command-") || s.hasPrefix("Caveat:") || s.hasPrefix("[Request interrupted")
      || s.hasPrefix("<bash-") || s.hasPrefix("<task-notification>") || s.hasPrefix("<teammate-message")
      || s.hasPrefix("Another Claude session sent a message") || s.hasPrefix("<cross-session-message") { return nil }
    s = strip(s, "<system-reminder>", "</system-reminder>")
    s = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return s.count < 2 ? nil : s
  }

  private static func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r1 = s.range(of: a), let r2 = s.range(of: b, range: r1.upperBound..<s.endIndex) else { return nil }
    return String(s[r1.upperBound..<r2.lowerBound])
  }

  private static func strip(_ s: String, _ a: String, _ b: String) -> String {
    var s = s
    while let r1 = s.range(of: a) {
      guard let r2 = s.range(of: b, range: r1.upperBound..<s.endIndex) else { s.removeSubrange(r1.lowerBound...); break }
      s.removeSubrange(r1.lowerBound..<r2.upperBound)
    }
    return s
  }
}
