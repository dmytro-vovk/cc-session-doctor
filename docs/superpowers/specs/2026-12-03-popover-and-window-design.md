# Popover and window redesign

Date: 2026-12-03. Status: approved in brainstorming; revised after Fable spec review
(log `~/.claude/review-log/2026-12/*-fable-review-cc-session-monitor.md`), awaiting
user review.

## Goal

Replace the single long menu bar panel with two surfaces:

- a **popover** that by default shows only what needs action now (sessions waiting on
  you, stuck background tasks), and nothing but "All clear" when nothing does; two
  informational kinds can be switched on;
- a **window** that organises everything (sessions, background tasks, health, leftovers)
  in a sidebar, tables and a detail pane.

This is sub-project 1 of 4. It is read-only: the only actions are reveal in Finder and
copy to the clipboard. Later sub-projects, each with its own spec: jump to session,
remove worktree (preview sheet, explicit action), stop background task (explicit PID).

## Popover

Width 320 pt. Height fits the content; content is bounded (at most 5 item rows plus an
optional hint line), so there is no scroll view. Checked on screen that the popover
resizes cleanly when rows appear or go while it is open.

### Status line

A dot, a title and a subtitle. Computed from waiting sessions and stuck tasks only
(the same two counts as the menu bar badge), never from the optional kinds below.

| State    | Dot    | Title                         | Subtitle                                    |
| -------- | ------ | ----------------------------- | ------------------------------------------- |
| Loading  | spinner | "Scanning transcripts…"      | none                                        |
| Clear    | green  | "All clear"                   | "N live session(s), nothing needs you" / "No live sessions" |
| Waiting  | orange | "1 waiting"                   | "N live session(s)"                         |
| Stuck    | red    | "2 stuck" / "1 waiting · 2 stuck" | "N live session(s)"                     |

Singular/plural: "1 live session", "2 live sessions".

### Rows

Kinds, in this order:

1. **Waiting session** (always on). Live sessions with status `waiting`; idle never
   appears. Title: name, else session id. Subtitle: reason · folder. Trailing: wait time.
2. **Stuck task** (always on). Tasks with state `stuck`; running and unknown never
   appear. Title: label in monospace, else tool name. Subtitle: "output idle Xm ·
   session name, else folder". Trailing: age.
3. **Flagged live session** (optional). Live sessions with at least one health flag
   other than `stuck_task` (those already appear as stuck-task rows). Title: folder.
   Subtitle: first two flag details joined by " · ". Trailing: "live".
4. **Safe to remove** (optional). One item: "N worktrees safe to remove", trailing
   total size. Only when leftovers exist and N > 0.

