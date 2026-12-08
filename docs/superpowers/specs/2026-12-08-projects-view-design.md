# Projects view: everything a project left behind, and what can go

Date: 2026-12-08. Status: designed in conversation with mockups (sessions grouped by project,
then a per-project cleanup page); awaiting user review.

## Goal

One place per project (git repo) that shows its sessions, worktrees, branches, transcripts
and other session leftovers, and marks which of them are stale and safe to remove.

Two phases, each its own plan:

1. **Read-only Projects view.** A new sidebar section with a project list and a project page.
   Actions: Reveal in Finder and Copy, as everywhere else in the window.
2. **Removal.** Checkboxes, a selection bar and a preview sheet; removal only on an explicit
   click in the preview. This replaces "any cleanup action" in the README's "Not yet" list.

Phase 1 must not depend on phase 2. Phase 2 reuses phase 1's data unchanged and adds only
actions.

## Constraints (HANDOFF.md, verbatim)

- "Read-only by default. Never delete or kill without an explicit user action and a preview."
- "Worktree removal must show gitignored files that would be lost (`.env` is not counted as
  "work" by Claude's own cleanup)."
- "Transcripts are plaintext and can contain secrets: index metadata, never copy content into
  the tool's own logs or database."

From these, for this feature:

- File history (`~/.claude/file-history/<session>/`) holds copies of the user's files. It is
  listed and measured (names, sizes, dates) and never opened.
- Git runs with `GIT_OPTIONAL_LOCKS=0` in phase 1, as today. Phase 2 is the only code that
  changes anything on disk outside the app's own cache.

## What a project is

A project is a git repository root. Its key is the repo path.

| Artefact | Belongs to the project when |
| --- | --- |
| Live session | its cwd is the repo or inside it, including `<repo>/.claude/worktrees/<name>` (one nested level too, as the worktree scan does) |
| Ended session (transcript) | the cwd recorded in the transcript matches the same rule |
| Worktree | it is found under `<repo>/.claude/worktrees` (already true) |
| Branch | it is a local branch of the repo |
| Transcript folder | its recorded cwd matches the rule; a folder whose cwd is gone goes to a project named after the last path component, marked "folder gone" |
| File history, session folder, task output | its session belongs to the project |

The repo root of a cwd is found by walking up the path to the first directory holding a
`.git` entry (file or folder), using `lstat` only; no git call. A cwd outside any repo goes
to "No repo". Repos are discovered as today (children of `--projects-dir`) plus any root
found this way.

## Artefacts and when each is removable

Numbers measured on the author's machine on 2026-12-04/08, for scale.

