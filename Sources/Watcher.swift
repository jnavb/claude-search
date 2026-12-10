import CoreServices
import Foundation

/// Reindexes (debounced) whenever transcripts change, and records tmux panes of newly started sessions.
final class Watcher {
  static let shared = Watcher()
  private var stream: FSEventStreamRef?
  private let q = DispatchQueue(label: "claude-search.watch")
  private var pending = false

  func start() {
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                   retain: nil, release: nil, copyDescription: nil)
    let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
      guard let info else { return }
      Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue().changed()
    }
    guard let s = FSEventStreamCreate(nil, cb, &ctx, [Paths.projects, Paths.sessions] as CFArray,
                                      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0,
                                      FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
    else { return }
    FSEventStreamSetDispatchQueue(s, q)
    FSEventStreamStart(s)
    stream = s
  }

  private func changed() {
    guard !pending else { return }
    pending = true
    q.asyncAfter(deadline: .now() + 1) { [self] in
      pending = false
      _ = Live.scan()
      Index.shared.sync()
    }
  }
}
