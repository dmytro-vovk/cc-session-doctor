# MCP server: abandoned sessions and worktrees at risk

Date: 2026-12-11. Status: approved by the user (transport, abandoned rules, tools, freshness, task labels).

## Goal

Let agents ask which Claude Code sessions are abandoned and which worktrees hold work that
would be lost, so they can triage the backlog the app shows. Strictly read-only: removal stays
in the app's preview sheet.

## Transport

`ccsm --mcp-server`: MCP over stdio, newline-delimited JSON-RPC 2.0, hand-rolled (no package
dependency). `--claude-dir`, `--projects-dir` and `--days` apply as for a scan; other scan flags
are ignored. Register:

    claude mcp add --scope user ccsm -- /path/to/ccsm --mcp-server

Methods: `initialize`, `notifications/initialized` (and any other notification: no reply),
`ping`, `tools/list`, `tools/call`. Anything else with an id: JSON-RPC error `-32601`. A line that
is not JSON: `-32700` with `id: null`; valid JSON that is not an object (including a batch
array, not supported): `-32600` with `id: null`. Blank lines (CRLF included) are skipped. `initialize` answers with the client's `protocolVersion`
when it is one of `2025-06-18`, `2025-03-26`, `2024-11-05`, else `2025-06-18`; capabilities
`{tools: {}}`; serverInfo `{name: "ccsm", version: <ccsm version>}`.

Tool results: `content: [{type: "text", text: <compact JSON, sorted keys>}]` plus the same object
as `structuredContent`. Bad arguments (unknown tool, wrong type, both or neither of `get_item`'s
keys, item not found): `isError: true` with `{"error": "<message>"}`.

## Data source and freshness

Each `tools/call` uses `Scanner.scan` with `includeLeftovers` and `includeProjects` (no new
scanning code). The app's transcript cache (`TranscriptCache.defaultURL`) is loaded once and
used for speed but never saved and never pruned. The last scan is reused for 30 s. Logs go to
stderr and never contain transcript text.

## Privacy

Output is metadata: ids, paths of sessions' working directories and worktrees, titles
(`custom-title.json`) and names (`sessions/<pid>.json`), counts, times, git state, secret-like
ignored file *paths*. Never transcript text or transcript paths, with one exception the user
chose: a stuck background task's `label` (first line of its command, as `ccsm` prints today).

## Definitions

**Live**: in `report.live`. **Live state unknown**: `stats.sessionsDirError != nil`; then every
session not in `report.live` might still be live.

**Worktree of a session**: `ProjectSession.worktree` (cwd inside `<repo>/.claude/worktrees/<name>`),
matched to an existing `WorktreeReport` by resolved path.

**Unmerged**: for a worktree on branch `b`, the project's `BranchInfo` named `b`:
`merged` → `unmergedCommits: 0`; else `notInDefault` (n ≥ 1 adds blocker `unmerged_commits`);
`notInDefault == nil`, no branch listing, or `b` not listed → `unmergedCommits: null` and blocker
`merge_state_unknown`. Detached HEAD → `unmergedCommits: null`, no extra blocker
(`head_not_on_any_branch` already covers it).

**Risk** of a worktree, from its blockers (existing codes plus the two above):
- `work_at_risk` if any of `uncommitted_changes`, `head_not_on_any_branch`, `unpushed_commits`,
  `unmerged_commits`, `merge_state_unknown` (it may hide local-only commits), `secret_like_ignored_files`,
  `git_error`, `not_a_worktree`;
- else `in_use` if any blocker other than `submodules_not_checked` remains (`live_session`,
  `live_sessions_unknown`, `in_use_by_session`, `recently_active`, `locked`);
- else `unverified` if `submodules_not_checked` (a check that could not run: nothing found, nothing
  confirmed);
- else `safe`.

A branch whose tip is in the default branch drops `unpushed_commits` (added 2026-12-11): its commits
cannot be lost, even when the upstream is gone or behind. Not the default branch itself
(`isDefaultLocal`), which is trivially "merged" when the default ref falls back to local `main`.

**Abandoned session reasons** (a session is listed when it has at least one):
- `live_idle`: live, status `idle` or `waiting`, status age > `idle_hours` (default 24).
- `stuck_background_task`: live, with ≥ 1 task in state `stuck`.
- `ended_work_left`: not live, live state known, its worktree exists with risk `work_at_risk`,
  it is the most recent session (by `lastActivity`) recorded in that worktree, and no live
  session's cwd is in that worktree.
