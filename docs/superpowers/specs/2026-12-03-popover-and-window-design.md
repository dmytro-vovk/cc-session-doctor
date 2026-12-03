# Popover and window redesign

Date: 2026-12-03. Status: approved in brainstorming, awaiting spec review.

## Goal

Replace the single long menu bar panel with two surfaces:

- a **popover** that shows only what needs attention, and nothing at all when nothing does;
- a **window** that organises everything (sessions, background tasks, health, leftovers)
  in a sidebar, tables and a detail pane.

This is sub-project 1 of 4. It is read-only: the only actions are navigation (reveal,
open, copy). Later sub-projects, each with its own spec: jump to session, remove
worktree (preview sheet, explicit action), stop background task (explicit PID).

## Popover

Width 320 pt, height fits the content (no scroll view).

1. **Status line.** A dot and a title.
   - Green "All clear" when no session is waiting and no task is stuck.
   - Otherwise the non-zero counts, worst colour wins: red if any task is stuck, else
     orange. Title examples: "1 waiting", "2 stuck", "1 waiting · 2 stuck".
   - Subtitle: "N live sessions" when something needs attention; "N live sessions,
     nothing needs you" when all clear; "No live sessions" when N is 0.
2. **Attention rows.** Only kinds with a non-zero count appear, in this order:
   - **Waiting session** (status `waiting` only; idle sessions never appear): name (or
     session id), reason and folder, wait time.
   - **Stuck task** (state `stuck` only): command label in monospace (tool name if the
     label is empty), "stuck · output idle Xm · session", age.
   - **Flagged live session** (live sessions with at least one health flag): folder,
     first two flag details joined by " · ", "live".
   - **Safe to remove**: one row, "N worktrees safe to remove", total size. Only when
     N > 0 and leftovers have been scanned.
   - At most 5 rows in total; beyond that, a last row "N more in the window" that opens
     the window at the section of the first hidden row.
   - Clicking a row opens the window with that section and item selected.
3. **Footer.** "updated Xs ago", refresh button (full rescan; spinner while running),
   "Open window" button (⌘O). Quit stays available as ⌘Q.
4. **Loading.** Before the first report: spinner and "Scanning transcripts…" in place of
   the status line; no rows.

The menu bar icon is unchanged (count of waiting plus stuck).

## Window

Single-instance window, id `main`, title "Claude sessions". Opens from the popover; the
app keeps the accessory activation policy (no Dock icon) and activates itself when the
window opens. Remembers frame and last section (`@SceneStorage` / autosave name).

Layout: `NavigationSplitView` with sidebar, content table, detail pane.

**Toolbar:** section title with a summary ("55 · 12.7 GB"), "updated Xs ago", refresh,
filter field (case-insensitive substring over the row's visible text).

**Sidebar**, grouped:

| Group   | Section            | Badge                                  |
| ------- | ------------------ | -------------------------------------- |
| Now     | Sessions           | live count                             |
| Now     | Background tasks   | open count; red if any stuck           |
| History | Health             | flagged sessions                       |
| Cleanup | Worktrees          | worktree count                         |
| Cleanup | Transcript folders | folders whose directory is gone        |

A badge is hidden when its count is 0. Only "Background tasks" with stuck tasks is
coloured. Leftover sections show "Scanning…" until the first full scan finishes.

**Tables** (all columns sortable; default sort in bold):

| Section            | Columns                                                                       | Default sort          |
| ------------------ | ----------------------------------------------------------------------------- | --------------------- |
| Sessions           | Session (name + folder), Status, For (status age), Context (max), Flags count | **waiting first, then longest status age** |
| Background tasks   | Command, Session, State, Age, Output idle                                     | **stuck first, then age** |
| Health             | Folder, Live, Last activity, Flags (details)                                  | **live first, then last activity** |
| Worktrees          | Worktree (repo › name), Status (first blocker or "safe"), Size, Age          | **size, descending**  |
| Transcript folders | Folder (recorded cwd, else name), Size, Last modified                                   | **size, descending**  |

Worktrees has filter chips: All, Safe N, Blocked N. Health has chips per flag kind
present in the data.

**Detail pane** for the selected row: key facts as label/value pairs, then actions:

| Section            | Facts                                                         | Actions |
| ------------------ | ------------------------------------------------------------- | ------- |
| Sessions           | status, waiting for, started, active time, context, compactions, tokens, open tasks, flags | Copy resume command (`claude --resume <id>`), Reveal transcript, Copy session id |
| Background tasks   | full command label, tool, started, state, output size, output idle | Reveal output file (if any), Copy command |
| Health             | all flag details, tokens, subagents                           | Reveal transcript, Copy session id |
| Worktrees          | branch, uncommitted, unpushed, secret-like ignored files (names), live session, last used | Reveal in Finder, Copy path |
| Transcript folders | recorded cwd (or folder name), session count, size, last modified | Reveal in Finder (the transcript folder) |

A detail pane with nothing selected shows the section's summary line.

## Architecture

- `Sources/CCSessionMonitor/main.swift`: `MenuBarExtra` hosts `PopoverView`; add
  `Window("Claude sessions", id: "main")` hosting `MainWindow`. `--snapshot` gains
  `--state attention|clear` for the popover and `--section <name>` for the window.
- `Sources/MonitorUI/` split:
  - `Model.swift` (existing Badge, Merge, Fmt) plus new pure types, no SwiftUI:
    - `StatusLine(report)`: level (clear / attention / stuck / loading), title, subtitle.
    - `Attention.items(report, limit: 5) -> [AttentionItem]` with kind, title,
      subtitle, trailing text, `Route`.
    - Row models `SessionRow`, `TaskRow`, `HealthRow`, `WorktreeRow`, `FolderRow`, built
      from `Report` (sessions join `live`, `needsYou` and `health` by session id), each
      with `matches(filter:)` and the default sort.
    - `Route { section: Section, selectedId: String? }`.
  - `Store.swift`: publishes `route`; `open(_ route:)` sets it.
  - `Popover/PopoverView.swift`, `Window/MainWindow.swift`, `Window/<Section>View.swift`,
    `Window/DetailView.swift`, `Components.swift` (Pill, StatusDot, FactList).
  - `Actions.swift`: `protocol Actions { reveal(path), copy(text) }` with an AppKit
    implementation (NSWorkspace, NSPasteboard) and a recording fake for tests.
- `Sources/SessionMonitorCore/Scanner.swift`: add optional `transcriptPath` to
  `LiveSessionReport` and `SessionHealth` (additive; `schemaVersion` stays 1). This
  changes CLI JSON output, so the branch gets the three-reviewer pass.
- The old `MenuPanel` is removed once the popover replaces it.

## Error handling

- No report yet: loading states as above; window sections show "Scanning…".
- Reveal of a path that no longer exists: the action does nothing visible except a
  short inline note "No longer exists" in the detail pane; no alert.
- Leftovers not scanned (fast scan only so far): Safe-to-remove row hidden; Worktrees
  and Transcript folders show "Scanning…".

## Testing

- Unit (MonitorUITests): status line for clear / waiting / stuck / both / loading /
  no live sessions; attention items omit zero kinds, idle sessions, running and unknown
  tasks, past (not live) flagged sessions, safe row when leftovers are nil or 0;
  limit and "more" row; routes per item; row joins; default sorts; filters; actions
  call the fake with the right path or text.
- Core: `transcriptPath` present for live and health entries; JSON still decodes for
  existing fields.
- Snapshots: popover attention and clear states, one image per window section, checked
  by eye; final check of the installed app on screen.

## Out of scope

Jump to session, remove worktree, stop background task, notifications, preferences.
