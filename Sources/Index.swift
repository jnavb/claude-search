import Foundation
import SQLite3

struct Session: Identifiable, Equatable {
  let id: String
  let path: String
  let cwd: String
  let project: String
  let place: String
  let branch: String
  let title: String
  let firstTs: Double
  let lastTs: Double
  let headless: Bool
  let prompts: [String]
  let seenInTmux: Bool

  var lastDate: Date { Date(timeIntervalSince1970: lastTs) }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite + FTS5 index of every top-level transcript. All access goes through `q`.
final class Index {
  static let shared = Index()
  /// Bump when parsing or schema changes; forces a full rebuild.
  private static let schemaVersion: Int32 = 5

  let q = DispatchQueue(label: "claude-search.index")
  private var db: OpaquePointer?

  private init() {
    q.sync { open() }
  }

  private func open() {
    guard sqlite3_open(Paths.db, &db) == SQLITE_OK else { log("sqlite open failed"); return }
    exec("PRAGMA journal_mode=WAL")
    if intQuery("PRAGMA user_version") != Int(Self.schemaVersion) {
      for t in ["sessions", "docs", "files"] { exec("DROP TABLE IF EXISTS \(t)") }
      exec("PRAGMA user_version=\(Self.schemaVersion)")
    }
    exec("""
      CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY, path TEXT, cwd TEXT, project TEXT, place TEXT,
        branch TEXT, title TEXT, first_ts REAL, last_ts REAL, headless INT, prompts TEXT)
      """)
    exec("CREATE VIRTUAL TABLE IF NOT EXISTS docs USING fts5(id UNINDEXED, title, prompts, assistant, tokenize='porter unicode61 remove_diacritics 2')")
    exec("CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, mtime REAL, size INT)")
    // Survives rebuilds: which sessions we have ever seen running in a tmux pane.
    exec("CREATE TABLE IF NOT EXISTS tmux_seen(id TEXT PRIMARY KEY, pane TEXT, seen REAL)")
  }

  // MARK: sync

  /// Reparses new or changed transcripts, drops deleted ones. Returns (indexed, total).
  @discardableResult
  func sync() -> (changed: Int, total: Int) {
    q.sync {
      let fm = FileManager.default
      var onDisk: [String: (Double, Int)] = [:]
      for dir in (try? fm.contentsOfDirectory(atPath: Paths.projects)) ?? [] {
        let d = "\(Paths.projects)/\(dir)"
        for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".jsonl") {
          let p = "\(d)/\(f)"
          guard let a = try? fm.attributesOfItem(atPath: p),
                let m = (a[.modificationDate] as? Date)?.timeIntervalSince1970,
                let s = (a[.size] as? NSNumber)?.intValue else { continue }
          onDisk[p] = (m, s)
        }
      }
      var known: [String: (Double, Int)] = [:]
      query("SELECT path, mtime, size FROM files") { st in
        known[text(st, 0)] = (sqlite3_column_double(st, 1), Int(sqlite3_column_int64(st, 2)))
      }
      let changed = onDisk.filter { p, v in known[p].map { $0 != v } ?? true }.map(\.key)
      let gone = known.keys.filter { onDisk[$0] == nil }

      var docs = [SessionDoc?](repeating: nil, count: changed.count)
      let lock = NSLock()
      DispatchQueue.concurrentPerform(iterations: changed.count) { i in
        let d = Transcript.parse(path: changed[i])
        lock.lock(); docs[i] = d; lock.unlock()
      }

      exec("BEGIN")
      for p in gone {
        let id = URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent
        run("DELETE FROM sessions WHERE id=?", [id])
        run("DELETE FROM docs WHERE id=?", [id])
        run("DELETE FROM files WHERE path=?", [p])
      }
      for (i, p) in changed.enumerated() {
        if let d = docs[i] { write(d) }
        let (m, s) = onDisk[p]!
        run("INSERT OR REPLACE INTO files(path, mtime, size) VALUES(?,?,?)", [p, m, s])
      }
      exec("COMMIT")
      return (changed.count, intQuery("SELECT count(*) FROM sessions"))
    }
  }

  private func write(_ d: SessionDoc) {
    let (project, place) = projectInfo(d.cwd)
    let promptsJSON = String(data: (try? JSONSerialization.data(withJSONObject: d.prompts)) ?? Data("[]".utf8),
                             encoding: .utf8) ?? "[]"
    run("INSERT OR REPLACE INTO sessions VALUES(?,?,?,?,?,?,?,?,?,?,?)",
        [d.id, d.path, d.cwd, project, place, d.branch, d.title, d.firstTs, d.lastTs, d.headless ? 1 : 0, promptsJSON])
    run("DELETE FROM docs WHERE id=?", [d.id])
    run("INSERT INTO docs(id, title, prompts, assistant) VALUES(?,?,?,?)",
        [d.id, d.title, d.prompts.joined(separator: "\n"), d.assistant.joined(separator: "\n")])
  }