**Optional kinds are configurable**, each one of: `Row` (shown as rows, kinds 3 and 4
above), `Hint` (counted in one muted line under the rows, e.g. "2 live sessions flagged
· 2.3 GB safe to remove ›", which opens the window at the first named section), or
`Hidden`. Defaults: both `Hidden`. Stored in UserDefaults (`popover.flagged`,
`popover.safe`). Set from the gear menu in the footer. Optional rows sit under a muted
"For later" label so they never read as urgent; the status line ignores them.

**Limit.** Up to 5 item rows. When there are more than 5 items, show the first 4 and a
fifth row "N more in the window" where N is the number of hidden items; it opens the
window at the section of the first hidden item. The hint line is not counted.

**Click.** Any row or the hint line closes the popover and opens the window at its
route (see Routes).

### Footer

"updated Xs ago" (live timer), refresh button (full rescan; spinner while running),
"Open window" button (⌘O, closes the popover), gear menu: the two optional-kind
settings (Row / Hint / Hidden) and Quit (⌘Q).

### Menu bar icon

Unchanged: count of waiting plus stuck.

## Window

Single-instance `Window` scene, id `main`. Not shown at launch
(`.defaultLaunchBehavior(.suppressed)`, macOS 15; the package's deployment target goes
from macOS 14 to 15). Opens from the popover via `openWindow(id: "main")`; the app keeps
the accessory activation policy (no Dock icon) and calls `NSApp.activate()` when the
window opens. Frame is autosaved (`setFrameAutosaveName`); the last section is stored in
UserDefaults (`window.section`). An incoming route wins over the stored section.

Layout: `NavigationSplitView` (sidebar, content table, detail pane). The navigation
title is the section name.

### Toolbar

Summary text for the section (totals over all rows, ignoring filter and chips),
"updated Xs ago", refresh, filter field.

| Section            | Summary example                              |
| ------------------ | -------------------------------------------- |
| Sessions           | "6 live · 1 waiting"                         |
| Background tasks   | "3 open · 1 stuck"                           |
| Health             | "139 flagged · 2 live"                       |
| Worktrees          | "55 · 12.7 GB · 17 safe (2.3 GB)"            |
| Transcript folders | "288 gone · 2.3 GB" (+ " · 4 undetermined" if any) |

Leftover summaries add " · as of Xm ago" (time of the last full scan) while a newer full
scan is running.

**Filter:** per section, case-insensitive substring match against the row's displayed
strings (the same formatted text the table shows, e.g. "12.7 GB", "safe", "3m").
Cleared on section change and when a route arrives.

### Sidebar

| Group   | Section            | Badge                                        |
| ------- | ------------------ | -------------------------------------------- |
| Now     | Sessions           | live count                                   |
| Now     | Background tasks   | open count; red if any stuck                 |
| History | Health             | flagged sessions                             |
| Cleanup | Worktrees          | worktree count                               |
| Cleanup | Transcript folders | folders whose directory is gone              |

A badge is hidden when its count is 0. Only "Background tasks" with stuck tasks is
coloured. Before the first full scan finishes, every section shows "Scanning…" (the
Store publishes nothing before the first full scan; there is no fast-scan-only state).

### Tables

Row identity: Sessions by pid; Background tasks by `sessionId + "/" + id`; Health by
session id; Worktrees by path; Transcript folders by path.

| Section            | Columns                                                               | Default order |
| ------------------ | --------------------------------------------------------------------- | ------------- |
| Sessions           | Session (name, else id; folder below), Status, For (status age), Context (max), Flags (count) | waiting, then busy, then idle; within each, longest "For" first |
| Background tasks   | Command (label, else tool), Session, State, Age, Output idle          | stuck, running, unknown; within each, oldest first |
| Health             | Folder, Live, Last activity, Flags (details)                          | live first; then most recent activity |
| Worktrees          | Worktree (repo › name), Status (first blocker, else "safe"), Size, Modified | largest first |
| Transcript folders | Folder (recorded cwd, else folder name), State (gone / undetermined), Size, Last modified | largest first |

**Sorting.** Every column has an explicit sort key: text columns by their displayed
text (lowercased); Status / State by the rank used in the default order; Flags by count
(Sessions) or by number of flags (Health); durations, sizes and dates by value. Missing
values sort last in both directions. The default order is the table's initial
`sortOrder`; clicking a header replaces it; switching section and back restores the
default.

**Chips:** Worktrees: All, Safe N, Blocked N. Transcript folders: All, Gone N,
Undetermined N (shown only if any). Health: All plus one chip per flag kind present.

**Empty states:** zero rows: "No live sessions", "No open background tasks", "No
flagged sessions", "No worktrees", "No transcript folders for deleted directories".
Filter or chip with no match: "Nothing matches “text”".

### Detail pane

Label/value facts, then actions. Values that are absent are omitted, not shown as 0.

| Section            | Facts | Actions |
| ------------------ | ----- | ------- |
| Sessions           | status, waiting for, status age, started, active time, max context, compactions, open tasks, flags | Reveal transcript, Copy session id |
| Background tasks   | command (first line, as recorded), tool, session, started, state, output size, output idle | Reveal output file (if any), Copy task id |
| Health             | folder, live, last activity, active time, tokens, subagents, all flag details | Reveal transcript, Copy session id; for sessions that are not live also Copy resume command |
| Worktrees          | repo, branch, blockers (each as text), uncommitted, unpushed, secret-like ignored files (names), live session, modified | Reveal in Finder, Copy path |
| Transcript folders | recorded cwd (or folder name), state, sessions, size, last modified | Reveal in Finder |

- **Copy resume command** copies `cd '<cwd>' && claude --resume <session id>` (cwd
  single-quoted with `'` escaped). Not offered for live sessions (it would start a second
  process on the same transcript) or when the cwd is unknown.
- Worktrees with `git_error`: facts show "git error" instead of uncommitted / unpushed /
  branch.
- **Selection after a refresh:** kept by row id. If the row is gone, the selection clears
  and the pane shows the section summary.
- Nothing selected: the section summary.
- **Missing path:** `reveal` returns false when the path no longer exists; the pane shows
  "No longer exists" under the action for 3 s.

### Durations

Ages and idle times are scan-time values plus the time since the report's
`generatedAt`, refreshed every minute by a timeline, so they don't freeze during a long
full scan.

## Routes

`Route { section: SidebarSection, selectedId: String?, chip: String? }`.

| Source                       | Route                               |
| ---------------------------- | ----------------------------------- |
| Waiting session row          | Sessions, pid                       |
| Stuck task row               | Background tasks, task row id       |
| Flagged live session row     | Sessions, pid                       |
| Safe-to-remove row           | Worktrees, no selection, chip Safe  |
| "N more" row                 | section of the first hidden item    |
| Hint line                    | section of its first named kind     |

`Store.open(_ route:)` sets `route` and a fresh `routeID` (UUID), so the same route twice
still triggers; the window applies it on `routeID` change: clears the filter, selects
the section and chip, selects the row if present (no selection otherwise).

## Architecture

- `Package.swift`: platforms `.macOS(.v15)`.
- `Sources/CCSessionMonitor/main.swift`: `MenuBarExtra` hosts `PopoverView`; add
  `Window("Claude sessions", id: "main")` hosting `MainWindow`, launch suppressed.
  Snapshot flags: `--snapshot out.png --popover attention|clear` and
  `--snapshot out.png --window <section>`, both rendered from built-in fixture reports
  (not a live scan) via an offscreen `NSWindow` + `NSHostingView` + `cacheDisplay`
  (`ImageRenderer` cannot draw `Table`, `List` or `NavigationSplitView`).
- `Sources/MonitorUI/`:
  - `Model.swift` (existing `Badge`, `Merge`, `Fmt`) plus new pure types, no SwiftUI:
    - `StatusLine(report)`.
    - `AttentionPrefs { flagged, safe: Mode }`, `Mode = row | hint | hidden`.
    - `Attention.items(report, prefs, limit: 5) -> AttentionList` (rows, optional more
      row, optional hint) with title, subtitle, trailing, `Route` per row.
    - Row models `SessionRow`, `TaskRow`, `HealthRow`, `WorktreeRow`, `FolderRow` from
      `Report` (sessions join `live`, `needsYou` and `health` by session id; first match
      wins when ids repeat), each with `id`, display strings, `matches(filter:)`, sort keys
      and the default comparator list.
    - `SidebarSection` (avoids clashing with `SwiftUI.Section`), `Route`, section summaries.
  - `Fixtures.swift`: sample reports for snapshots and tests (attention, clear, loading).
  - `Store.swift`: `route`, `routeID`, `open(_:)`.
  - `Popover/PopoverView.swift`, `Window/MainWindow.swift`, `Window/<Section>Table.swift`,
    `Window/DetailView.swift`, `Components.swift` (Pill, StatusDot, FactList).
  - `Actions.swift`: `protocol Actions { func reveal(_ path: String) -> Bool;
    func copy(_ text: String) }`, AppKit implementation, recording fake for tests.
- `Sources/SessionMonitorCore/Scanner.swift`: add optional `transcriptPath` to
  `LiveSessionReport` and `SessionHealth` (additive; `schemaVersion` stays 1). This
  changes CLI JSON output, so the branch gets the three-reviewer pass.
- Remove `MenuPanel` and the old `Section` view once the popover replaces them.
- `README.md`: update the app section and the `--snapshot` usage.

## Testing

- **Model unit tests (MonitorUITests):**
  - Status line: loading, clear with 0 / 1 / several live sessions, waiting, stuck,
    both; optional kinds never change it.
  - Attention: each optional mode (row / hint / hidden) for both kinds; zero kinds
    omitted; idle sessions, running and unknown tasks never appear; past sessions never
    flagged rows; `stuck_task`-only sessions not listed as flagged; safe row absent when
    leftovers are nil or N = 0; limit (5 shown, 6 → 4 + "2 more"); routes per row.
  - Rows: joins, duplicate session ids, task ids unique across sessions, display
    strings, filters on formatted text, default order, missing values last, chips, empty
    states, section summaries.
  - Route: `open` twice with the same route gives two different `routeID`s.
  - Resume command quoting (cwd with a space and a `'`), not offered for live sessions.
  - Actions fake: reveal and copy receive the right path or text; reveal of a missing
    path returns false.
- **Core:** `transcriptPath` set for live and health entries; `ccsm --json` output
  parsed as a generic JSON object still has every existing key.
- **Snapshots:** both popover states and one image per window section from fixtures,
  checked by eye.
- **On screen:** installed app: window does not open at launch; popover opens, resizes
  when rows change, row click opens the window at the right item; settings change the
  popover.

## Out of scope

Jump to session, remove worktree, stop background task, notifications, any preferences
beyond the two popover settings.
