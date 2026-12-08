# Projects view: everything a project left behind, and what can go

Date: 2026-12-08. Status: designed in conversation with mockups (sessions grouped by project,
then a per-project cleanup page); revised after Fable spec review (log
`~/.claude/review-log/2026-12/*-fable-review-cc-session-monitor.md`); awaiting user review.

## Goal

One place per project (git repo) that shows its sessions, worktrees, branches, transcripts
and other session leftovers, and marks which of them are stale and safe to remove.

Two phases, each its own plan:

1. **Read-only Projects view.** A new sidebar section with a project list and a project page.
   Actions: Reveal in Finder and Copy, as everywhere else in the window.
2. **Removal.** Checkboxes, a selection bar and a preview sheet; removal only on an explicit
   click in the preview.

Phase 1 must not depend on phase 2. Phase 2 reuses phase 1's data and adds actions, plus the
few extra facts listed under "Data phase 2 adds".

## Constraints (HANDOFF.md, verbatim)

- "Read-only by default. Never delete or kill without an explicit user action and a preview."
- "Worktree removal must show gitignored files that would be lost (`.env` is not counted as
  "work" by Claude's own cleanup)."
- "Transcripts are plaintext and can contain secrets: index metadata, never copy content into
  the tool's own logs or database."

From these, for this feature:

- File history (`~/.claude/file-history/<session>/`) holds copies of the user's files. It is
  listed and measured (names, sizes, dates) and never opened.
- Session titles (`custom-title.json`, see "Session names") may be generated from the
  conversation, so they are treated like task labels: read when shown, kept in memory only,
  never written to the cache or `--json`.
- Every path the app removes is checked with `lstat` and must lie inside the root its kind
  lives under (table below). Symbolic links are never followed and never removed. A path taken
  from transcript text is never removed on that basis alone.
- Phase 1 runs git as today, through `Run.gitOut` in `Leftovers.swift`: `GIT_OPTIONAL_LOCKS=0`,
  a scrubbed environment, `GIT_NO_LAZY_FETCH=1`, `core.fsmonitor=false`. Phase 2's git writes
  go through the same function and also pass `-c core.hooksPath=/dev/null`, so an inspected
  repo's hooks (e.g. `reference-transaction` on a ref delete) do not run.

## What a project is

A project is a git repository root. Its key is the repo path, resolved (`realpath`), so
`/tmp` and `/private/tmp` or a symlinked folder give one project.

### Repos

Every directory directly under `--projects-dir` with a `.git` folder is a repo (today only
their worktrees are scanned). Plus any repo root reached from a session cwd below.

### Assigning a path to a project

For a path `p` (a live session's cwd, the cwd recorded in a transcript, a transcript folder's
cwd):

1. If `p` is, or is under, `<repo>/.claude/worktrees/<name>` (or one nested level, as the
   worktree scan does) for a known repo, it belongs to that repo, whether or not the folder
   still exists. This rule comes first, so a worktree's own `.git` file does not make it a
   project.
2. Else walk up from `p` (existing part only, `lstat`, no git) to the first directory whose
   `.git` is a folder. A `.git` file (a worktree or submodule outside `.claude/worktrees`)
   is stepped over. That directory is the project.
3. Else, when `p` no longer exists and no existing ancestor is a repo, it goes to a
   **gone project** keyed by `p`'s full path, named after its last component, marked
   "folder gone".
4. Else "No repo". A transcript folder whose cwd is unknown (`undetermined`, nil) goes to
   "No repo" with an "unknown folder" tag.

| Artefact | Assigned by |
| --- | --- |
| Live session | its cwd |
| Ended session (transcript) | the cwd recorded in its transcript; for a transcript outside the scan window, its folder's cwd |
| Worktree | the repo it was found under, after checking it is a linked worktree of that repo (`git worktree list --porcelain` of the repo includes its path); otherwise it is shown under "No repo" as "not a worktree of this repo" and never selectable |
| Branch | the repo it is a local branch of |
| Transcript folder | its cwd |
| File history, session folder, task output | its session's project; with no transcript for the session, "No repo" as "no session" |

A transcript folder can hold sessions of different cwds; each session is assigned on its own.
The 20 session ids that have transcripts in two folders appear once, as the scanner already
dedupes them; the row lists both files.

## Artefacts and when each is removable

Numbers measured on the author's machine on 2026-12-04/08, for scale.

"In use" for a session means: live per `~/.claude/sessions` (a pid that is alive). When
`stats.sessionsDirError` is set the live list is incomplete, and then **nothing tied to a
session is selectable** (worktrees already get `live_sessions_unknown`; the same applies to
transcripts, folders, file history, session folders and task output).