  // MARK: queries

  /// Full-text hits, best first. `score` is positive, higher is better.
  func search(_ match: String, limit: Int) -> [(id: String, score: Double)] {
    q.sync {
      var out: [(String, Double)] = []
      query("SELECT id, bm25(docs, 0.0, 5.0, 2.0, 1.0) FROM docs WHERE docs MATCH ? ORDER BY 2 LIMIT ?",
            [match, limit]) { st in
        out.append((text(st, 0), -sqlite3_column_double(st, 1)))
      }
      return out
    }
  }

  func sessions(_ ids: [String]) -> [String: Session] {
    guard !ids.isEmpty else { return [:] }
    return q.sync {
      var out: [String: Session] = [:]
      let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
      query(Self.select + " WHERE s.id IN (\(marks))", ids) { st in
        let s = row(st); out[s.id] = s
      }
      return out
    }
  }

  func recent(limit: Int, since: Double = 0) -> [Session] {
    q.sync {
      var out: [Session] = []
      query(Self.select + " WHERE s.last_ts >= ? ORDER BY s.last_ts DESC LIMIT ?", [since, limit]) { out.append(row($0)) }
      return out
    }
  }

  func projects() -> [String] {
    q.sync {
      var out: [String] = []
      query("SELECT project, max(last_ts) m FROM sessions GROUP BY project ORDER BY m DESC") { out.append(text($0, 0)) }
      return out
    }
  }

  func markTmux(_ id: String, pane: String) {
    q.async { [self] in
      run("INSERT OR REPLACE INTO tmux_seen(id, pane, seen) VALUES(?,?,?)", [id, pane, Date().timeIntervalSince1970])
    }
  }

  private static let select = """
    SELECT s.id, s.path, s.cwd, s.project, s.place, s.branch, s.title, s.first_ts, s.last_ts, s.headless, s.prompts,
      t.id IS NOT NULL FROM sessions s LEFT JOIN tmux_seen t ON t.id = s.id
    """

  private func row(_ st: OpaquePointer) -> Session {
    let prompts = (try? JSONSerialization.jsonObject(with: Data(text(st, 10).utf8))) as? [String] ?? []
    return Session(id: text(st, 0), path: text(st, 1), cwd: text(st, 2), project: text(st, 3), place: text(st, 4),
                   branch: text(st, 5), title: text(st, 6), firstTs: sqlite3_column_double(st, 7),
                   lastTs: sqlite3_column_double(st, 8), headless: sqlite3_column_int(st, 9) != 0,
                   prompts: prompts, seenInTmux: sqlite3_column_int(st, 11) != 0)
  }

  // MARK: sqlite helpers (call on q)

  private func exec(_ sql: String) {
    if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { log("sqlite: \(String(cString: sqlite3_errmsg(db))) in \(sql.prefix(60))") }
  }

  private func prepare(_ sql: String, _ args: [Any]) -> OpaquePointer? {
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
      log("sqlite prepare: \(String(cString: sqlite3_errmsg(db)))"); return nil
    }
    for (i, a) in args.enumerated() {
      let idx = Int32(i + 1)
      switch a {
      case let v as String: sqlite3_bind_text(st, idx, v, -1, SQLITE_TRANSIENT)
      case let v as Int: sqlite3_bind_int64(st, idx, Int64(v))
      case let v as Double: sqlite3_bind_double(st, idx, v)
      default: sqlite3_bind_null(st, idx)
      }
    }
    return st
  }

  private func run(_ sql: String, _ args: [Any]) {
    guard let st = prepare(sql, args) else { return }
    if sqlite3_step(st) != SQLITE_DONE { log("sqlite step: \(String(cString: sqlite3_errmsg(db)))") }
    sqlite3_finalize(st)
  }

  private func query(_ sql: String, _ args: [Any] = [], _ each: (OpaquePointer) -> Void) {
    guard let st = prepare(sql, args) else { return }
    while sqlite3_step(st) == SQLITE_ROW { each(st) }
    sqlite3_finalize(st)
  }

  private func intQuery(_ sql: String) -> Int {
    var v = 0
    query(sql) { v = Int(sqlite3_column_int64($0, 0)) }
    return v
  }
}

private func text(_ st: OpaquePointer, _ i: Int32) -> String {
  sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
}
