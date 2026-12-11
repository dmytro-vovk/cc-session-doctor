# cc-session-doctor (formerly cc-session-monitor): handoff for prototyping

Research done 3 Dec 2026 in a Claude chat, on a copy of `~/.claude` and on `~/Projects`
(Claude Code 2.1.334, all live sessions from the desktop app). Full research notes with
sources: (private notes, not published)

Everything marked **verified** was measured on that data. Everything else is marked.

## Goal

A personal tool that shows what Claude sessions are doing and what they leave behind:
live sessions, stuck background tasks, sessions that are too long or token-heavy,
leftover worktrees and transcripts. Claude Code sessions only (CLI and desktop Code tab).

## Decisions so far

- **Separate prototype app first**, not inside cc-usage-stats. Keep the readers
  self-contained so they can move into cc-usage-stats (Swift) later if it proves useful.
- **Claude only.** No Codex or Gemini in v1.
- **Read-only first.** Cleanup actions come after, each with a preview and a confirm.
- Stack and UI: **not decided yet** (options considered: Swift menubar app like
  cc-usage-stats; Go scanner + localhost web UI; headless `--scan --json` CLI first).
- Work machine: hooks are probably not blocked there (cc-usage-stats hooks already run).

## v1 scope (ranked)

1. **Background tasks panel**: open tasks per live session, age, first line of the
   command, process alive/dead, output file still growing or not.
2. **"Needs you" lane**: sessions waiting on a permission prompt or question, or idle
   after Stop, sorted by wait time.
3. **Session health flags** (thresholds below).
4. **Leftovers screen**: worktrees (size, age, dirty count, unpushed, HEAD on a branch,
   linked session) and transcript folders whose worktree is gone. Safe-to-remove first.
5. **Liveness reconciliation**: state from `sessions/<pid>.json` + PID alive, not hooks
   alone (hook-only state drifted before: cc-usage-stats v0.20.1 fixed stuck sessions
   caused by stale PreCompact records).
6. Optional: a `get_sessions` MCP tool so a Claude session can check for overlapping
   work itself.

Later: guarded cleanup, kill stuck task by PID, retention settings helper, secret scan of
transcripts, same-checkout overlap warning, "blocked on access", parked-until markers,
per-session network ledger.

## Data sources (verified unless noted)

| Source | What it gives | Notes |
|---|---|---|
| `~/.claude/sessions/<pid>.json` | Live sessions: `pid`, `sessionId`, `cwd`, `kind`, `entrypoint` (`claude-desktop`), `status` (`idle`...), `name`, `startedAt`, `updatedAt`, `statusUpdatedAt`, `messagingSocketPath`, `version` | Undocumented. One file per running session, removed on exit. Sample: `fixtures/sessions-pid.sample.json` |
| `~/.claude/projects/<encoded-cwd>/<session>.jsonl` | Everything: timestamps, `cwd`, tool calls, `message.usage`, background tasks, compactions | Undocumented. Folder name = cwd with non-alphanumerics -> `-` (lossy; use the `cwd` inside). Subagents in `<session>/subagents/*.jsonl`. Samples: `fixtures/transcript-entry-samples.jsonl` |
| Hooks (`~/.claude/settings.json`) | Live events: SessionStart/End, Pre/PostToolUse, Notification (`permission_prompt`, `idle_prompt`), Stop/StopFailure, Pre/PostCompact, SubagentStart/Stop, CwdChanged, WorktreeCreate/Remove | Documented. Common fields: `session_id`, `transcript_path`, `cwd`, `permission_mode`. Use `"async": true`. Hooks verified to run in desktop sessions |
| `git worktree list` / `git status` per repo | Worktree state | Worktrees default to `<repo>/.claude/worktrees/<name>`; also nested repos like `atlas/atlas/.claude/worktrees` |
| `claude agents --json` | Background (agent view) sessions | Documented; not tried |

Format stability (**verified**, 2.1.150 -> 2.1.334, ~197K entries): changes are almost all
added fields. Only error/refusal fields were removed or moved. Stable and needed:
`timestamp`, `message.usage`, `toolUseResult.backgroundTaskId`, `<task-id>`/`<status>`,
`subtype: compact_boundary`. Write a tolerant reader: ignore unknown fields, never depend
on error fields, degrade to "unknown" instead of guessing.

## Algorithms

**Background tasks** (verified: all 3,232 tasks in 14 days accounted for). See
`reference/bg_tasks.py`.
- Start: entry with `toolUseResult.backgroundTaskId`. Since ~2.1.300 also
  `backgroundOutputPath` (output file; use its mtime/size for "still growing") and
  `timedOutAfterMs`.
