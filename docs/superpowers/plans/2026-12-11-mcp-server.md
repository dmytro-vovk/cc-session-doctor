# MCP server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `ccsm --mcp-server`, a read-only stdio MCP server with four tools (`abandoned_sessions`, `worktrees_at_risk`, `project_summary`, `get_item`) built on `Scanner.scan`.

**Architecture:** Pure view functions (`AgentViews`) turn a `ScanResult` into a `JSON` value; `MCPServer` handles JSON-RPC lines with an injected scan closure and a 30 s memo; `ccsm` calls `MCPServer.serve` on stdin/stdout. Spec: `docs/superpowers/specs/2026-12-11-mcp-server-design.md` (the source of truth for every rule below).

**Tech Stack:** Swift 6 package, swift-testing (`import Testing`, `@Test`, `#expect`), Foundation only.

## Global Constraints

- No new package dependency. macOS 15, Swift 6 strict concurrency.
- Read-only: nothing writes to disk; the transcript cache is loaded, never saved or pruned.
- Output never contains transcript text or transcript paths; the only exception is a stuck task's `label`.
- Absent values are encoded as `null` (or `[]`), never omitted. Every tool result has `schemaVersion: 1`, `generatedAt`, `liveSessionsKnown`.
- Tests never touch the real `~/.claude`, `~/Projects` or Trash: use `TempDir` (Tests/SessionMonitorCoreTests/Support.swift).
- Never run `git status` in new code.
- Run tests: `swift test --filter <Suite> 2>&1 | tail -30`; full suite `swift test 2>&1 | tail -15` (check the test count is non-zero).

---

### Task 1: JSON value and AgentViews

**Files:**
- Create: `Sources/SessionMonitorCore/JSONValue.swift`
- Create: `Sources/SessionMonitorCore/AgentViews.swift`
- Test: `Tests/SessionMonitorCoreTests/AgentViewsTests.swift`

**Interfaces:**
- Produces:
  - `public enum JSON: Sendable, Equatable, Codable { case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON]) }` with `public func encoded() -> String` (compact, sorted keys, no slash escaping), `public static func parse(_ s: String) -> JSON?`, subscripts `json["key"]` → `JSON?` and accessors `stringValue`, `doubleValue`, `boolValue`, `arrayValue`, `objectValue`. Integers encode without a fractional part (`3`, not `3.0`). Helper inits: `JSON(_ s: String?)`, `JSON(_ d: Double?)`, `JSON(_ i: Int?)`, `JSON(_ i: Int64?)` mapping nil → `.null`.
  - `public enum AgentViews` with:
    - `public struct Context { public var report: Report; public var inventory: ProjectInventory; public var now: Double }`
    - `public static func abandonedSessions(_ c: Context, project: String?, idleHours: Double, days: Double?) throws -> JSON`
    - `public static func worktreesAtRisk(_ c: Context, project: String?, includeSafe: Bool) throws -> JSON`
    - `public static func projectSummary(_ c: Context, project: String?) throws -> JSON`
    - `public static func getItem(_ c: Context, sessionId: String?, worktreePath: String?) throws -> JSON`
    - `public struct ViewError: Error, Equatable { public var message: String }` thrown for bad project / item not found / ambiguous prefix / both-or-neither keys.
    - `static func risk(_ blockers: [String]) -> String` and `static func worktreeBlockers(_ w: WorktreeReport, branches: [BranchInfo], branchesKnown: Bool) -> (blockers: [String], unmerged: Int?)` (internal, tested via `@testable`).

Rules (copy from spec, implement exactly):

```swift
static let workBlockers: Set<String> = ["uncommitted_changes", "head_not_on_any_branch", "unpushed_commits",
    "unmerged_commits", "merge_state_unknown", "submodules_not_checked", "secret_like_ignored_files",
    "git_error", "not_a_worktree"]

static func risk(_ b: [String]) -> String {
    if b.contains(where: workBlockers.contains) { return "work_at_risk" }
    return b.isEmpty ? "safe" : "in_use"
}

/// Existing blockers plus unmerged_commits / merge_state_unknown (spec "Unmerged").
static func worktreeBlockers(_ w: WorktreeReport, branches: [BranchInfo], branchesKnown: Bool) -> (blockers: [String], unmerged: Int?) {
    var b = w.blockers
    guard let name = w.branch else { return (b, nil) }   // detached: head_not_on_any_branch covers it
    guard branchesKnown, let info = branches.first(where: { $0.name == name }) else {
        b.append("merge_state_unknown"); return (b, nil)
    }
    if info.merged { return (b, 0) }
    guard let n = info.notInDefault else { b.append("merge_state_unknown"); return (b, nil) }
    if n > 0 { b.append("unmerged_commits") }
    return (b, n)
}
```

