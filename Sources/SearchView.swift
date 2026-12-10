import AppKit
import SwiftUI

final class SearchModel: ObservableObject {
  enum JevState: Equatable { case off, waiting, thinking, done(String), failed(String) }

  @Published var query = "" { didSet { if query != oldValue { changed() } } }
  @Published var hits: [Hit] = []
  @Published var selected = 0
  @Published var jev: JevState = .off
  @Published var present: Double?
  @Published var focusToken = 0

  private var live: [String: LiveSession] = [:]
  var hasKey = false
  var task: Task<Void, Never>?

  var selectedHit: Hit? { hits.indices.contains(selected) ? hits[selected] : nil }

  func open() {
    live = Live.scan()
    hasKey = Keychain.apiKey() != nil
    query = ""
    changed()
    focusToken += 1
  }

  func cancel() { task?.cancel(); task = nil }

  func move(_ d: Int) {
    guard !hits.isEmpty else { return }
    selected = (selected + d + hits.count) % hits.count
  }

  private func changed() {
    task?.cancel()
    hits = Search.keyword(query, live: live)
    selected = 0
    present = nil
    let q = query
    guard hasKey, q.trimmingCharacters(in: .whitespaces).count >= 3 else { jev = .off; return }
    jev = .waiting
    task = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard !Task.isCancelled, let self else { return }
      self.jev = .thinking
      let live = self.live
      let r = await Search.smart(q, live: live)
      guard !Task.isCancelled, self.query == q else { return }
      let keep = self.selectedHit?.id
      withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
        self.hits = r.hits
        self.present = r.present
      }
      // Only keep the cursor where it was if you already moved it.
      self.selected = self.selected == 0 ? 0 : (r.hits.firstIndex { $0.id == keep } ?? 0)
      self.jev = r.error.map { .failed($0) } ?? .done(r.timing)
    }
  }

  /// Enter: jump to the pane if the session is open, otherwise copy the command that resumes it.
  func activate() {
    guard let h = selectedHit else { return }
    SearchPresenter.shared.close()
    if let live = Live.scan()[h.id] {
      if let pane = live.pane {
        DispatchQueue.global(qos: .userInitiated).async { Tmux.focus(pane: pane) }
        Toast.show("Jumped to \u{201C}\(h.session.title)\u{201D}")
        return
      }
      Toast.show("Open outside tmux (pid \(live.pid)), so there is no pane to jump to. Copied the resume command instead.",
                 caution: true)
    } else {
      Toast.show("Copied the command to resume \u{201C}\(h.session.title)\u{201D}")
    }
    let cmd = "cd \(shellQuote(h.session.cwd)) && claude --resume \(h.session.id)"
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(cmd, forType: .string)
  }

  private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}


struct SearchView: View {
  @ObservedObject var m: SearchModel
  @FocusState private var focused: Bool

  private let maxHeight: CGFloat = 430

  var body: some View {
    VStack(spacing: 0) {
      field
      Rectangle().fill(Theme.rule).frame(height: 1)
      results
      Rectangle().fill(Theme.rule).frame(height: 1)
      footer
    }
    .frame(width: 760)
    .sheet()
    .padding(30)  // room for the shadow
    .onChange(of: m.focusToken) { focused = true }
    .onAppear { focused = true }
  }

  private var field: some View {
    HStack(alignment: .firstTextBaseline, spacing: 24) {
      Text(count).font(Theme.machine(11.5).monospacedDigit()).foregroundStyle(Theme.faint)
        .frame(width: 80, alignment: .trailing)
      TextField("", text: $m.query, prompt: Text("What were you working on?").foregroundColor(Theme.faint))
        .textFieldStyle(.plain)
        .font(Theme.words(25))
        .foregroundStyle(Theme.ink)
        .focused($focused)
    }
    .padding(.trailing, 24)
    .frame(height: 66)
  }

  private var count: String {
    if m.query.trimmingCharacters(in: .whitespaces).isEmpty { return "Recent" }
    switch m.hits.count {
    case 0: return "No matches"
    case 1: return "1 match"
    default: return "\(m.hits.count) matches"
    }
  }