- End: `<task-notification>` with the same `<task-id>` and `<status>`
  (`completed`/`failed`/`killed`/`stopped`). Repeated across entry types; dedupe by id.
- A KillShell/TaskStop tool call naming the id also closes it. It sends no notification.
- **Stuck = long-running with no output growth.** A missing notification is not the signal.
- Measured: finished tasks median 3.9 min, p90 14 min; 78 ran > 30 min, 26 > 2 h,
  max 146 h. Kills median 1.7 min; 5 after 30+ min, 4 after 2+ h.

**Active time**: sum of gaps between consecutive entries where the gap is < 30 min. Span
(first to last timestamp) is misleading: one session spanned 93 days with 110 active hours;
another 65 days with 1.1 active hours.

**Tokens**: dedupe assistant entries by `message.id` (keep the last). Context per turn =
`input_tokens + cache_read_input_tokens + cache_creation_input_tokens`.

**Leftovers**: see `reference/worktrees.py` and its docstring for the "safe to remove" rule.

## Thresholds (from DV's 14-day distribution)

| Flag | Threshold | Basis |
|---|---|---|
| Long session | active time > 8 h | ~p95 (median 0.9 h, p99 49 h) |
| Context bloat | context per turn > 800K | ~p95 (median 285K, p90 702K) |
| Compaction churn | >= 2 compactions | p95 = 1, p99 = 5 |
| Stuck task | > 30 min with no output growth | ~2.5% of tasks; p90 of finished = 14 min |
| Cache rebuild | > 200K tokens re-cached in one request | 656 such requests = half of all cache writes |
| Subagent-heavy | subagent tokens > main-thread tokens, or > 100 subagents | seen in several sessions |
| Repeated blocks | same hook blocks a session repeatedly | 187 blocks in 14 days |

## Cost model (important)

Main-thread tokens over 14 days: 61.7B cache reads, 0.68B cache writes, 0.13B output,
~0 uncached input. Anthropic's support docs say cached content counts *less* against
limits (no ratio published); a community measurement suggests close to zero (unverified).
So the limit-relevant cost is mostly **cache writes and output**. **Cache rebuilds** after
> 1 h idle, a model switch, or compaction are the biggest controllable cost. Do not turn
raw token totals into limit percentages.

## Measured scale (DV's machine, 3 Dec)

- `~/.claude` 5.6 GB, of which transcripts 5.5 GB (383 project folders, 4,317 sessions;
  ~2.5 GB subagent transcripts).
- 47 Claude worktrees, 10.7 GB. 10 clean with detached HEAD (HEAD on a branch, ignored
  files are build output only). 37 with uncommitted changes, most never pushed.
- 266 transcript folders for worktrees: 244 confirmed gone, 22 undetermined (~1.8 GB).
- Read cost: 2.87 GB parsed in 9 s (~330 MB/s, through a VM mount). Full cold scan of
  5.5 GB ~20 s; keep per-file byte offsets for incremental reads after that.
- No `cleanupPeriodDays` / `desktopSessionCleanupPeriodDays` set (30-day default;
  desktop transcripts kept at any age).

## Safety rules for the tool

- Read-only by default. Never delete or kill without an explicit user action and a preview.
- Kill by explicit PID only, never by pattern (`pkill -f` self-matches).
- Worktree removal must show gitignored files that would be lost (`.env` is not counted
  as "work" by Claude's own cleanup).
- Transcripts are plaintext and can contain secrets: index metadata, never copy content
  into the tool's own logs or database.

## Open questions

1. Stack and UI for the prototype.
2. Thresholds are a starting point; tune once the tool runs.
3. Same-checkout concurrency numbers were rough (10-minute buckets, `-p`/SDK runs not excluded).
4. Secret-pattern matches in transcripts (likely AWS keys in 2, private-key headers in 9,
   GitHub tokens in 2, an API key in 1) are unchecked; some may be fixtures.
5. Cleanup actions in a public app vs personal only: not decided.

## Files here

- `fixtures/transcript-entry-samples.jsonl`: one redacted sample per entry kind the tool
  needs (strings replaced by `<str>` or placeholders; numbers, types and keys kept).
- `fixtures/sessions-pid.sample.json`: redacted live-session file.
- `reference/*.py`: the throwaway analysis scripts behind the numbers above. Not
  production code. `bg_tasks.py` was run on the copy; `worktrees.py` was written from
  the logic used in the research but not run as written (the research ran git through a
  VM mount with remapped paths).