`branchesKnown` = `!project.branchesFailed && !project.branches.isEmpty`. Live state: `let liveIds = Set(report.live.map(\.sessionId))`, `let liveKnown = report.stats.sessionsDirError == nil`.

Session record builder (used by `abandonedSessions` and `getItem`), per `ProjectSession s` in project `p`:
- `live = liveIds.contains(s.id)`; `liveReport = report.live.first { $0.sessionId == s.id }`
- `status = liveReport?.status`; `name = liveReport?.name`; `title = s.title`
- `idleSeconds`: live → `liveReport.statusAgeSeconds`; ended → `s.lastActivity.map { max(0, now - $0) }`
- `stuckTasks = report.backgroundTasks.filter { $0.sessionId == s.id && $0.state == .stuck }` → `{id, tool, label, ageSeconds, outputIdleSeconds}`
- worktree `w` = `p.worktrees.first { resolved($0.path) == resolved(s.worktree) }` (nil if `s.worktree` nil or no match)
- reasons:
  - `live_idle`: live, status ∈ {idle, waiting}, `statusAgeSeconds > idleHours*3600`
  - `stuck_background_task`: live, stuckTasks non-empty
  - ended reasons only when `!live && liveKnown && w != nil` and `s` is the newest session (max `lastActivity`, nil counts as oldest; ties: keep `s` only if its id is the smallest) among `p.sessions` with the same resolved worktree, and no live session in `report.live` has a `cwd` whose resolved path is the worktree or below it (`hasPrefix(wt + "/")` or equal): `ended_work_left` if `risk == "work_at_risk"`, else `ended_worktree_left`.
- Keys: `sessionId, title, name, project (p.name), projectPath (p.path), cwd, worktree (w?.path ?? s.worktree), live, status, lastActivity (ISO via ISOTime.format or null), idleSeconds, reasons, worktreeRisk (null when no w), worktreeBlockers ([] when no w), stuckTasks`.

Live sessions without a `ProjectSession` row (transcript not found): build the record from the `LiveSessionReport` alone with `project: null, projectPath: null, worktree: null`, `lastActivity` from the report; they can only get the live reasons.

`days` filter: drop records whose `lastActivity` is nil or older than `now - days*86400`, except live sessions (always kept).

Worktree record, per `WorktreeReport w` in project `p`: `(blockers, unmerged) = worktreeBlockers(...)`, sessions in it = `p.sessions` with same resolved worktree sorted newest first; keys `path, repo, project, branch, risk, blockers (WorktreeSafety.ordered(blockers)), dirtyCount, upstream, ahead, unmergedCommits, secretLikeIgnored, liveSession, lastSessionId, lastSessionActivity (ISO|null), sessionCount, ageDays, sizeBytes`. Order: risk rank (work_at_risk 0, in_use 1, safe 2), then `lastSessionActivity` ascending with nil first, then path.

Project filter: `nil` → all; else projects where `p.name.lowercased() == f.lowercased()` or `p.path.map(WorktreeInspector.resolved) == WorktreeInspector.resolved(f)`; none → `ViewError("no project matches \"<f>\"")`.

Envelope: every result object starts from `["schemaVersion": 1, "generatedAt": ISOTime.format(now), "liveSessionsKnown": liveKnown]`.

`projectSummary`: per spec; `kind`: `.repo → "repo"`, `.gone → "gone"`, `.noRepo → "no_repo"`; `unmergedBranches = p.branches.filter { !$0.merged && !$0.isDefaultLocal }.count`; `removableBytes = p.removableBytes(LiveState(sessionIds: liveIds, unknown: !liveKnown))`; `abandonedSessions` counts this project's records from the abandoned builder with `idleHours: 24, days: nil`; drop projects with no sessions, worktrees and branches; order by `workAtRisk + abandonedSessions` desc then name.

