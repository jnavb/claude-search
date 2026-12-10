import Darwin
import Foundation

/// A Claude Code process that is running right now, from `~/.claude/sessions/<pid>.json`.
struct LiveSession {
  let sessionId: String
  let pid: Int32
  let cwd: String
  /// tmux pane id like "%112", when the session runs inside tmux.
  let pane: String?
}

enum Live {
  static func scan() -> [String: LiveSession] {
    var out: [String: LiveSession] = [:]
    let fm = FileManager.default
    for f in (try? fm.contentsOfDirectory(atPath: Paths.sessions)) ?? [] where f.hasSuffix(".json") {
      guard let data = fm.contents(atPath: "\(Paths.sessions)/\(f)"),
            let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let id = o["sessionId"] as? String, let pid = (o["pid"] as? NSNumber)?.int32Value,
            kill(pid, 0) == 0 || errno == EPERM
      else { continue }
      // "mysession:@88.%112" → "%112"
      let pane = (o["tmux"] as? String).flatMap { t in t.range(of: "%").map { String(t[$0.lowerBound...]) } }
      out[id] = LiveSession(sessionId: id, pid: pid, cwd: o["cwd"] as? String ?? "", pane: pane)
      if let pane { Index.shared.markTmux(id, pane: pane) }
    }
    return out
  }
}
