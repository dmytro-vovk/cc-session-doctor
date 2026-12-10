# Project README in the details pane — design

Date: 2026-12-10. Approved approach: native block renderer (user choice).

## Goal

In the main window's Projects section, when a project is selected and no row on its page is
selected, the details inspector shows that project's README rendered as Markdown instead of the
section summary line. Row selected → the row's facts, as today.

## Behaviour

- Only `Project.kind == .repo` with a `path`. "No repo", gone projects, and repos with no README
  keep today's summary text.
- Lookup at the project root (not recursive): list the directory once, match names
  case-insensitively in order `README.md`, `README`, `README.markdown`. First match wins.
- Read at most 256 KiB (`Readme.maxBytes`). Longer files are cut at the last full line inside the
  limit and marked truncated; the view shows "README truncated" at the end. Bytes decode as UTF-8,
  invalid sequences replaced (lossy). A non-regular file (directory, FIFO) or read error = no README.
- Read off the main actor (`Task.detached`), never on body evaluation.
- Cache per project path in `Store`: `.loading`, `.missing`, `.loaded(Readme)`. One read per path
  until the cache is cleared. Fast refreshes and row selection never re-read. A full scan
  (`refreshFull` result applied) clears the cache, so an edited README appears after the next full
  scan. Only the selected project is read.
- Nothing is logged; README content stays in memory only.

## Rendering

`MarkdownBlocks.parse(String) -> [Block]` (MonitorUI, pure):
`heading(level, text)`, `paragraph(text)`, `listItem(ordered marker or bullet, indent level, text)`,
`code(text)` (fenced ``` / ~~~ ; also tables kept as code-like monospaced blocks), `quote(text)`,
`rule`. Consecutive non-blank lines join into one paragraph. HTML lines (`<…>`) are dropped
(READMEs often start with `<p align=center><img …>`).

Inline text renders with `AttributedString(markdown:, options: .inlineOnlyPreservingWhitespace)`
(bold, italic, code, links; falls back to plain text on parse error). Images `![alt](url)` are
rewritten to their alt text before parsing — nothing is fetched. Links stay clickable (open in the
default browser through SwiftUI's openURL; only http/https/mailto kept, others shown as plain text).

`ReadmeView` shows a small header (file name, secondary), then the blocks in a `LazyVStack` inside a
`ScrollView`, text selectable. Code blocks: monospaced, gray rounded background, horizontal scroll.

## Wiring

`MainWindow` passes the effective project id (same `ProjectRows.effectiveId` the toolbar uses) to
`DetailView`. In `.projects` with no selected row, `DetailView` asks `store.readme(for:)`; `.loaded`
→ `ReadmeView`; otherwise the old summary text. `store.readme(for:)` returns the cached state and
starts the load when absent.

## Tests (temp dirs only)

Core `ReadmeTests`: priority and case-insensitivity, no README, directory named README.md ignored,
truncation at the cap, lossy UTF-8. MonitorUI `ReadmePaneTests`: Store loads once, second call does
not re-read (load counter), no read for noRepo/gone, cache cleared by full-scan apply.
`MarkdownTests`: block parsing for headings, lists, fences, quotes, HTML drop, image → alt.
