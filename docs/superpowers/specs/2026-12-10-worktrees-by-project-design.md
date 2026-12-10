# Worktrees grouped by project — design

Approved by the user 2026-12-10.

## Goal

Cleanup › Worktrees shows worktrees nested under their project instead of one flat list.

## Table

- SwiftUI `Table(of: WorktreeNode.self, selection:, sortOrder:)` with `DisclosureTableRow` per project.
- `WorktreeNode` is either `.project(WorktreeGroup)` or `.worktree(WorktreeRow)`.
- Grouping key: `WorktreeRow.repo` (the repo path). Project name: last path component of the repo path.
- Project row: `name (N)` in the Worktree column; Status pill `K of N safe` (green when all safe, orange otherwise);
  Size = total of the shown worktrees' known sizes (`?` when none is known); Modified = newest (smallest `ageDays`).
- Worktree rows are named by the worktree only (`brave-lovelace-7c3e1f`, not `web-client › brave-lovelace-7c3e1f`):
  the part after `/.claude/worktrees/`, else the path's last component.
- Aggregates (count, size, safe, newest) are over the worktrees shown under the project (after filter and chip).

## Sort

The clicked column sorts worktrees within a project, and projects by an aggregate of the same column:
Worktree → project name; Status → number of blocked worktrees; Size → total size (unknown last); Modified → newest.
Ties fall back to name. Default: Size, largest first (as before). Switching section restores the default (as before).

## Filter and chips

- Chips (All / Safe / Blocked) and their counts are unchanged: they count worktrees.
- A worktree shows when it passes the chip and the filter text matches its own strings or its project name.
- A project with no shown worktrees disappears. Empty-state texts are unchanged.

## Expansion

- Per-window `WorktreeExpansion` object owned by `MainWindow` (like `TableOrders`), so it survives section switches
  and closing/reopening the window.
- It stores only the user's toggles. An untouched project is expanded iff any of its worktrees (shown or not) is blocked.
- While filter text is typed, every shown project is expanded; toggles made while filtering are kept separately and
  dropped when the filter is cleared.
- A route (e.g. from the popover) that selects a worktree expands its project.
- Collapsing a project drops a selected worktree inside it (the selection keeps only visible rows).

## Details pane

- Project row: title = project name, subtitle = `N worktrees`; facts: Repo (path), Worktrees, Safe (`K · size`),
  Total size, Newest modified. No actions.
- Worktree row: unchanged, plus an "Open in <Terminal>" button that opens a terminal at the worktree folder.
  The terminal is the last one picked, else the first installed of Terminal, iTerm, Ghostty, Warp, WezTerm, kitty,
  Alacritty. A menu on the button lists the other installed ones; picking one opens it and remembers it.
  A missing folder shows the usual "No longer exists" note.

## Testing

Pure functions with temp/sample data only: grouping, aggregates, sorting (each column, both directions), filtering,
chip, visible ids, expansion defaults/toggles/filtering/reveal, terminal choice. One hosted-window test that the
expansion survives close/reopen. Committed tests never touch ~/.claude, ~/Projects or the real Trash.
