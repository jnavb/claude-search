# ClaudeSearch

A Spotlight-style search bar for past Claude Code sessions. Keyword search (SQLite FTS5) over every transcript in `~/.claude/projects`, re-ranked by [TypeSafe Jev](https://docs.typesafe.ai). Enter jumps to the tmux pane where the session is running; otherwise it copies the command that resumes it.

![ClaudeSearch finding a session from a vague description](docs/screenshot.png)

## Requirements

- macOS 15 or later on Apple Silicon (`build.sh` targets arm64)
- Xcode Command Line Tools (`xcode-select --install`) for `swiftc`
- [tmux](https://github.com/tmux/tmux), only for jumping to a running session
- A TypeSafe API key, optional: without one you get keyword search only

## Install

```sh
./install.sh                                              # build, copy to ~/Applications, start at login
~/Applications/ClaudeSearch.app/Contents/MacOS/ClaudeSearch --set-key   # TypeSafe API key → Keychain
```

Raycast: add `raycast/` as a Script Commands directory and give "Search Claude Sessions" a hotkey. It just runs `open claudesearch://show` (`claudesearch://toggle` also works).

## Keys

| Key | Action |
|-----|--------|
| ↵ | Jump to the session's tmux pane if it's running; otherwise copy `cd <cwd> && claude --resume <id>` |
| ↑↓ / ⌃N ⌃P | Move |
| esc | Close |

Prefix a query with `all:` to include headless `claude -p` runs.

## How search works

1. Every keystroke: FTS5 bm25 over title (×5), your prompts (×2) and assistant prose (×1), times a recency prior.
2. After a 350 ms pause, **Jev intent** reads the query: a Choice for *when* (today, yesterday, this week, …) and one over your project names. Dates are turned into windows in code and used as a soft boost.
3. The top 40 candidates go to **Jev rerank**, with the time words removed from the query (step 2 already handled time in code). The request holds a Choice over `S01…S40`, one Noul per candidate, and a Noul "is it in here at all?". Each row's score is the average of its Choice share and its Noul, shown in the margin.
4. If that last Noul is below 0.35, the 80 most recent sessions outside the shortlist are reranked too (two parallel calls). This catches sessions the keywords missed, such as ones written in another language. The "no strong match" note only appears if this wider search also finds nothing.

What's sent to TypeSafe: the query, and for each candidate its title, project, branch, relative date and up to 4 of *your* prompts (truncated). No assistant text, tool output or file contents. Without a key, or when Jev fails, you get the keyword ranking.

"Live" comes from `~/.claude/sessions/<pid>.json`, which Claude Code writes for every running session, tmux pane included. No hooks needed. Panes are remembered in the index, so headless runs that happened in tmux stay visible.

## Debug

```sh
B=build/ClaudeSearch.app/Contents/MacOS/ClaudeSearch
$B --reindex                          # incremental; the index is in ~/Library/Application Support/ClaudeSearch
$B --search "the timer bug yesterday" # keyword + Jev ranking with timings
$B --snapshot /tmp/p.png --query tmux # render the panel to a PNG (add --appearance dark)
$B --eval eval/example.tsv            # where the expected session ranks, per query, keyword vs Jev
                                      # format: <session-id-prefix[,…]><TAB><query>, one per line
```

## Disclaimer

ClaudeSearch is an independent project. It is not affiliated with, endorsed by or sponsored by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic.