`getItem`: exactly one key else `ViewError("pass exactly one of session_id or worktree_path")`. Session: exact id match, else unique prefix of ≥ 8 chars (more than one → `ViewError("session id prefix is ambiguous")`; none → `ViewError("no session \"<id>\"")`). Item = session record (with `idleHours: 24`) plus `flags` (`[{kind, detail}]`), `subagentCount`, `bytes`, `inWindow`. Worktree: resolved path match across all projects, item = worktree record plus `sessions: [{sessionId, title, live, lastActivity}]`. Result `{..envelope, kind, item}`.

- [ ] **Step 1: JSON tests** — in `AgentViewsTests.swift` a `@Suite struct JSONValueTests`: `JSON.object(["b": .number(3), "a": .null, "c": .string("x/y")]).encoded() == #"{"a":null,"b":3,"c":"x/y"}"#`; `.number(1.5)` → `1.5`; `JSON.parse(#"{"id":1,"m":"x"}"#)?["m"]?.stringValue == "x"`; parse of `"nope"` → nil; round trip of nested arrays.
- [ ] **Step 2:** run `swift test --filter JSONValueTests`, expect compile failure (FAIL).
- [ ] **Step 3:** implement `JSONValue.swift`. Encoding: implement `encoded()` by hand (recursive, keys sorted, strings escaped per JSON: `\"`, `\\`, `\n`, `\r`, `\t`, control chars `\u00XX`; numbers: if `d == d.rounded() && abs(d) < 1e15` print as `Int64`, else `String(d)`; non-finite → `null`). `parse` via `JSONSerialization.jsonObject(with:options: [.fragmentsAllowed])` converted recursively (NSNumber from `CFBooleanGetTypeID` → bool). Codable conformance via single-value container.
- [ ] **Step 4:** run, PASS. Commit `JSON value type for the MCP server`.
- [ ] **Step 5: AgentViews tests** — `@Suite struct AgentViewsTests` building `Report` and `ProjectInventory` in memory (use `@testable` memberwise inits; paths like `/tmp/agentviews-fixture/app` that need not exist — `WorktreeInspector.resolved` handles missing paths). A helper `ctx(live:tasks:projects:sessionsDirError:)` returning `AgentViews.Context(now: base + 100*86400)`. Tests, one `@Test` each:
  1. `riskClasses`: `[]`→safe, `["live_session"]`→in_use, `["live_session","unmerged_commits"]`→work_at_risk, `["git_error"]`→work_at_risk.
  2. `unmergedJoin`: merged → (no extra, 0); notInDefault 3 → `unmerged_commits`, 3; notInDefault nil unmerged → `merge_state_unknown`, nil; branch missing → `merge_state_unknown`; branchesKnown false → `merge_state_unknown`; detached (branch nil) → no extra, nil.
  3. `liveIdleOverThreshold`: live idle session with statusAge 30 h → reasons `["live_idle"]`; 2 h → not listed; `idle_hours: 1` → listed.
  4. `waitingCountsAsIdle`: status `waiting`, 25 h → `live_idle`; status `busy` 48 h → not listed.
  5. `stuckTaskIncludesLabel`: live busy session with one `.stuck` task labelled `sleep 999` → reasons `["stuck_background_task"]`, `stuckTasks[0].label == "sleep 999"`.
  6. `endedWorkLeft`: ended session in worktree with blockers `["uncommitted_changes"]` → `["ended_work_left"]`, `worktreeRisk == "work_at_risk"`.
  7. `endedWorktreeLeftWhenClean`: clean worktree on merged branch → `["ended_worktree_left"]`, risk `safe`.
  8. `onlyNewestSessionInWorktree`: two ended sessions in same worktree → only the newer listed.
  9. `liveSessionInWorktreeSuppressesEnded`: a live session whose cwd is `<wt>/sub` → the ended one not listed.
  10. `unknownLiveStateSuppressesEnded`: `sessionsDirError: "EACCES"` → no ended reasons, `liveSessionsKnown == false`.
  11. `nullsAreExplicit`: an ended record's encoded JSON contains `"status":null` and `"name":null`.
  12. `orderingWorkLeftFirst`: an `ended_work_left` with idle 1 day sorts before `live_idle` with idle 5 days.
  13. `daysFilter`: ended session 40 days old dropped with `days: 30`, kept with nil.
  14. `projectFilterAndUnknownProject`: filter by name case-insensitively; `"nope"` throws `ViewError`.
  15. `worktreesAtRiskDefaultHidesSafe`: safe worktree hidden unless `includeSafe`; order work_at_risk, in_use, safe; record has `unmergedCommits`, `lastSessionId`, `sessionCount`.
  16. `projectSummaryCounts`: counts of worktrees by risk, `unmergedBranches` excludes merged and default local, empty project dropped.
  17. `getItemSessionPrefixAndErrors`: 8-char prefix works; 7 chars → not found; ambiguous → error; both keys → error; worktree path → `kind == "worktree"` with `sessions`.
  18. `noTranscriptTextOrPaths`: encode all four results for a fixture whose `ProjectSession.paths` = `["/tmp/x/.claude/projects/-a/S.jsonl"]`; the output must not contain `.jsonl`.
