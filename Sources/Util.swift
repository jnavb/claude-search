import Foundation

enum Paths {
  static let home = FileManager.default.homeDirectoryForCurrentUser.path
  static let projects = "\(home)/.claude/projects"
  static let sessions = "\(home)/.claude/sessions"
  static let support: String = {
    let dir = "\(home)/Library/Application Support/ClaudeSearch"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }()
  static let db = "\(support)/index.sqlite"
  static let log = "\(support)/claude-search.log"
}

func log(_ s: String) {
  let line = "\(Date()) \(s)\n"
  if let h = FileHandle(forWritingAtPath: Paths.log) {
    h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile()
  } else {
    try? line.write(toFile: Paths.log, atomically: true, encoding: .utf8)
  }
}

/// GUI apps get a minimal PATH, so also look where Homebrew puts things.
func findInPath(_ name: String) -> String? {
  let path = (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin"
  return path.split(separator: ":").map { "\($0)/\(name)" }
    .first { FileManager.default.isExecutableFile(atPath: $0) }
}

@discardableResult
func run(_ bin: String, _ args: [String]) -> String? {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: bin)
  p.arguments = args
  let out = Pipe()
  p.standardOutput = out
  p.standardError = FileHandle.nullDevice
  guard (try? p.run()) != nil else { return nil }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  guard p.terminationStatus == 0 else { return nil }
  return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// "/Users/me/work/platform/main" → project "platform", place "platform/main".
func projectInfo(_ cwd: String) -> (project: String, place: String) {
  var rel = cwd.hasPrefix(Paths.home) ? String(cwd.dropFirst(Paths.home.count)) : cwd
  if rel.hasPrefix("/") { rel.removeFirst() }
  var parts = rel.split(separator: "/").map(String.init)
  if let first = parts.first, ["work", "fun", "dev", "src", "code", "projects", "repos"].contains(first), parts.count > 1 {
    parts.removeFirst()
  }
  guard let project = parts.first else { return ("~", "~") }
  return (project, parts.prefix(3).joined(separator: "/"))
}

func relativeTime(_ date: Date, now: Date = Date()) -> String {
  let cal = Calendar.current
  let s = now.timeIntervalSince(date)
  if s < 60 { return "just now" }
  if s < 3600 { return "\(Int(s / 60)) min ago" }
  if cal.isDateInToday(date) { return "today " + date.formatted(date: .omitted, time: .shortened) }
  if cal.isDateInYesterday(date) { return "yesterday " + date.formatted(date: .omitted, time: .shortened) }
  let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
  if days < 7 { return date.formatted(.dateTime.weekday(.wide)) }
  if days < 14 { return "last week" }
  if days < 60 { return "\(days / 7) weeks ago" }
  return date.formatted(.dateTime.month(.abbreviated).day())
}
