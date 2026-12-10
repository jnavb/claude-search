import Foundation

struct Hit: Identifiable, Equatable {
  let session: Session
  var live: LiveSession?
  var score: Double
  /// Jev's probability that this is the session, once the rerank came back.
  var jev: Double?

  var id: String { session.id }
  static func == (a: Hit, b: Hit) -> Bool { a.id == b.id && a.jev == b.jev && (a.live == nil) == (b.live == nil) }
}

struct SmartResult {
  var hits: [Hit]
  var present: Double?
  var error: String?
  var timing: String = ""
}

/// Keyword search is instant and local; `smart` adds Jev intent + rerank on top.
enum Search {
  static let candidateCount = 40

  private static let stop: Set<String> = [
    "a", "an", "the", "and", "or", "of", "to", "in", "on", "at", "for", "with", "about", "from", "by", "into",
    "i", "we", "me", "my", "our", "us", "you", "it", "its", "that", "this", "these", "those", "there",
    "is", "was", "were", "be", "been", "did", "do", "does", "done", "had", "have", "has", "made", "make",
    "where", "which", "what", "when", "who", "how", "one", "some", "session", "sessions", "chat", "conversation",
    "find", "want", "looking", "remember", "thing", "stuff", "worked", "working", "talked",
    "today", "yesterday", "last", "week", "weeks", "ago", "day", "days", "month", "months", "earlier", "recent",
    "recently", "morning", "afternoon", "evening", "night", "monday", "tuesday", "wednesday", "thursday",
    "friday", "saturday", "sunday", "all",
  ]

  static func terms(_ query: String) -> [String] {
    var q = query.lowercased()
    if q.hasPrefix("all:") { q.removeFirst(4) }
    var seen = Set<String>()
    return q.split { !$0.isLetter && !$0.isNumber }.map(String.init)
      .filter { $0.count >= 2 && !stop.contains($0) && seen.insert($0).inserted }
  }

  static func showAll(_ query: String) -> Bool { query.lowercased().hasPrefix("all:") }

  private static func visible(_ s: Session, all: Bool, live: [String: LiveSession]) -> Bool {
    all || !s.headless || s.seenInTmux || live[s.id]?.pane != nil
  }

  /// Keyword hits with a recency prior, best first.
  static func keyword(_ query: String, live: [String: LiveSession], limit: Int = 12) -> [Hit] {
    let all = showAll(query)
    let words = terms(query)
    let now = Date().timeIntervalSince1970
    guard !words.isEmpty else {
      return Index.shared.recent(limit: limit * 3)
        .filter { visible($0, all: all, live: live) }.prefix(limit)
        .map { Hit(session: $0, live: live[$0.id], score: $0.lastTs) }
    }
    let match = words.map { "\"\($0)\"*" }.joined(separator: " OR ")
    let raw = Index.shared.search(match, limit: 300)
    let byId = Index.shared.sessions(raw.map(\.id))
    var hits: [Hit] = []
    for (id, bm) in raw {
      guard let s = byId[id], visible(s, all: all, live: live) else { continue }
      let ageDays = max(0, now - s.lastTs) / 86400
      let recency = 1 + 0.35 * exp(-ageDays / 10)
      hits.append(Hit(session: s, live: live[id], score: bm * recency))
    }
    hits.sort { $0.score > $1.score }
    return Array(hits.prefix(limit))
  }

  private static var intentCache: [String: Jev.Intent] = [:]
  private static let cacheLock = NSLock()

