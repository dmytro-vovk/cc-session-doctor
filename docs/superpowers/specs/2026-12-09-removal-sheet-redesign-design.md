# Removal sheet: an idiomatic macOS confirmation

Date: 2026-12-09. Status: designed in conversation; revised after a Fable review (2026-12-09); awaiting user review.

## Goal

The removal sheet (`Sources/MonitorUI/Window/RemovalSheet.swift`, opened from the Projects
page's "Review and move to Trash…" button) reads like a report, not a Mac confirmation: a
wall of bullets with backticks, an orange "Loses:" line per item, a footnote, and a fixed
560×480 frame that leaves a large empty gap under a single item. Redesign it to look and
behave like the confirmations people know from Finder, Xcode and Mail.

Scope: the sheet only, all three phases (preview, running, finished). The Projects page, the
selection rules and the removal itself do not change.

## Decisions made in conversation

1. **Summary up front, details one click away.** An alert-style header with one line on what is
   lost overall, then a compact list with one row per item; each row has a disclosure
   triangle that shows its exact steps and losses (a worktree's ignored files are always shown).
2. **Short result when everything went well.** If every item was removed, one line and the
   collapsed list of original paths, closed with Return. (Closing by itself was the first
   choice; it was dropped because the 12-08 spec requires the original paths.) If anything was
   skipped or only partly done, the sheet shows only those items and why.
3. **Built as a SwiftUI sheet laid out like `NSAlert`** (not a real `NSAlert` with an accessory
   view, which handles phase changes poorly and is not covered by the offscreen snapshots;
   not `confirmationDialog`, which cannot show a list).

## Constraints that still bind (from the 2026-12-08 Projects spec and HANDOFF.md)

- "Read-only by default. Never delete or kill without an explicit user action and a preview."
  The preview stays; the destructive button is still the only control in the app that removes
  anything.
- "Worktree removal must show gitignored files that would be lost (`.env` is not counted as
  "work" by Claude's own cleanup)." Collapsed rows must therefore still show a worktree's
  ignored files (see "Worktree rows" below); the disclosure only adds the full list.
- Return never removes anything: the destructive button has no default-action shortcut.
- The destructive button stays disabled until every worktree's ignored files are listed, and
  for good when a listing failed (the reader unticks that worktree to remove the rest).
- Cancel (and Escape) closes the sheet and keeps the page's ticks; Cancel is disabled while
  removal runs, as today.

## Layout

### Preview

```
┌──────────────────────────────────────────────────────────────┐
│ [app icon    Move 3 items to the Trash?                       │
│  + caution]  1.2 GB. Worktrees lose git's record of them;     │
│              transcripts can no longer be resumed. Files can  │
│              be put back from the Trash.                      │
│ ┌──────────────────────────────────────────────────────────┐ │
│ │ ▸ [icon] add-quiet-river-4a1b2c                        │ │
│ │          Worktree · 167.3 MB · git record dropped         │ │
│ │          Ignored: node_modules/ 167.3 MB                  │ │
│ │ ▸ [icon] feat/add-quiet-river-4a1b2c                     │ │
│ │          Branch · merged into main                        │ │
│ │ ▸ [icon] Fix the parser                                   │ │
│ │          Transcript · 2.1 MB · can't be resumed           │ │
│ └──────────────────────────────────────────────────────────┘ │
│                                  [ Cancel ] [ Move to Trash ] │
└──────────────────────────────────────────────────────────────┘
```

- **Header.** Left: the app icon (`NSApp.applicationIconImage`, 64 pt) with a caution badge
  (`exclamationmark.triangle.fill`, yellow, bottom-right), the way `NSAlert` marks a critical
  alert; the badge is hidden from VoiceOver, the icon labelled "Warning". Right: the message in
  bold system font (`.headline`), then the informative text in `.callout`, secondary colour.
- **What counts as an item.** As today, `RemovalRequest.count` (`RemovalSelection.count`): a
  transcript that a ticked gone folder already covers is part of that folder, not an item.
  Such transcripts get no row of their own; their folder's row says "includes N transcripts"
  in its secondary line. So the list has exactly `count` rows, and the row sizes add up to the
  header's total.
- **Message.** "Move N items to the Trash?" when every item goes to the Trash. With at least
  one branch selected: "Remove N items?" (a branch is deleted, not moved).
- **Informative text.** Sentences, built from the kinds present:
  1. The total size (`RemovalSelection.bytes`, which counts a file once) followed by ".", when
     > 0; with any worktree of unknown size, "at least <size>".
  2. One sentence of losses, clauses in this order joined with "; ", each once, the first
     capitalised, ending with ".": "worktrees lose git's record of them" (any worktree);
     "branches are deleted, their commits stay in <default>" (any branch; <default> is the
     request's `defaultName`, else "the default branch"); "transcripts can no longer be
     resumed" (any transcript or gone folder); "file history loses rewind" (any file-history
     leftover).
  3. "The rest can be put back from the Trash." when anything goes to the Trash and a branch is
     selected, else "Files can be put back from the Trash." when anything goes to the Trash.
  This replaces today's footer. Its second half ("Transcripts work again only at their
  original path") is appended to the "Loses" text of transcript and gone-folder items.
- **Item list.** Not a SwiftUI `List` (it is greedy and does not size to its content): a
  `ScrollView` holding a `VStack` of rows with dividers, inside a rounded rectangle with the
  standard separator-colour border and the control background colour. Its height is the
  measured height of the `VStack` (`onGeometryChange`), capped at 320 pt; past that it
  scrolls. It re-measures when a row expands. The sheet's width is fixed at 520 pt and its
  height fits its content, so a single item leaves no empty gap.
- **Row, collapsed.** A disclosure chevron (`DisclosureGroup`), the item's icon in its tone
  colour, the title in `.body` (one line, truncated in the middle, full title in its tooltip),
  then one secondary line in `.caption`: "<Kind> · <size> · <short loss>".
  - Icon, tone and title are those of the item's row on the Projects page, copied into the
    request when it is built in `ProjectsView.bar` (the page has the rows at hand). The sheet
    never looks them up, so they stay right in the finished phase after the rows are gone.
    The icon carries the row's `iconHelp` as its accessibility label.
  - Kind words (`RemovalText.kindLabel`): Worktree, Branch, Transcript, Gone folder, File
    history, Task output, Session folder.
  - Size: the row's `Removable.bytes`; omitted for branches; "size unknown" for a worktree
    whose size was not measured (`WorktreeReport.sizeBytes == nil`, carried in the request as
    an optional, so it is not shown as 0).
  - Short losses (`RemovalText.shortLoss`): worktree "git record dropped"; branch "merged into
    <default>"; transcript "can't be resumed"; gone folder "N sessions can't be resumed",
    N being the number of sessions in the folder (carried in the request; plus "includes M
    transcripts" when it covers ticked transcript rows); file history "rewind lost"; task
    output "logs removed"; session folder "nothing lost".
- **Worktree rows: ignored files are always on screen,** never behind the disclosure, as
  today, so the HANDOFF rule holds with the row collapsed. Under the secondary line, in
  `.caption`, the full `RemovalText.ignoredLines` list: every listed entry (`IgnoredSummary.top`,
  up to 10, largest first) as "<path> · <size>" ("?" when `du` gave no size), then "+N more ·
  <size>" from `restCount`/`restBytes`. While the listing runs: "Listing ignored files…" with
  a small spinner (labelled for VoiceOver). When it failed: "Ignored files could not be
  listed" in red. When there are none: "No ignored files". (A worktree with secret-like
  ignored files such as `.env` is never removable, so none appear here.)
- **Row, expanded.** Indented under the title, in `.caption`, secondary colour: the steps as
  plain sentences, one per line (no bullets; git commands in `.monospaced()` instead of
  backticks), then "Loses: …" in the same colour (not orange). Texts come from
  `RemovalText.entry`, reworded only to drop the backticks.
- **Buttons,** bottom right, regular size: "Cancel" (`.cancelAction`), then the destructive
  button: "Move to Trash", or "Remove" with branches. No item count in the button (it is in
  the message). While ignored files are still being listed, a small spinner sits left of
  Cancel. If a listing failed, one red line above the buttons: "The ignored files of <names>
  could not be listed: untick them to remove the rest."

### Running

The same header, message "Moving to the Trash…" ("Removing…" with branches), the informative
text replaced by a determinate progress bar and "Step k of n" (or "Waiting for the scan to
finish"). The list stays, dimmed and disabled (no expanding, skipped by VoiceOver). Both
buttons disabled; Escape does nothing.

### Finished

Counting: an item is removed when its `RemovalResult.outcome == .removed`, partly done when
`.partial`, skipped when `.skipped`. Transcripts covered by a removed folder are part of it,
as in the preview (`RemovalText.summary` already counts them so).

- **Every item removed:** a short success view, not an automatic close (owner decision
  2026-12-09: the 12-08 spec requires the original paths of trashed items). Message "N items
  moved to the Trash" ("N items removed" with branches), no list of items, then the collapsed
  "Moved to the Trash (N paths)" disclosure described below (absent when nothing went to the
  Trash, e.g. only branches), and one button "OK" (`.defaultAction` and `.cancelAction`), so
  Return closes it.
- **Otherwise:** the same header icon; message "N of M items removed" (M = the preview's item
  count, N = removed); informative text naming what follows, e.g. "1 skipped, 1 partly done:".
  The list shows only the skipped and partly-done items, not expandable, each with its reason
  as the secondary line ("Skipped: has new changes", "Partly done: branch deleted; its
  settings stay"). Below the list, when anything went to the Trash, a disclosure "Moved to the
  Trash (N paths)" lists the original path of each trashed file or folder, selectable,
  monospaced, with the hint "Use Finder's Put Back, or move them back to these paths."
  One button: "OK" (`.defaultAction` and `.cancelAction`: Return and Escape close the sheet
  here, which removes nothing).
- The sheet never closes by itself; only OK closes it. Cancel stays the only way out of the
  preview, as today.

## Code changes

- `RemovalRequest` items gain what the sheet shows: `title`, `systemImage`, `tone`, `iconHelp`
  (from the page row), `bytes: Int64?`, and for gone folders the session count and the number of
  covered transcript rows; the request gains `bytes` (the selection total) and drops covered
  transcript items from the rows it lists (they still go to the remover with their folder, as
  today). Filled in `ProjectsView.bar` from the page rows and the `rem` dictionary. The other
  places that build a request (`Sources/CCSessionMonitor/main.swift` `--sheet`, and
  `RemovalSheetTests`) are updated; the `--sheet results` sample keeps one skipped item so it
  shows the finished view.
- `RemovalText` gains pure functions, unit-tested: `message(_:count:)`,
  `informative(_:bytes:sizeUnknown:defaultName:)`, `kindLabel(_:)` (the existing private
  `kindName` for leftover kinds stays), `shortLoss(_:defaultName:sessions:coveredTranscripts:)`,
  `finishedMessage(_:count:)` and `reason(_:)` for a result. `entry` loses its backticks and
  appends the original-path sentence to transcript and gone-folder losses; `footer` is removed.
- `RemovalSheet` is restructured into `header`, `itemList`, `buttons` and the three phases;
  the snapshot size is no longer fixed (width 520, height fits).
- No change to `Remover`, `RemovalSelection` or the Projects page beyond building the richer
  request.

## Testing

- Unit tests for every new `RemovalText` function: message with and without branches;
  informative text per kind, clauses once and in order, capitalisation, "at least" with an
  unmeasured worktree, nil default name; kind labels and short losses per kind; finished
  message and reasons for skipped and partial results; `entry` has no backticks.
- Request building: covered transcripts get no row, row sizes add up to the header total,
  icon/title/tone copied from the page row.
- Existing behaviour kept, as tests: the destructive button is disabled until every
  worktree's ignored files are listed and stays disabled after a failure; it has no
  default-action shortcut; Cancel calls `onClose(nil)`; worktree rows show their ignored files
  while collapsed.
- Finished view: all removed gives the success view; anything skipped or partial gives the
  "N of M" view; the trashed-paths disclosure appears only when something went to the Trash.
- Snapshots (offscreen, as `RemovalSheetTests` does today) for: preview with one worktree,
  preview with a mixed selection including a branch and a gone folder covering transcripts,
  running, finished with a skipped and a partial item. Checked by eye after implementation
  with `CCSessionMonitor --snapshot … --sheet preview|results`, and once live in the
  installed app.

## Out of scope

- The Projects page, its checkboxes and selection bar.
- The wording and logic of what each removal step does.
- Undo beyond the Trash.
