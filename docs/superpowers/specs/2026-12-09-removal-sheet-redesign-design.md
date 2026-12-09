# Removal sheet: an idiomatic macOS confirmation

Date: 2026-12-09. Status: designed in conversation; awaiting user review.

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
   triangle that shows its exact steps, losses and ignored files.
2. **Close when everything went well.** If every item was removed, the sheet closes itself, as
   Finder does after a delete. If anything was skipped or only partly done, it stays open and
   shows only those items and why.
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
  alert. Right: the message in bold system font (`.headline`), then the informative text in
  `.callout`, secondary colour.
- **Message.** "Move N items to the Trash?" when every item goes to the Trash. With at least
  one branch selected: "Remove N items?" (a branch is deleted, not moved). N is
  `RemovalRequest.count`, as today.
- **Informative text,** built from the kinds present, in this order, each clause once:
  1. the total size (`RemovalSelection.bytes`, which counts a file once), when > 0;
  2. "Worktrees lose git's record of them" (any worktree);
  3. "branches are deleted; their commits stay in <default>" (any branch);
  4. "transcripts can no longer be resumed" (any transcript or gone folder);
  5. "file history loses rewind" (any file-history leftover);
  6. then "Files can be put back from the Trash." when anything goes to the Trash. This
     replaces today's footer; its second half ("Transcripts work again only at their original
     path") moves into the transcript and gone-folder rows' details.
- **List.** A bordered, inset list (`List` with `.listStyle(.bordered)` and alternating rows
  off), one row per request item in page order. It grows with its content up to 320 pt, then
  scrolls. The sheet's width is fixed at 520 pt; its height fits its content (no fixed
  height, so no empty gap).
- **Row, collapsed.** A disclosure triangle (`DisclosureGroup`), the item's icon in its tone
  colour (the same `systemImage`/`tone` as its row on the Projects page, looked up with
  `Store.projectRow(row id)`; by kind if the row is gone), the name in `.body`, then one
  secondary line in `.caption`: "<Kind> · <size> · <short loss>". Short losses: worktree "git
  record dropped"; branch "merged into <default>"; transcript "can't be resumed"; gone folder
  "N sessions can't be resumed"; file history "rewind lost"; task output "logs removed";
  session folder "nothing lost". Size is the `Removable.bytes` of the row, omitted when 0
  (branches).
- **Worktree rows** add a second secondary line, always visible: "Ignored: " and the first
  ignored entries with sizes, as many as fit on one line, then "+N more". Secret-like ignored
  files (`WorktreeReport.secretLikeIgnored`, e.g. `.env`) come first and in orange. While the
  listing runs: "Listing ignored files…" with a small spinner. When it failed: "Ignored files
  could not be listed" in red. When there are none: "No ignored files".
- **Row, expanded.** Indented under the name, in `.caption`, secondary colour: the steps as
  plain sentences, one per line (no bullets; git commands in `.monospaced()` instead of
  backticks), then "Loses: …" in the same colour (not orange), then for worktrees the full
  ignored list (`RemovalText.ignoredLines`). Texts come from `RemovalText.entry`, reworded
  only to drop the backticks.
- **Buttons,** bottom right, regular size: "Cancel" (`.cancelAction`), then the destructive
  button: "Move to Trash", or "Remove" with branches. No item count in the button (it is in
  the message). While ignored files are still being listed, a small spinner sits left of
  Cancel. If a listing failed, one red line above the buttons, as today: "The ignored files of
  <name> could not be listed: untick it to remove the rest."

### Running

The same header, message "Moving to the Trash…" ("Removing…" with branches), the informative
text replaced by a determinate progress bar and "Step k of n" (or "Waiting for the scan to
finish"). The list stays, dimmed. Both buttons disabled.

### Finished

- **Every item removed** (each `RemovalResult.outcome == .removed`): the sheet calls
  `onClose(results)` and closes. The page clears its ticks, as it does today on Done.
- **Otherwise:** the header icon becomes the app icon with the caution badge, message
  "N of M items removed", informative text "These were not removed:". The list shows only the
  skipped and partly-done items, each with its reason as the secondary line (from
  `RemovalResult.outcome`). Below the list a disclosure "Moved to the Trash (N)" lists the
  original paths of everything that went to the Trash, selectable, monospaced, with the hint
  "Use Finder's Put Back to restore them." One button: "OK" (`.defaultAction`; Return closes
  the sheet here, which removes nothing).

## Code changes

- `RemovalRequest` gains `bytes: Int64` (the selection total) and per-item `bytes`, filled
  where it is built in `ProjectsView.bar` from the same `rem` dictionary.
- `RemovalText` gains pure functions, unit-tested: `message(_ items:count:)`,
  `informative(_ items:bytes:defaultName:)`, `kindLabel(_:)` (the "Worktree"/"Branch"… word; the existing private `kindName` stays), `shortLoss(_:defaultName:)`,
  `ignoredLine(_:secretLike:)`. `entry` loses its backticks; `footer` is removed.
- `RemovalSheet` gains a pure `static func closesItself(_ results: [RemovalResult]) -> Bool`
  and is restructured into `header`, `itemList`, `buttons` and the three phases.
- No change to `Remover`, `RemovalSelection` or the Projects page beyond filling the new
  request fields.

## Testing

- Unit tests for every new `RemovalText` function: message with and without branches;
  informative clauses per kind, each once and in order; short losses per kind; the ignored
  line with secret-like files first, with "+N more", while listing, failed, empty.
- `closesItself`: true when all removed; false with any skipped or partial result.
- Existing behaviour kept, as tests: the destructive button is disabled until every
  worktree's ignored files are listed and stays disabled after a failure; it has no
  default-action shortcut; Cancel calls `onClose(nil)`.
- Snapshots (offscreen, as `RemovalSheetTests` does today) for: preview with one worktree,
  preview with a mixed selection including a branch, running, finished with a skipped item.
  Checked by eye after implementation with `CCSessionMonitor --snapshot … --sheet
  preview|results`, and once live in the installed app.

## Out of scope

- The Projects page, its checkboxes and selection bar.
- The wording and logic of what each removal step does.
- Undo beyond the Trash.