  static func smart(_ query: String, live: [String: LiveSession]) async -> SmartResult {
    let t0 = Date()
    let key = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard Keychain.apiKey() != nil else {
      return SmartResult(hits: keyword(query, live: live), present: nil, error: "no TypeSafe key — keyword results only")
    }

    // 1. Intent: when + which project.
    var intent = cacheLock.withLock { intentCache[key] }
    if intent == nil {
      do {
        let i = try await Jev.intent(query: query, projects: Index.shared.projects())
        cacheLock.withLock { intentCache[key] = i }
        intent = i
      } catch {
        log("jev intent failed: \(error)")
        return SmartResult(hits: keyword(query, live: live), present: nil, error: describe(error))
      }
    }
    guard let intent else { return SmartResult(hits: keyword(query, live: live), present: nil) }
    let t1 = Date()

    // 2. Shortlist: keyword hits reweighted by the intent, topped up with sessions from the asked-for time.
    var pool = keyword(query, live: live, limit: 200)
    let when = intent.when.filter { $0.key != "unspecified" && $0.value > 0.05 }
    let proj = intent.project.filter { $0.key != "unspecified" && $0.value > 0.05 }
    if let (bucket, p) = when.max(by: { $0.value < $1.value }), p > 0.4, let (start, _) = Jev.window(bucket) {
      let have = Set(pool.map(\.id))
      let extra = Index.shared.recent(limit: 120, since: start)
        .filter { !have.contains($0.id) && visible($0, all: showAll(query), live: live) }
      let floor = (pool.map(\.score).min() ?? 1) * 0.5
      pool += extra.map { Hit(session: $0, live: live[$0.id], score: floor) }
    }
    for i in pool.indices {
      let s = pool[i].session
      var boost = 1.0
      for (b, p) in when { if let (lo, hi) = Jev.window(b), s.lastTs >= lo || s.firstTs >= lo, s.firstTs < hi { boost += 2 * p } }
      if let p = proj[s.project] { boost += 2 * p }
      pool[i].score *= boost
    }
    pool.sort { $0.score > $1.score }
    let candidates = Array(pool.prefix(candidateCount))
    guard candidates.count > 1, !terms(query).isEmpty else {
      return SmartResult(hits: Array(candidates.prefix(12)), present: nil,
                         timing: "intent \(ms(t0, t1))")
    }

    // 3. Rerank on the topic alone: dates were already handled in code, and Jev reads them literally.
    let topic = stripTime(query)
    do {
      var r = try await Jev.rerank(query: topic, candidates: candidates.map(\.session))
      var pool = candidates
      var deep = false
      // 4. Nothing fits: the keywords probably missed (other language, words only in Claude's replies).
      //    Look through recent sessions the keyword pass didn't pick, 40 per call, in parallel.
      if r.present < 0.35 {
        let have = Set(candidates.map(\.id))
        let recent = Index.shared.recent(limit: 160)
          .filter { !have.contains($0.id) && visible($0, all: showAll(query), live: live) }.prefix(80)
        let batches = stride(from: 0, to: recent.count, by: candidateCount)
          .map { Array(recent.dropFirst($0).prefix(candidateCount)) }
        let found = await withTaskGroup(of: (Jev.Rerank, [Session])?.self) { g in
          for batch in batches where batch.count > 1 {
            g.addTask { (try? await Jev.rerank(query: topic, candidates: batch)).map { ($0, batch) } }
          }
          var best: (Jev.Rerank, [Session])?
          for await x in g { if let x, x.0.present > (best?.0.present ?? -1) { best = x } }
          return best
        }
        if let (r2, batch) = found, r2.present > r.present + 0.15 {
          r = r2
          pool = batch.map { Hit(session: $0, live: live[$0.id], score: 0) } + candidates
          deep = true
        }
      }
      var hits = pool
      for i in hits.indices { hits[i].jev = r.probabilities[hits[i].id] ?? 0 }
      let order = Dictionary(pool.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
      hits.sort { a, b in
        let pa = a.jev ?? 0, pb = b.jev ?? 0
        return abs(pa - pb) > 0.01 ? pa > pb : order[a.id]! < order[b.id]!
      }
      return SmartResult(hits: Array(hits.prefix(12)), present: r.present,
                         timing: String(format: "%.1f s", Date().timeIntervalSince(t0)) + (deep ? " after a wider search" : ""))
    } catch {
      log("jev rerank failed: \(error)")
      return SmartResult(hits: Array(candidates.prefix(12)), present: nil, error: describe(error))
    }
  }

  private static let timePattern = try! NSRegularExpression(pattern: #"""
    (?ix)\b(
      (from|on|during|of)?\s*(earlier\s+)?(today|yesterday|tonight|this\s+(morning|afternoon|evening|week|month)|last\s+(night|week|month|\w+day))
      | (from|on|last)?\s*(monday|tuesday|wednesday|thursday|friday|saturday|sunday)('s)?
      | (from\s+)?(a\s+few|a\s+couple(\s+of)?|\d+|one|two|three|four|five|six)\s+(days?|weeks?|months?)\s+ago
      | (earlier|recently)
    )\b
    """#)

  /// "the slack question from two days ago" → "the slack question".
  static func stripTime(_ q: String) -> String {
    var s = q.lowercased().hasPrefix("all:") ? String(q.dropFirst(4)) : q
    s = timePattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
    s = s.replacingOccurrences(of: "'s", with: "").split(separator: " ").joined(separator: " ")
      .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
    return s.count >= 3 ? s : q
  }

  private static func ms(_ a: Date, _ b: Date) -> String { "\(Int(b.timeIntervalSince(a) * 1000))ms" }

  private static func describe(_ e: Error) -> String {
    switch e {
    case Jev.Failure.noKey: return "no TypeSafe key"
    case Jev.Failure.http(401, _): return "TypeSafe key rejected"
    case Jev.Failure.http(429, _), Jev.Failure.http(529, _): return "Jev is rate limited"
    case Jev.Failure.http(let c, _): return "Jev error \(c)"
    case let u as URLError where u.code == .timedOut: return "Jev timed out"
    default: return "Jev unavailable"
    }
  }
}