- [ ] **Step 6:** run `swift test --filter AgentViewsTests`, expect FAIL (missing symbols).
- [ ] **Step 7:** implement `AgentViews.swift` per the rules above.
- [ ] **Step 8:** run, PASS; run full suite. Commit `AgentViews: abandoned sessions, worktrees at risk, summaries`.

### Task 2: MCPServer, serve loop, ccsm flag

**Files:**
- Create: `Sources/SessionMonitorCore/MCPServer.swift`
- Modify: `Sources/ccsm/main.swift` (usage text + `--mcp-server` flag)
- Test: `Tests/SessionMonitorCoreTests/MCPServerTests.swift`

**Interfaces:**
- Consumes: `JSON`, `AgentViews.*` from Task 1.
- Produces:
  - `public final class MCPServer: @unchecked Sendable` with `public init(scan: @escaping () -> ScanResult, clock: @escaping () -> Double = { Date().timeIntervalSince1970 }, memoSeconds: Double = 30)`
  - `public func handle(_ line: String) -> String?` (nil for notifications)
  - `public func serve(input: FileHandle, output: FileHandle)` — reads newline-delimited lines until EOF, writes each reply + `\n`.
  - `public static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]`

Behaviour (spec "Transport"):
- Parse error → `{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}`.
- No `id` → notification → nil.
- `initialize` → `{protocolVersion, capabilities: {tools: {}}, serverInfo: {name: "ccsm", version: SessionMonitorCoreVersion.value}, instructions: "<one line: read-only view of Claude Code sessions and worktrees>"}`.
- `ping` → `{}`. `tools/list` → `{tools: [...]}`, four tools each with `name`, `description`, `inputSchema` (`type: object`, `properties`, `additionalProperties: false`), `annotations: {readOnlyHint: true, openWorldHint: false}`.
- `tools/call`: `params.name`, `params.arguments` (missing → `{}`). Validate types (`project` string, `idle_hours`/`days` number > 0, `include_safe` bool, `session_id`/`worktree_path` string); a bad argument or `ViewError` → result `{content:[{type:text,text:{"error":msg}}], structuredContent:{"error":msg}, isError:true}`. Unknown tool → same `isError` shape. Success → `{content:[{type:"text", text: json.encoded()}], structuredContent: json, isError: false}`.
- Scan memo: reuse the last `ScanResult` while `clock() - scannedAt < memoSeconds`; `AgentViews.Context.now` = scan time. If `inventory` is nil (should not happen), `isError` with `"scan produced no project inventory"`.
- Unknown method with id → `-32601 "method not found"`.