  @ViewBuilder private var results: some View {
    if m.hits.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text("Nothing you typed matches \u{201C}\(m.query)\u{201D}.").font(Theme.words(15)).foregroundStyle(Theme.ink)
        Text("Try a word you used in the session, a ticket number or a repo name. Start with all: to include headless runs.")
          .font(Theme.machine(12)).foregroundStyle(Theme.graphite)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, 104).padding(.trailing, 24).padding(.vertical, 22)
    } else {
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          VStack(spacing: 0) {
            let terms = Search.terms(m.query)
            let quotes = Quote.distinct(m.hits.map(\.session), terms: terms)
            ForEach(Array(m.hits.enumerated()), id: \.element.id) { i, h in
              Row(hit: h, quote: quotes[i], terms: terms, active: i == m.selected,
                  newDay: i == 0 || !sameDay(m.hits[i - 1], h))
                .id(h.id)
                .contentShape(Rectangle())
                .onTapGesture { m.selected = i; m.activate() }
            }
          }
          .padding(.vertical, 6)
          .background(GeometryReader { g in Color.clear.preference(key: ListHeight.self, value: g.size.height) })
        }
        .frame(height: min(listHeight, maxHeight))
        .onPreferenceChange(ListHeight.self) { listHeight = $0 }
        .onChange(of: m.selected) { if let h = m.selectedHit { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(h.id) } } }
      }
    }
  }

  @State private var listHeight: CGFloat = 200

  private func sameDay(_ a: Hit, _ b: Hit) -> Bool {
    Calendar.current.isDate(a.session.lastDate, inSameDayAs: b.session.lastDate)
  }

  private var footer: some View {
    HStack(spacing: 18) {
      Text(status).foregroundStyle(statusCaution ? Theme.caution : Theme.graphite).lineLimit(1)
      Spacer()
    }
    .font(Theme.machine(11.5))
    .padding(.leading, 104).padding(.trailing, 24)
    .frame(height: 36)
  }

  private var statusCaution: Bool {
    if case .failed = m.jev { return true }
    if let p = m.present, p < 0.3 { return true }
    return false
  }

  private var status: String {
    let scope = Search.showAll(m.query) ? " including headless runs" : ""
    if m.query.trimmingCharacters(in: .whitespaces).isEmpty { return "Your most recent sessions" + scope }
    if !m.hasKey { return "Keyword matches" + scope + ". Add a TypeSafe key to rank with Jev." }
    switch m.jev {
    case .waiting, .thinking: return "Keyword matches" + scope + ". Jev is ranking them\u{2026}"
    case .failed(let e): return "Keyword matches only: \(e)"
    case .done(let t):
      if let p = m.present, p < 0.3 {
        return "No strong match, even in recent sessions. These are the closest; try words you typed in it."
      }
      return "Ranked by Jev" + scope + (t.isEmpty ? "" : " in \(t)")
    case .off: return "Keyword matches" + scope
    }
  }
}

private struct ListHeight: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct Row: View {
  let hit: Hit
  let quote: String
  let terms: [String]
  let active: Bool
  let newDay: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      margin.frame(width: 80, alignment: .trailing)
      Spacer().frame(width: 24)
      VStack(alignment: .leading, spacing: 6) {
        Text(Quote.marked(quote, terms: terms))
          .font(Theme.words(15))
          .foregroundStyle(Theme.ink)
          .lineSpacing(2.5)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 0) {
          // A title that is just the first prompt again adds nothing.
          if !quote.hasPrefix(String(Quote.clean(hit.session.title).prefix(24))) {
            Text(hit.session.title).fontWeight(.medium).foregroundStyle(Theme.graphite)
            Text("  ")
          }
          Text("in \(hit.session.place)").foregroundStyle(Theme.faint)
          if !hit.session.branch.isEmpty, !["HEAD", "main", "master"].contains(hit.session.branch) {
            Text(" on \(hit.session.branch)").foregroundStyle(Theme.faint)
          }
          Spacer(minLength: 16)
          if active {
            Text(hit.live?.pane != nil ? "Jump \u{21B5}" : "Copy resume command \u{21B5}")
              .fontWeight(.medium).foregroundStyle(Theme.graphite)
          }
        }
        .font(Theme.machine(11.5)).lineLimit(1).truncationMode(.tail)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.trailing, 24).padding(.vertical, 12)
    .background(Rectangle().fill(active ? Theme.wash : Color.clear))
  }

  /// Diary margin: the day only where it changes, the time always, and whether the session is open.
  private var margin: some View {
    VStack(alignment: .trailing, spacing: 3) {
      if newDay {
        Text(Quote.day(hit.session.lastDate)).font(Theme.machine(11.5, .semibold))
          .foregroundStyle(active ? Theme.ink : Theme.graphite)
      }
      Text(hit.session.lastDate.formatted(date: .omitted, time: .shortened))
        .font(Theme.machine(11.5).monospacedDigit()).foregroundStyle(Theme.faint)
      if let p = hit.jev, p >= 0.05 { MatchStrength(p: p) }
      if let live = hit.live {
        HStack(spacing: 4) {
          Circle().fill(Theme.open).frame(width: 5, height: 5)
          Text(live.pane != nil ? "Open" : "Running")
        }
        .font(Theme.machine(11, .medium)).foregroundStyle(Theme.open)
      }
    }
  }
}