| Artefact | Root it must be under | Removable when | Loses | Here |
| --- | --- | --- | --- | --- |
| Worktree | `<repo>/.claude/worktrees/` | `safeToRemove` today (clean, HEAD on a branch, nothing unpushed, no live session, no secret-like ignored files, no unchecked submodules, no git error), and not in use by a subagent (below), and not locked | git's record of the worktree (restore from the Trash gives a plain folder, not a worktree); its ignored files go to the Trash with it | 50, 11.8 GB; 23 safe, 5.6 GB |
| Branch | local branches of the repo | merged and not "no own commits" (below), not checked out in any worktree `git worktree list` reports (main checkout included) | nothing: its commits are in the default branch | not measured |
| Transcript | `~/.claude/projects/` | its session is not in use | `claude --resume` of that session; the session in the desktop app's list; its history in this app | 779 main transcripts, 5.6 GB in all |
| Transcript folder of a gone cwd | `~/.claude/projects/` | its cwd is gone, none of its sessions is in use, and it holds no `memory/` folder | all its sessions as above | 295 folders, 2.6 GB |
| File history | `~/.claude/file-history/` | its session is not in use | rewind of that session's edits | 76 folders, 73 MB |
| Task output | `/private/tmp/claude-<uid>/` | its task is closed and its session is not in use; the path is a regular file (not a link) inside the root | the task's output log | 1.9 MB in regular files; 244 of 603 entries there are links to subagent transcripts and are never touched |
| Session folder | `~/.claude/session-env/` | its session is not in use | nothing (all empty here) | 140, 0 B |

Notes:

- **Auto-memory.** 46 transcript folders here hold a `memory/` folder (Claude Code's
  per-project memory). Such a folder is never offered for removal as a whole; its transcripts
  can still be removed one by one. The memory folder is shown as "memory, kept".
- **Worktrees used by a subagent.** A live session whose cwd is the repo root can run a
  subagent in `<repo>/.claude/worktrees/agent-*`. Between commits that worktree is clean and
  safe by today's checks. So a worktree also counts as in use when any live session's
  transcript or subagent transcript records it as a cwd, or when anything in it was modified
  in the last 30 minutes (folder and `.git` index mtime). Shown as "in use (subagent)".
- **Default branch.** The target of `refs/remotes/origin/HEAD` (e.g. `origin/main`), else
  local `main`, else local `master`, else none (then no branch is "merged"). One ref, no
  "upstream of the default".
- **Merged.** `git merge-base --is-ancestor <branch tip> <default>` succeeds. A merged branch
  that never moved since it was created (its reflog holds only the creation entry) is tagged
  "no own commits" in gray and is not selectable: it is probably about to be used. A branch
  without a reflog counts as merged. Squash- or rebase-merged branches look unmerged and show "N commits not in
  main", not selectable; detecting them is out of scope.
- **A worktree's own branch** becomes selectable only together with its worktree, and is
  removed only after the worktree step succeeded.
- **Detached HEAD.** Red when HEAD is on no branch and not reachable from any branch (today's
  `head_not_on_any_branch` blocker); a detached HEAD reachable from a branch is safe, as today.
- **Scan window.** Transcripts are read for the last `--days` (14). Older ones are listed
  from the folder listing (name, size, date) with their folder's cwd. Today a folder whose cwd
  exists gets no size and is dropped from the report (`Leftovers.swift`, `Scanner.swift`):
  phase 1 keeps all folders and sizes them.
- Claude Code appears to delete transcripts and file history after `cleanupPeriodDays`
  (default 30): no file history here is older than 30 days, and only 4 main transcripts are.
  Unverified; the view does not rely on it.

## Session names

Live sessions: `name` from the session file, as today. Ended sessions: the `customTitle` value
of `<session>/custom-title.json` when present, else the first 8 characters of the session id
and the end date. 539 of 779 transcripts here have such a file, so the title is likely set
automatically, possibly from the conversation; hence the in-memory-only rule above.

## Data model

- New core type `ProjectInventory`, built by a new scan step from the report's live sessions,
  transcript summaries, leftovers, plus branch, leftover-file and folder listings. It is not
  part of `Report` and not in `ccsm --json` (schemaVersion 1 is unchanged); a `ccsm --projects`
  text listing may follow in planning if useful.
- Built on the full scan (start, every 10 min, refresh). The 10 s fast scan updates only the
  "in use" state of rows (live sessions), as `Merge` does for worktrees today.
- Rows that hold session-derived text (titles) carry it in memory only.

## Window

A new first sidebar item, **Projects**. The existing sections stay as cross-project tables.

### Project list (left column of the section)

One row per project: a repo icon and name, and one line of totals ("1 waiting · 2.4 GB
removable", "folder gone · 410 MB"). Order: projects with something that needs you (waiting
session, stuck task) first, then by removable size, then by name. Gone projects are collapsed
into one "+ N gone folders" row with their total size; selecting it shows a page whose only
group is **Gone folders**, one row per folder (path, sessions, size, age, tags such as
"memory, kept").

### Project page

Header: project name, path, "X removable · Y in use". Then groups, in this order, each with a
small gray label and no column headers. Rows read on their own: icon, name, tags right after
the name, muted details at the right edge (size, age, the session or checkout it belongs to).

1. **Live**: live sessions, with their worktree and background tasks as indented lines.
2. **Worktrees**: every worktree; blocked ones say why (uncommitted file count, unpushed
   count, `.env` names, locked, in use by a subagent).
