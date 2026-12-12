# cc-session-doctor

Scanner for Claude Code sessions (CLI and desktop Code tab): what is live, what
waits on you, which background tasks are stuck, which sessions are too long or token-heavy,
and which worktrees and transcript folders are left behind. Research and design notes:
[HANDOFF.md](HANDOFF.md). It changes nothing on its own: the Projects view can move items you tick to the Trash, after a preview.

## Install

Download the signed and notarized `.dmg` from [ccsessiondoctor.app](https://ccsessiondoctor.app) or the
[releases](https://github.com/dmytro-vovk/cc-session-doctor/releases), and drag the app to Applications
(macOS 15+, Apple Silicon). The CLI and MCP server ship inside it:
`/Applications/CCSessionDoctor.app/Contents/MacOS/ccsd`.

The app asks GitHub whether a newer release is out
(`api.github.com/repos/dmytro-vovk/cc-session-doctor/releases/latest`, nothing sent but the request
itself): about once a day, and again shortly after the screen is unlocked if the last check is over an
hour old. If there is one, it posts a notification that opens the site, repeated at the first unlock of
each day until you update; nothing is downloaded or installed.
Turn it off with "Check for updates" in the popover's gear menu. Builds without a version (`swift run`)
never check, and `ccsd` and the MCP server make no network requests.

## Build and run

```bash
swift build -c release
.build/release/ccsd                  # text summary
.build/release/ccsd --json           # full report, schemaVersion 1
.build/release/ccsd --no-leftovers   # skip worktree/transcript-folder inventory
```

`--cache` reuses and updates the app's transcript cache (see below), so the CLI reads only
new bytes too. With `--days` 14 or more (the app's window), it also drops cache entries for
transcripts of the scanned claude dir that are outside the scan window, like the app's full scan;
a shorter `--days` keeps them, so the app does not have to reread them. Entries from other claude
dirs are kept. `--bench` runs a cold scan, a warm scan, a save, a reload and a scan after it,
and prints timings and memory footprint.

### Transcript cache

`~/Library/Caches/cc-session-doctor/transcripts-v1.plist` (directory created `0700`, file `0600`,
about 17 MB for 736 transcripts). It holds per-file read offsets, device/inode/size, counters,
timestamps, token counts, 64-bit hashes of message ids, tool/task ids, byte offsets of tool-call lines, tool names,
task end statuses (keywords such as `completed`; anything else is stored as `other`) and
paths (working directory, task output file): no prompt, command or output text. Background-task labels are read back from the transcript line when needed
and kept in memory only. Deleting the file is safe; the next scan reads everything again.
A file from another cache version is ignored (version 6 keeps every cwd a transcript records, so the first launch after upgrading rereads every transcript once); an entry that cannot be read is dropped and
that transcript is read again. A save killed halfway leaves `.transcripts-v1.plist.<UUID>.tmp`;
the next save removes such files once they are an hour old.

Options: `--days N` (transcripts modified in the last N days, default 14),
`--claude-dir` (default `~/.claude`), `--projects-dir` (default `~/Projects`).

Tests: `swift test`.

### Menu bar app

```bash
scripts/make-app.sh --open      # builds dist/CCSessionDoctor.app and starts it
```

A menu bar icon (no Dock icon) with the same sections as the CLI. The icon shows a count
when sessions are waiting on you or background tasks are stuck. Live data refreshes every
10 s (live sessions only); the full scan with health history and leftovers runs at start,
every 10 min, and from the refresh button. The app keeps a transcript cache, so each scan
reads only bytes appended since the last one (on the author's machine: first-ever full scan
~5 s for 5.5 GB, later scans ~50-130 ms). The cache is saved after each full scan and on
quit, and loaded at launch (~0.3 s), so a restart does not read everything again. The scan itself is read-only.

The menu bar popover lists only what needs you: sessions waiting on you and stuck
background tasks ("All clear" otherwise). Flagged live sessions and safe-to-remove
worktrees can be shown as rows or as one hint line from the gear menu. "Open window"
(⌘O) or any row opens the window: a sidebar (Projects, Sessions, Background tasks, Health,
Worktrees, Transcript folders; Projects comes first), sortable tables with a filter that take any extra width
when the window grows, and a details inspector on the right (about 300 pt; hide or show it
from the toolbar) whose actions are Reveal in Finder, Copy and, for a worktree, Open in Terminal. In Projects, with no row selected, the inspector shows the project's README (README.md, README or README.markdown at the repo root, first 256 KB, rendered without fetching images). While the window is
open the app also has a Dock icon and a ⌘-Tab entry. Requires macOS 15.
In Worktrees, worktrees sit under their project (count, total size, safe count); projects with a blocked worktree start expanded, and a worktree's details offer Open in Terminal (the last terminal picked from its menu, else Terminal).

The Projects section has one entry per git repo (by the realpath of its root) found under
the projects folder or reached from a session's cwd. Worktrees and their sessions sit under
their repo; projects whose folder is gone collapse into "+ N gone folders", and anything
else is listed under "No repo". A project's page groups, in order: Live, Worktrees,
Branches, Transcripts (more than 20 ended ones fold), Leftovers of ended sessions (file
history, task output, session folders) and Folders of gone worktrees. Colours follow GitHub:
green in use or open, purple safe to remove or merged, amber needs a look, red stuck or
broken, gray idle or unknown. Worktree tags (and, in the Worktrees section, the status, blockers and "Not in <default>" detail) use the same merge rules as the MCP server; "Safe" still means safe to remove: a branch already in the default branch shows "merged" instead of "unpushed", commits missing from it show as "N not in <default>", and "merge unknown" when the branch list could not be read. Rows that are safe to remove have a checkbox (nothing starts ticked); "Select all safe" ticks safe worktrees, merged branches that do not track an existing upstream, and leftovers, never transcripts or folders. "Review and move to Trash…" opens a confirmation: what is lost overall, then one row per item with what it loses (its exact steps behind a disclosure; a worktree's ignored files are always shown). When it is done it shows what was skipped, if anything, and the original path of everything moved to the Trash. Each item is checked again right before its step and skipped if anything changed. Worktrees, transcripts, gone folders and leftovers go to the Trash (restore from there; a worktree comes back as a plain folder, transcripts work only at their original path); a merged branch is deleted with `git update-ref -d` pinned to the tip the preview showed, and its `branch.<name>` settings are removed. Session titles come from Claude Code's `custom-title.json`
and are held in memory only (never cached, never in `--json`).

App icon: `assets/icon-master.svg`; `scripts/make-icon.sh` renders it into
`assets/AppIcon.icns` (bundled by `make-app.sh`) and the website's icons (needs
`rsvg-convert` from librsvg). Website: `site/` (see `site/README.md`).

Snapshots from built-in sample data (no scan):
`CCSessionDoctor --snapshot out.png --popover attention|clear [--flagged row|hint|hidden] [--safe row|hint|hidden]`
and `CCSessionDoctor --snapshot out.png --window projects|sessions|tasks|health|worktrees|folders [--project <id>] [--select <row id>] [--width <points>] [--tick all-safe]`
and `CCSessionDoctor --snapshot out.png --sheet preview|results [--project <id>]`; each takes `--appearance light|dark` (default: the system's).

## MCP server (for agents)

`ccsd --mcp-server` runs a read-only MCP server on stdin/stdout (newline-delimited JSON-RPC, no
extra dependencies) so an agent can ask which sessions and worktrees hold unsaved work. Register the
binary by path, from the installed app or a build:

```bash
claude mcp add --scope user ccsd -- /Applications/CCSessionDoctor.app/Contents/MacOS/ccsd --mcp-server
# or: swift build -c release && claude mcp add --scope user ccsd -- "$(pwd)/.build/release/ccsd" --mcp-server
```

`--claude-dir`, `--projects-dir` and `--days` work as for a scan. Each call runs a full scan with
leftovers and the project inventory (it can take a few seconds) and the last scan is reused for 30 s.
The app's transcript cache is loaded for speed but never saved or pruned. Every result carries
`schemaVersion: 1`, `generatedAt` and `liveSessionsKnown`; absent values are `null`, not omitted.
All tools except `get_item` take an optional `project` (name or path). `days` keeps only sessions
with activity in the last N days, live ones included. Batched JSON-RPC requests are not supported.

| Tool | Arguments | Returns |
|---|---|---|
| `abandoned_sessions` | `project?`, `idle_hours?` (default 24), `days?` | Sessions with at least one reason, `ended_work_left` first |
| `worktrees_at_risk` | `project?`, `include_safe?` (default false) | Worktrees with risk class, blockers, unmerged commit count |
| `project_summary` | `project?` | Per project: live and abandoned sessions, worktrees by risk, unmerged branches, removable bytes |
| `get_item` | exactly one of `session_id` (or a unique prefix of 8+ characters), `worktree_path` | Full record of one session or worktree |

Abandoned reasons: `live_idle` (live, idle or waiting longer than `idle_hours`),
`stuck_background_task`, `ended_work_left` (the session ended in the worktree with the most recent
activity and the worktree is `work_at_risk`), `ended_worktree_left` (same, worktree not at risk).

Worktree risk: `work_at_risk` (any of `uncommitted_changes`, `head_not_on_any_branch`,
`unpushed_commits`, `unmerged_commits`, `merge_state_unknown`, `secret_like_ignored_files`,
`git_error`, `not_a_worktree`), else `in_use` (`live_session`, `live_sessions_unknown`,
`in_use_by_session`, `recently_active`, `locked`), else `unverified` (only
`submodules_not_checked`: git is never run inside submodules), else `safe`. A branch already in the
default branch (other than the default branch itself) has no `unpushed_commits`: its commits are
kept even when its upstream is gone.

Privacy: metadata only. No transcript text, transcript paths or commands: a stuck task is
reported by its id and tool, not its command line, which can hold secrets.

## What it reads

| Source | Used for |
|---|---|
| `~/.claude/sessions/<pid>.json` + `kill(pid, 0)` | Live sessions. `status` is `idle` / `busy` / `waiting` (with `waitingFor`, e.g. `input needed`) in 2.1.334. Files whose PID is gone, or whose PID now belongs to a process started after the session (after its `startedAt`, or after the file's last write when that is missing), are reported as `staleSessionFiles`. A file that exists but cannot be read, or a running process's file that does not parse (unless it was last written before that process started: a reused PID), sets `stats.sessionsDirError`, and so does a missing `sessions` folder once `~/.claude/projects` exists; liveness is then unknown and worktree, transcript and folder removals are blocked (merged-branch deletion is not). |
| `~/.claude/projects/*/<session>.jsonl` | Timestamps, cwd, token usage, compactions, background tasks. Subagents from `<session>/subagents/*.jsonl`. |
| `git` in each `<repo>/.claude/worktrees/*` (one nested level too) | Leftover worktrees. Runs with `GIT_OPTIONAL_LOCKS=0`. Writes only when you confirm a removal in the Projects view: `git worktree remove` (after the folder is in the Trash), `git update-ref -d` and `git config --remove-section`, all with the repo's hooks off. |
| `README.md` / `README` / `README.markdown` at a repo root | The selected project's README for the details pane; read only when shown, first 256 KB, kept in memory only. |

It never kills anything and never stores transcript content. Apart from its own cache files, it changes files only when you confirm a removal in the Projects view's preview, and then it moves them to the Trash; nothing is deleted outright. It writes only its own cache file (app always, CLI with `--cache`). Output goes to stdout only; background-task labels are the first line of the command.

## Report sections

- **live[].cwds**: every cwd the session's main and subagent transcripts record; absent when no transcript was found. `schemaVersion` stays 1.
- **needsYou**: live sessions with status `waiting` (first) or `idle`, longest wait first.
- **backgroundTasks**: open tasks of live sessions. Start = `toolUseResult.backgroundTaskId`, or in a
  subagent transcript (which has no such field) the result of a `run_in_background` Bash call that starts
  with "Command running in background with ID: <id>. Output is being written to: <path>.";
  closed by a genuine `<task-notification>` entry (queue-operation, queued task-notification command or notification-origin user message; quoted text is ignored) with that id or a KillShell/TaskStop call naming it,
  in the session's own transcript or any of its subagents' (a subagent's task is often noticed only by the
  main thread). `subagent: true` marks a task a subagent started (the key is absent otherwise); the app
  shows "· subagent" after the session name and `ccsd` "(subagent)". Subagent tasks also count in
  `stats.openTasksInEndedSessions`, so that number can be higher than before this was tracked.
  `state`: `stuck` (older than 30 min and output file unchanged for 30 min), `running`, or
  `unknown` (no output file to judge by; never guessed).
- **health**: sessions in the window with flags: `long_session` (> 8 h active, gaps of 30
  min or more not counted), `context_bloat` (> 800K context in one request),
  `compaction_churn` (>= 2), `cache_rebuild` (requests writing > 200K to cache),
  `subagent_heavy` (subagent tokens > main-thread tokens, or > 100 subagents), `stuck_task`.
  Tokens are deduped by `message.id`.
- **leftovers.worktrees**: `safeToRemove` when there are no `blockers`:
  `uncommitted_changes`, `head_not_on_any_branch`, `unpushed_commits`,
  `submodules_not_checked` (the index has gitlinks; git is never run inside them), `live_session`,
  `in_use_by_session` (a live session's or subagent's transcript records a folder inside it), `recently_active` (git's index, HEAD or HEAD log for it changed in the last 30 min, or could not be read), `locked`, `not_a_worktree` (not in the repo's `git worktree list`, or the list failed; these four still apply when `git_error` is set),
  `live_sessions_unknown` (`~/.claude/sessions` or a session file in it could not be read, so any worktree may be in use;
  `stats.sessionsDirError` says why; the app keeps it until the next full scan, as it does `live_session`), `secret_like_ignored_files` (e.g. `.env`; listed by path), `git_error`.
  `sizeBytes` is `null` when `du` gave no total (shown as `?`); with unreadable subfolders it is
  the readable part.
- **leftovers.transcriptFolders**: folders whose recorded `cwd` no longer exists (`gone`) or
  could not be read (`undetermined`).

Thresholds are the starting points from the research and are included in the report.

## Release

`scripts/release.sh vX.Y.Z` (the tag must match `Sources/SessionMonitorCore/Version.swift`, tree clean)
builds with the Developer ID identity, notarizes and staples the app, and writes a notarized `.zip` and
`.dmg` plus `SHA256SUMS` to `dist/vX.Y.Z/`. It ends by printing the `gh release create` command pinned to the commit it built (main at origin/main); run that, then
publish the site with `scripts/deploy-site.sh`, which points its download button at that release first.
CI (`.github/workflows/ci.yml`) builds and runs the tests on every push.

## Known limits

- A task that finished while its session was busy shows `running` until the session takes
  in the completion notice.
- Token counts keep the usage of only the last 16 messages per transcript; older ones are folded
  into totals. A message that shows up again much later with different usage keeps its first usage
  (2 of 195,000 messages on the author's machine).
- The secret check errs safe, except in vendored or build folders (`node_modules`, `vendor`,
  `testdata`, `goroot`, `.build`, `dist`): there only `.env` and `.env.*` / `.env-*` / `.env_*`
  files count (not `.envrc`), so a real key saved inside one of them does not block removal.

## Not yet

Repeated hook-block detection, hooks-based live events,
`claude agents --json`, stopping tasks, and any automatic or scheduled removal.
