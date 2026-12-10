import Foundation

/// TypeSafe System One API (https://docs.typesafe.ai/api). Only titles, project, branch, dates and
/// your own prompts are ever sent — no assistant text or tool output.
enum Jev {
  static let endpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!
  static let model = "jev-latest"

  struct ChoiceAnswer { let choice: String; let probabilities: [String: Double]; let confidence: Double }

  struct Intent {
    var when: [String: Double] = [:]
    var project: [String: Double] = [:]
  }

  struct Rerank {
    var probabilities: [String: Double]  // session id → probability
    var present: Double
    var confidence: Double
  }

  enum Failure: Error { case noKey, http(Int, String), bad }

  static let whenBuckets: [String: String] = [
    "today": "The user says the session was today or earlier today",
    "yesterday": "The user says the session was yesterday",
    "this_week": "The user says the session was this week or a few days ago",
    "last_week": "The user says the session was last week",
    "this_month": "The user says the session was a couple of weeks ago or this month",
    "older": "The user says the session was more than a month ago",
    "unspecified": "The query does not say when the session happened",
  ]

  /// Date window [start, end) for each time bucket, in seconds since 1970.
  static func window(_ bucket: String, now: Date = Date()) -> (Double, Double)? {
    let cal = Calendar.current
    let today = cal.startOfDay(for: now).timeIntervalSince1970
    let n = now.timeIntervalSince1970, day = 86400.0
    switch bucket {
    case "today": return (today, .infinity)
    case "yesterday": return (today - day, today)
    case "this_week": return (today - 6 * day, .infinity)
    case "last_week": return (today - 14 * day, today - 5 * day)
    case "this_month": return (n - 35 * day, .infinity)
    case "older": return (0, n - 25 * day)
    default: return nil
    }
  }

  static func intent(query: String, projects: [String]) async throws -> Intent {
    var projectCriteria: [String: Any] = ["unspecified": "No project, repository or product is named in `query`"]
    for p in projects.prefix(250) where !p.isEmpty { projectCriteria[p] = NSNull() }
    let body: [String: Any] = [
      "model": model,
      "state": ["query": query],
      "questions": [
        "when": ["type": "choice",
                 "instructions": "When does `query` say the Claude Code session took place?",
                 "criteria": whenBuckets],
        "project": ["type": "choice",
                    "instructions": "Which project or repository does `query` name as where the work happened?",
                    "criteria": projectCriteria],
      ],
    ]
    let answers = try await post(body)
    return Intent(when: choice(answers["when"])?.probabilities ?? [:],
                  project: choice(answers["project"])?.probabilities ?? [:])
  }

  /// One Choice over candidate ids plus a Noul "is it in here at all?".
  static func rerank(query: String, candidates: [Session]) async throws -> Rerank {
    var state: [String: Any] = [:]
    var keys: [String: String] = [:]  // "S01" → session id
    for (i, s) in candidates.enumerated() {
      let key = String(format: "S%02d", i + 1)
      keys[key] = s.id
      state[key] = card(s, query: query)
    }
    let criteria = Dictionary(uniqueKeysWithValues: keys.keys.map { ($0, NSNull() as Any) })
    // Choice is winner-take-all; one Noul per candidate gives every row its own score.
    var questions: [String: Any] = [:]
    for k in keys.keys {
      questions["is_\(k)"] = ["type": "noul",
                              "instructions": ["query": query,
                                               "question": "Is `candidates.\(k)` the Claude Code session described by `query`?"]]
    }
    questions.merge([
        "best": ["type": "choice",
                 "instructions": ["query": query,
                                  "question": "Each entry in `candidates` is a past Claude Code session, with the prompts the user typed. Which candidate is the session the user is looking for, as described by `query`?"],
                 "criteria": criteria],
        "present": ["type": "noul",
                    "instructions": ["query": query,
                                     "question": "Is at least one entry in `candidates` the session described by `query`?"]],
    ]) { a, _ in a }
    let body: [String: Any] = ["model": model, "state": ["candidates": state], "questions": questions]
    let answers = try await post(body)
    guard let best = choice(answers["best"]) else { throw Failure.bad }
    var probs: [String: Double] = [:]
    for (k, id) in keys {
      let choice = best.probabilities[k] ?? 0
      let noul = ((answers["is_\(k)"] as? [String: Any])?["noul"] as? NSNumber)?.doubleValue ?? choice
      probs[id] = 0.5 * choice + 0.5 * noul
    }
    let present = ((answers["present"] as? [String: Any])?["noul"] as? NSNumber)?.doubleValue ?? 1
    return Rerank(probabilities: probs, present: present, confidence: best.confidence)
  }

  /// What Jev sees of one session: ~400 tokens.
  static func card(_ s: Session, query: String) -> [String: Any] {
    let words = Search.terms(query)
    var picked: [String] = []
    if let first = s.prompts.first { picked.append(String(first.prefix(360))) }
    let matching = s.prompts.dropFirst().filter { p in
      let l = p.lowercased(); return words.contains { l.contains($0) }
    }
    for p in matching.prefix(3) { picked.append(String(p.prefix(220))) }
    for p in s.prompts.dropFirst().prefix(4 - picked.count) where !picked.contains(String(p.prefix(220))) {
      picked.append(String(p.prefix(160)))
    }
    var c: [String: Any] = ["title": s.title, "project": s.place, "when": relativeTime(s.lastDate),
                            "user_prompts": picked]
    if !s.branch.isEmpty, s.branch != "HEAD" { c["git_branch"] = s.branch }
    return c
  }

  private static func choice(_ a: Any?) -> ChoiceAnswer? {
    guard let o = a as? [String: Any], let c = o["choice"] as? String,
          let p = o["probabilities"] as? [String: NSNumber] else { return nil }
    return ChoiceAnswer(choice: c, probabilities: p.mapValues(\.doubleValue),
                        confidence: (o["confidence"] as? NSNumber)?.doubleValue ?? 0)
  }

  private static func post(_ body: [String: Any]) async throws -> [String: Any] {
    guard let key = Keychain.apiKey() else { throw Failure.noKey }
    var req = URLRequest(url: endpoint, timeoutInterval: 4)
    req.httpMethod = "POST"
    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else { throw Failure.http(code, String(data: data, encoding: .utf8) ?? "") }
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let answers = o["answers"] as? [String: Any] else { throw Failure.bad }
    return answers
  }
}