3. **Branches**: merged first, then "no own commits", then unmerged with their count.
4. **Transcripts**: one row per session (name, size including subagents, ended age, subagent
   count, the worktree it ran in); more than 20 ended rows fold into "+ N more ended · size".
5. **Leftovers of ended sessions**: file history, task output, session folders, one summary
   row each ("File history of 14 sessions · 61 MB"), expandable to one line per session.

Selecting a row shows it in the existing inspector (Reveal in Finder, Copy path).

### Colours and icons (GitHub conventions)

| Colour | Meaning | Examples |
| --- | --- | --- |
| green | open, in use | busy session, worktree in use, running task |
| purple | done, safe to remove | safe worktree, merged branch, ended session, gone folder, leftovers |
| amber | needs you or a look | waiting session, uncommitted, unpushed, `.env`, locked, long session, large context |
| red | stuck or broken | stuck task, detached HEAD not on any branch, git error, repo gone |
| gray | idle, unknown | idle session, "no session", "no own commits", "unknown folder" |

SF Symbols: `arrow.triangle.branch` (worktree or branch in use), `arrow.triangle.merge`
(safe, merged), `arrow.triangle.pull` (unmerged branch), `book.closed` (repo). Uncommitted
and unpushed get the nearest symbols (`doc.badge.ellipsis`, `arrow.up.circle`); custom
symbols only if these read badly in a snapshot.

Tags are as wide as their text (4 pt horizontal padding), tinted with the row's colour family,
and follow the name.

## Phase 2: removal

### Data phase 2 adds

- For a worktree in the preview: its uncommitted paths (up to 3, then "+N") and a summary of
  its ignored files: top-level ignored folders and files with sizes (`git ls-files --others
  --ignored --exclude-standard --directory`), not every file, so `node_modules` is one line.
- For a branch: its tip sha at check time.

### Selection and preview

- Selectable rows get a checkbox. Nothing starts ticked. "Select all safe" ticks safe
  worktrees, merged branches (with their worktree when they have one) and leftover rows;
  never transcripts and never gone folders.
- A bar at the bottom: "N selected · size", "Select all safe", "Review and move to Trash…".
- **Preview sheet** lists every step per item, what is lost and where it goes; the only
  removing control is in the sheet.

### Steps

Each item is checked again right before its step, with the same rules as the listing (still
safe, session still not in use, tip unchanged, still inside its root, still not a link). A
changed item is skipped and reported. Items run one at a time.

- **Worktree:** move the folder to the Trash (`FileManager.trashItem`); then, only after
  confirming nothing is left at the path, `git worktree remove --force <path>` drops that
  one worktree's record (checked: with the folder gone it touches only that entry, not other
  worktrees). Not `git worktree prune` (it drops every worktree whose folder is missing, e.g.
  on an unmounted volume) and not `git worktree remove` on a present folder (it deletes
  outright). The preview says: restoring the folder from the Trash gives back the files, not a
  worktree (checked: `git worktree repair` cannot reconnect it once the record is gone).
- **Branch:** `git update-ref -d refs/heads/<name> <tip sha>` right after re-running the
  merged check. The sha pins the tip, so a branch that moved since the check is not deleted.
  (`git branch -d` is not used: it checks against the upstream or the current HEAD of the
  checkout, not the default branch.) A worktree's own branch runs only after its worktree
  step succeeded.
- **Transcript:** the `.jsonl` and its `<session>/` folder go to the Trash. Of a session with
  two transcripts, both go.
- **Gone folder:** the folder goes to the Trash.
- **File history, session folder, task output:** each goes to the Trash.
- A volume without a Trash: `trashItem` fails, the item is skipped and reported; nothing is
  deleted outright.

### Results

A summary line ("Removed 5, skipped 1: vat-rates has new changes"), and for each trashed item
its original path, so it can be put back by hand if Finder's "Put Back" is not offered.
Restoring is by the Trash only; transcripts work again only at their original path.

### Docs

Phase 2 invalidates README statements: "Read-only", "never writes" (git row), "deletes
nothing but its own leftover temporary cache files" and "any cleanup action" under "Not yet".
They are rewritten in that plan.

## Testing

- Core: project assignment (cwd in repo, in a worktree, in a nested worktree, worktree
  folder gone, submodule, symlinked repo path, no repo, gone cwd, unknown cwd); worktree
  membership check (a clone under `.claude/worktrees` is not a worktree of the repo); branch
  checks against fixture repos (merged, unmerged, no own commits, checked out in a worktree,
  squash-merged reads unmerged, no default branch); "in use" with an incomplete live list;
  subagent-in-worktree rule; leftovers by session id; orphans; sizes; nothing opened under
  `file-history`; links under the tmp root are never followed.
- UI: snapshots of the project list, a project page and the gone-folders page from sample
  data, light and dark.
- Phase 2: each step against fixture repos and temp dirs; re-check skips a changed item; a
  moved branch tip is not deleted; another worktree with a missing folder keeps its record; a
  link or an out-of-root path is refused; a folder with `memory/` is never removed whole;
  nothing outside the selection is touched.

## Out of scope

Squash-merge detection, remote branches, stopping tasks, jump to session, age-based "stale"
rules beyond the checks above, and any automatic or scheduled removal.