- [ ] **Step 1: tests** — `@Suite struct MCPServerTests` with a fake `scan` returning an in-memory `ScanResult` (reuse a small fixture; copy the builder helper from `AgentViewsTests` into a shared `fileprivate`/internal helper in `AgentViewsTests.swift` named `AgentFixture.result()` so both suites use it), counting calls:
  1. `initializeEchoesKnownVersion` (`2025-03-26` → same), unknown `1999-01-01` → `2025-06-18`; serverInfo name `ccsm`.
  2. `notificationGetsNoReply` (`notifications/initialized`).
  3. `toolsListHasFourReadOnlyTools`: names sorted equal the four; each `annotations.readOnlyHint == true`.
  4. `callReturnsTextAndStructured`: `abandoned_sessions` → `isError == false`, `content[0].text` parses to the same JSON as `structuredContent`, `schemaVersion == 1`.
  5. `badArgumentIsToolError`: `idle_hours: "x"` and `idle_hours: -1` → `isError: true`; `get_item` with no keys → `isError`.
  6. `unknownToolIsToolError`, `unknownMethodIsRpcError` (-32601), `parseError` (-32700, id null).
  7. `memoReusesScanWithin30s`: two calls at clock 0 and 10 → scan count 1; third at 31 → 2.
  8. `serveLoopOverPipes`: write three lines (initialize, notification, tools/list) to a `Pipe`, close the write end, run `serve` with an output `Pipe`, read all output: exactly two lines, both valid JSON with ids 1 and 2.
  9. `endToEndRealScan` (in `MCPServerTests`): `TempDir` with `claude/sessions` (empty dir), a git repo `Projects/app` (init `-b main`, empty commit, using the existing `sh` helper from LeftoverTests.swift), a worktree `git worktree add -q .claude/worktrees/wt -b feat` with one extra commit on `feat` in it, a transcript `claude/projects/-wt/S1.jsonl` with `userPrompt(now-base - 3600, cwd: <wt path>)`; `MCPServer(scan: { Scanner.scan(opts) })` with `includeLeftovers` and `includeProjects`, `tmpRoot = d.path("tmp")`. Call `worktrees_at_risk`: one worktree, blockers contain `unmerged_commits`, `unmergedCommits == 1`. Call `abandoned_sessions`: S1 has `ended_work_left`.
- [ ] **Step 2:** run `swift test --filter MCPServerTests`, FAIL.
- [ ] **Step 3:** implement `MCPServer.swift`. `serve`: read with `input.availableData` in a loop, split on `\n`, keep the trailing partial line, handle each non-empty line, write reply via `output.write(Data((reply + "\n").utf8))`; on EOF handle a final partial line.
- [ ] **Step 4:** run, PASS.
- [ ] **Step 5: ccsm flag** — in `Sources/ccsm/main.swift` add `var mcpServer = false`, `case "--mcp-server": mcpServer = true`, usage line `  --mcp-server       run a read-only MCP server on stdin/stdout (see README)`. After the `claudeDir` existence check and before `if bench`:

```swift
if mcpServer {
    let cache = TranscriptCache()
    cache.load(from: TranscriptCache.defaultURL) // read only: never saved or pruned here
    let server = MCPServer(scan: {
        var o = ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: days,
                            now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.cache = cache
        return Scanner.scan(o)
    })
    server.serve(input: .standardInput, output: .standardOutput)
    exit(0)
}
```

  Check `TranscriptCache` is safe to reuse across scans (it is a class used by the app across scans; `pruneCache` stays false). `swift build 2>&1 | tail -5` clean.
- [ ] **Step 6:** smoke: `printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | .build/debug/ccsm --mcp-server --claude-dir <TempDir with sessions/ and projects/> --projects-dir <empty temp dir> | head -c 400` → two JSON lines. Full suite green. Commit `ccsm --mcp-server: read-only MCP over stdio`.

### Task 3: README

**Files:** Modify `README.md`.

- [ ] Add a section `## MCP server (for agents)` after the `ccsm` CLI section: what it is (read-only, stdio), registration `claude mcp add --scope user ccsm -- "$(pwd)/.build/release/ccsm" --mcp-server` (and where `scripts/make-app.sh` puts the binary if it bundles ccsm — check the script; else the `swift build -c release` path), the four tools with arguments, reason codes and risk classes (a short table each), the privacy note (metadata only; stuck task labels are the first line of the command), the 30 s memo and that each call may take a few seconds. Commit `README: MCP server`.