/// How sure Jev is that this is the session: a highlighter stroke whose length is the probability.
private struct MatchStrength: View {
  let p: Double
  var body: some View {
    HStack(spacing: 5) {
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.rule).frame(width: 30, height: 3)
        Capsule().fill(Theme.highlighter).frame(width: max(3, 30 * p), height: 3)
      }
      Text("\(Int((p * 100).rounded()))%").font(Theme.machine(11).monospacedDigit())
        .foregroundStyle(p >= 0.5 ? Theme.graphite : Theme.faint)
    }
    .padding(.top, 1)
    .help("Jev\u{2019}s estimate that this is the session you described")
  }
}

/// Picks and marks up the prompt shown for a session.
enum Quote {
  /// One quote per session; when an excerpt repeats (templated worker prompts), quote the opening instead.
  static func distinct(_ sessions: [Session], terms: [String]) -> [String] {
    var seen = Set<String>()
    return sessions.map { s in
      let q = pick(s, terms: terms)
      if seen.insert(q).inserted { return q }
      let opening = excerpt(clean(s.prompts.first ?? s.title), around: [])
      seen.insert(opening)
      return opening
    }
  }

  static func pick(_ s: Session, terms: [String]) -> String {
    let prompts = s.prompts.isEmpty ? [s.title] : s.prompts
    var best = prompts[0]
    if !terms.isEmpty {
      var bestScore = 0
      for p in prompts {
        let l = p.lowercased()
        let score = terms.reduce(0) { $0 + (l.contains(stem($1)) ? 1 : 0) }
        if score > bestScore { bestScore = score; best = p }
      }
    }
    return excerpt(clean(best), around: terms.map(stem))
  }

  /// One line of plain prose: no newlines, no Markdown emphasis or code ticks.
  static func clean(_ s: String) -> String {
    s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
      .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
  }

  /// ~200 characters, starting a little before the first match when it would otherwise be cut off.
  private static func excerpt(_ text: String, around stems: [String]) -> String {
    let limit = 200
    guard text.count > limit else { return text }
    let lower = text.lowercased()
    let first = stems.compactMap { lower.range(of: $0)?.lowerBound }.min()
    var start = text.startIndex
    if let first, text.distance(from: text.startIndex, to: first) > 90 {
      start = text.index(first, offsetBy: -50)
      while start > text.startIndex, text[text.index(before: start)] != " " { start = text.index(before: start) }
    }
    let end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
    return (start > text.startIndex ? "\u{2026}" : "") + text[start..<end] + (end < text.endIndex ? "\u{2026}" : "")
  }

  static func marked(_ text: String, terms: [String]) -> AttributedString {
    var a = AttributedString(text)
    guard !terms.isEmpty else { return a }
    let stems = terms.map(stem)
    let lower = text.lowercased()
    var i = lower.startIndex
    while i < lower.endIndex {
      guard lower[i].isLetter || lower[i].isNumber else { i = lower.index(after: i); continue }
      var j = i
      while j < lower.endIndex, lower[j].isLetter || lower[j].isNumber { j = lower.index(after: j) }
      let word = lower[i..<j]
      if stems.contains(where: { word.hasPrefix($0) }),
         let lo = AttributedString.Index(i, within: a), let hi = AttributedString.Index(j, within: a) {
        a[lo..<hi].backgroundColor = Theme.highlighter
        a[lo..<hi].foregroundColor = Theme.onHighlighter
      }
      i = j
    }
    return a
  }

  /// Rough stem so "fixed" marks "fix", "tests" marks "testing".
  static func stem(_ t: String) -> String { t.count > 5 ? String(t.prefix(t.count - 2)) : t }

  static func day(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return "Today" }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
    if days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
    return d.formatted(.dateTime.month(.abbreviated).day())
  }
}