| Artefact | Where | Removable when | Loses | Here |
| --- | --- | --- | --- | --- |
| Worktree | `<repo>/.claude/worktrees/*` | no blockers (`safeToRemove` today: clean, HEAD on a branch, nothing unpushed, no live session, no secret-like ignored files, no unchecked submodules, no git error) | its ignored files (listed) | 50, 11.8 GB; 23 safe, 5.6 GB |
| Branch | local refs of the repo | tip is an ancestor of the default branch or of its upstream; not checked out in the main checkout or in a worktree that stays | nothing (commits are in the default branch) | not yet measured |
| Transcript | `~/.claude/projects/<folder>/<session>.jsonl` plus `<session>/` (subagents, title) | its session is not live | `claude --resume` of that session; its history in this app | 5.6 GB in all; 385 folders |
| Transcript folder of a gone cwd | `~/.claude/projects/<folder>/` | the cwd no longer exists (today's `gone`) | as above, for all its sessions | 295 folders, 2.6 GB |
| File history | `~/.claude/file-history/<session>/` | its session is not live | rewind of that session's edits | 76 folders, 73 MB |
| Task output | the task's `outputPath` (under `/private/tmp/claude-<uid>/…`) | its task is closed, or its session ended | the task's output log | 7.8 MB |
| Session folder | `~/.claude/session-env/<session>/` | its session is not live | nothing (all empty here) | 140, 0 B |

Notes:

- **Branch check.** Default branch = `refs/remotes/origin/HEAD` target, else `main`, else
  `master`. A branch is merged when `git merge-base --is-ancestor <branch> <default>` (or the
  default's upstream) succeeds. Squash- or rebase-merged branches look unmerged and are shown
  as "N commits not in main", not selectable. Detecting them is out of scope.
- **A worktree's own branch** is listed with the branch rows and is merged-checked like any
  other; it becomes selectable when its worktree is selected for removal in the same batch.
- **Live sessions and their worktrees, transcripts and files are never selectable.**
- **Scan window.** Transcripts are read for the last `--days` (14). Older transcripts are
  listed from the folder listing (name, size, date) without their summary; a worktree whose
  last session is older shows "no session in the last 14 days" rather than a name.
- Claude Code appears to delete transcripts and file history after `cleanupPeriodDays`
  (default 30): no file history here is older than 30 days, and only 4 main transcripts are.
  Unverified; the view does not rely on it.

## Session names

Live sessions: `name` from the session file, as today. Ended sessions: the `customTitle` value of
`<session>/custom-title.json` when present (539 such files here) (set by renaming a session; metadata, not
transcript content), else the first 8 characters of the session id and the end date. No
prompt text is ever used as a name.

## Window

A new first sidebar item, **Projects**. The existing sections stay as cross-project tables.

### Project list (left column of the section)

One row per project: a repo icon and name, and one line of totals ("1 waiting · 2.4 GB
removable", "folder gone · 410 MB"). Order: projects with something that needs you (waiting
session, stuck task) first, then by removable size, then by name. Projects whose folder is gone
are collapsed into one "+ N gone folders" row with their total size; selecting it shows them as
one page.

### Project page

Header: project name, path, "X removable · Y in use". Then groups, in this order, each with a
small gray label and no column headers. Rows read on their own: icon, name, tags right after
the name, muted details at the right edge (size, age, the session or checkout it belongs to).

1. **Live**: live sessions, with their worktree and background tasks as indented lines.
2. **Worktrees**: every worktree; blocked ones say why (dirty file paths, up to 3 then "+N";
   unpushed count; `.env` names).
3. **Branches with nothing unmerged**, then unmerged ones with their count.
4. **Transcripts**: one row per session (name, size including subagents, ended age, subagent
   count, the worktree it ran in); more than 20 ended rows fold into "+ N more ended · size".
5. **Leftovers of ended sessions**: file history, task output, session folders, one summary
   row each ("File history of 14 sessions · 61 MB").

Selecting a row shows it in the existing inspector (Reveal in Finder, Copy path).

### Colours and icons (GitHub conventions)

| Colour | Meaning | Examples |
| --- | --- | --- |
| green | open, in use | busy session, worktree with a live session, running task |
| purple | done, safe to remove | safe worktree, merged branch, ended session, gone folder, leftovers |
| amber | needs you or a look | waiting session, uncommitted, unpushed, `.env`, long session, large context |
| red | stuck or broken | stuck task, detached HEAD, git error, repo gone |
| gray | idle, unknown | idle session, "no session" |

SF Symbols: `arrow.triangle.branch` (worktree or branch in use), `arrow.triangle.merge`
(safe, merged), `arrow.triangle.pull` (unmerged branch), `book.closed` (repo). Uncommitted
and unpushed get the nearest symbols (`doc.badge.ellipsis`, `arrow.up.circle`); custom
symbols only if these read badly in a snapshot.

Tags are as wide as their text (4 pt horizontal padding), tinted with the row's colour family,
and follow the name.

## Phase 2: removal

- Selectable rows get a checkbox. Nothing starts ticked. "Select all safe" ticks every safe
  worktree, merged branch and leftover row, never transcripts. (The mockups showed safe rows
  pre-ticked; unticked is the more cautious default.)
- A bar at the bottom: "N selected · size", "Select all safe", "Review and move to Trash…".
- **Preview sheet** lists every step per item and what is lost; the only removing control is
  in the sheet.
- Steps:
  - worktree: the folder goes to the Trash, then `git worktree prune` drops git's record of it,
    so the folder (ignored files included) can be restored from the Trash. Not
    `git worktree remove`: it deletes outright. The preview lists the ignored files. Restoring
    the folder from the Trash needs `git worktree repair` to reconnect it; the preview says so.
  - branch: `git branch -d <name>` (never `-D`); git refuses an unmerged branch.
  - transcript, file history, session folder, task output: move to the Trash
    (`FileManager.trashItem`).
- Before each step the item is checked again (still safe, session still not live); a changed
  item is skipped and reported.
- No undo beyond the Trash. A deleted branch is not in the Trash; its commits are in the
  default branch.
- Results: a summary line ("Removed 5, skipped 1: vat-rates has new changes").

## Testing

- Core: project assignment (cwd in repo, in worktree, nested worktree, no repo, gone cwd);
  branch merged check against fixture repos (merged, unmerged, checked out, squash-merged reads
  unmerged); leftovers by session id; sizes; nothing opened under `file-history`.
- UI: snapshots of the project list and page from sample data, light and dark.
- Phase 2: each step against fixture repos and temp dirs; re-check skips a changed item;
  `git branch -d` refusal surfaces; nothing outside the selection is touched.

## Out of scope

Squash-merge detection, remote branches, stopping tasks, jump to session, age-based "stale"
rules beyond the checks above, and any automatic or scheduled removal.