- `ended_worktree_left`: same conditions, worktree risk not `work_at_risk`.

## Tools

Every result has `schemaVersion: 1`, `generatedAt` (ISO 8601), `liveSessionsKnown` (bool).
Optional `project` argument on every tool except `get_item`: matches a project's name (case-insensitive) or its path
(resolved); no match → `isError`.

### `abandoned_sessions`
Args: `project?`, `idle_hours?` (number > 0, default 24), `days?` (number > 0: only sessions,
live ones included, whose last activity is within that many days; a live session with no
known last activity uses its status age when its status is `idle` or `waiting`, and is otherwise kept
(unknown is not old); so such a session never meets both `live_idle` and `days` when
`days * 24 <= idle_hours`; default: no limit).
Result `sessions[]`, each:
`sessionId, title, name, project, projectPath, cwd, worktree, live, status, lastActivity,
idleSeconds, reasons[], worktreeRisk, worktreeBlockers[], stuckTasks[]` where stuckTasks are
`{id, tool, label, ageSeconds, outputIdleSeconds}`. Absent values are `null` (or `[]`), never
omitted. `idleSeconds`: live → status age; ended → now − lastActivity. Order: sessions with
`ended_work_left` first, then by `idleSeconds` descending.

### `worktrees_at_risk`
Args: `project?`, `include_safe?` (bool, default false: only `work_at_risk`, `in_use` and `unverified`).
Result `worktrees[]`, each: `path, repo, project, branch, risk, blockers[], dirtyCount, upstream,
ahead, unmergedCommits, secretLikeIgnored[], liveSession, lastSessionId, lastSessionActivity,
sessionCount, ageDays, sizeBytes`. Order: `work_at_risk`, `in_use`, `unverified`, `safe`; within a group
oldest `lastSessionActivity` first (none first).

### `project_summary`
Args: `project?`. Result `projects[]`: `name, path, kind (repo|gone|no_repo), liveSessions,
abandonedSessions, worktrees {total, workAtRisk, inUse, unverified, safe}, unmergedBranches, removableBytes`.
`unmergedBranches`: branches not merged and not the default's local branch.
`removableBytes`: `Project.removableBytes(LiveState)`. Projects with no sessions, worktrees and
branches are left out. Ordered by `worktrees.workAtRisk + abandonedSessions` descending, then name.

### `get_item`
Args: exactly one of `session_id` (exact, or a unique prefix of ≥ 8 characters) or
`worktree_path` (resolved match). Result `{kind: "session"|"worktree", item}`:
- session: the `abandoned_sessions` record (reasons may be empty) plus `flags[]` (health flag
  kinds and details), `subagentCount`, `bytes`, `inWindow`;
- worktree: the `worktrees_at_risk` record plus `sessions[]` (`{sessionId, title, live,
  lastActivity}`, newest first).

## Code layout

- `SessionMonitorCore/JSONValue.swift`: a `JSON` enum (null, bool, number, string, array,
  object), Codable, with sorted-key compact encoding.
- `SessionMonitorCore/AgentViews.swift`: pure functions `ScanResult` + options → `JSON`; all the
  rules above. Tested with built `Report`/`ProjectInventory` values, no disk.
- `SessionMonitorCore/MCPServer.swift`: `handle(line) -> String?` with an injected
  `() -> ScanResult` and clock; memo; tool list with input schemas.
- `MCPServer.serve(input:output:)` in Core: the line loop over file handles (so tests can drive
  it through pipes); `ccsm/main.swift` only calls it with stdin/stdout for `--mcp-server`.

## Testing

TDD. AgentViews: each reason, superseded session, live session in the worktree, unknown live
state, unmerged join (merged, n commits, unknown, detached), risk classes, filters, ordering,
explicit nulls. MCPServer: initialize/version echo, notifications get no reply, tools/list,
tools/call success and `isError`, parse error, unknown method, memo reuse within 30 s. One
end-to-end test drives `serve` through pipes with the real `Scanner` against a temp claude dir
and a temp git repo with a worktree; the live check runs the built `ccsm --mcp-server`.
Tests never touch the real `~/.claude`, `~/Projects` or Trash.
