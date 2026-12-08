# Projects View, Phase 1 (read-only) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A read-only Projects section in the window that groups each git repo's live sessions, worktrees, branches, transcripts and session leftovers on one page, coloured by status, with Reveal in Finder and Copy as the only actions.

**Architecture:** New core pieces collect what the existing scan does not: every cwd a session used (cache v6), `git worktree list` membership and four new worktree blockers, all transcript folders with per-file cwd, local branches, and session leftover files. A pure `ProjectBuilder` assigns all of it to projects; `Scanner.scan` returns a `ProjectInventory` beside the unchanged `Report` on full scans. The app shows it in a new first sidebar section; live state comes from the current report, so the 10 s fast scan keeps it fresh.

**Tech Stack:** Swift 6, SwiftPM, swift-testing (`@Test`, `#expect`), SwiftUI (macOS 15), `/usr/bin/git` 2.54.

**Spec:** `docs/superpowers/specs/2026-12-08-projects-view-design.md` (read it once; this plan implements phase 1 only).

**Long-plan note:** 10 tasks. Progress is tracked in `.superpowers/sdd/progress.md`; if the session ends, a fresh session resumes from that ledger and `git log`.

## Global Constraints

- Read-only: nothing the app or `ccsm` does in this plan deletes, moves or writes outside the app's own cache file (installing the built app in Task 10 is the developer's step, not app behaviour). No checkboxes, no remove buttons (phase 2).
- Git runs only through `Run.gitOut` / `Run.git` in `Leftovers.swift` (scrubbed env, `GIT_OPTIONAL_LOCKS=0`, `GIT_NO_LAZY_FETCH=1`, `core.fsmonitor=false`).
- Never open file contents under `~/.claude/file-history`, `session-env` or `/private/tmp/claude-<uid>`; list names, sizes, dates only. Never follow a symbolic link there.
- Session titles (`customTitle` in `<session>/custom-title.json`) are held in memory only: never in `TranscriptCache`, never in `--json`.
- `Report` and `ccsm --json` keep `schemaVersion` 1; additions are additive only (`LiveSessionReport.cwds`, four new `blockers` values).
- Colours (GitHub conventions): green = open/in use, purple = done/safe to remove, amber = needs you/a look, red = stuck/broken, gray = idle/unknown.
- SF Symbols: `arrow.triangle.branch` (in use), `arrow.triangle.merge` (safe/merged), `arrow.triangle.pull` (unmerged), `book.closed` (repo), `doc.badge.ellipsis` (uncommitted), `arrow.up.circle` (unpushed).
- Tags are as wide as their text: 4 pt horizontal padding.
- Test fixtures: a `TempDir` deletes its folder on deinit; any test that drops the `TempDir` binding keeps it alive with `defer { withExtendedLifetime(d) {} }`.
- TDD: every task shows its new tests failing before the code, then passing; run the full suite (`swift test`) at the end of each task and confirm counts.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

---

## File map

| File | Task | Responsibility |
| --- | --- | --- |
| `Sources/SessionMonitorCore/Transcript.swift` (modify) | 1 | cwd sets in accumulators and summary; `fileVersion` 6 |
| `Sources/SessionMonitorCore/Scanner.swift` (modify) | 1, 2, 7 | `LiveSessionReport.cwds`; worktree context; `Scanner.scan` |
| `Sources/SessionMonitorCore/WorktreeList.swift` (create) | 2 | parse `git worktree list --porcelain -z`; admin dir |
| `Sources/SessionMonitorCore/Leftovers.swift` (modify) | 2, 3 | new blockers; folder inventory |
| `Sources/MonitorUI/Model.swift` (modify) | 2 | `Merge.relabel` adds `in_use_by_session` |
| `Sources/MonitorUI/Store.swift` (modify) | 2, 7 | resolve session cwds; publish inventory |
| `Sources/SessionMonitorCore/Branches.swift` (create) | 4 | local branch facts |
| `Sources/SessionMonitorCore/SessionFiles.swift` (create) | 5 | file history, session folders, task output listing |
| `Sources/SessionMonitorCore/Projects.swift` (create) | 6 | types, `ProjectAssigner`, `ProjectBuilder`, `LiveState` |
| `Sources/SessionMonitorCore/SampleReports.swift` (modify) | 8 | `SampleProjects.inventory(now:)` |
| `Sources/MonitorUI/ProjectRows.swift` (create) | 8 | pure row model for the section |
| `Sources/MonitorUI/Navigation.swift`, `Summaries.swift`, `Rows.swift` (modify) | 8 | `.projects` section plumbing |
| `Sources/MonitorUI/Window/ProjectsView.swift` (create) | 9 | project list and page views |
| `Sources/MonitorUI/Window/MainWindow.swift`, `DetailView.swift` (modify) | 9 | wire the section and inspector |
| `Sources/CCSessionMonitor/main.swift` (modify) | 9 | `--window projects [--project <id>]` snapshot |
| `README.md` (modify) | 10 | blockers list, cache paragraph, Projects section |

---

### Task 1: Every cwd a session used (cache v6)

**Files:**
- Modify: `Sources/SessionMonitorCore/Transcript.swift` (`TranscriptSummary` ~43-74, `TranscriptAccumulator` ~272-373, `SubagentAccumulator` ~422-450, `fileVersion` ~526, `summarise` ~700-735)
- Modify: `Sources/SessionMonitorCore/Scanner.swift` (`LiveSessionReport` ~24-44, `liveReports` ~219-229)
- Test: `Tests/SessionMonitorCoreTests/CwdSetTests.swift` (create)

**Interfaces:**
- Produces: `TranscriptSummary.cwds: [String]` (sorted, main and subagent files, every distinct value); `LiveSessionReport.cwds: [String]?` (nil when no transcript); `CwdSet.cwd(in: LineView) -> String?`; `TranscriptCache.fileVersion == 6`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

/// A session can work in several folders (a subagent in a worktree): all of them are kept.
@Suite struct CwdSetTests {
    @Test func mainAndSubagentCwdsAreCollected() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0, cwd: "/r"), userPrompt(1, cwd: "/r/sub")])
        try d.writeJSONL("p/S1/subagents/agent-a.jsonl", [userPrompt(2, cwd: "/r/.claude/worktrees/agent-a")])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.cwd == "/r")
        #expect(s.cwds == ["/r", "/r/.claude/worktrees/agent-a", "/r/sub"])
    }

    @Test func everyDistinctCwdIsKeptOnce() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", (0..<100).map { userPrompt(Double($0), cwd: "/r/\($0 % 50)") })
        #expect(try TranscriptScanner.scan(url: f).cwds.count == 50)
    }

    @Test func cwdsSurviveSaveAndResume() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0, cwd: "/a")])
        let file = d.path("c.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        let c2 = TranscriptCache()
        #expect(c2.load(from: file))
        try append(f, [userPrompt(1, cwd: "/b")])
        let s = try c2.summary(url: f)
        #expect(s.cwds == ["/a", "/b"])
        #expect(s.bytesRead < s.bytes) // resumed, not reread
    }

    @Test func cacheVersionIsSix() {
        #expect(TranscriptCache.fileVersion == 6)
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter CwdSetTests 2>&1 | grep -E "error:|✘|Test run"`
Expected: compile error `value of type 'TranscriptSummary' has no member 'cwds'` / `cannot find 'CwdSet'`.

- [ ] **Step 3: Implement**

In `Transcript.swift`, above `struct TranscriptAccumulator`, add:

```swift
/// Folders a transcript file records as `cwd`, for telling which worktrees a session (or one of its
/// subagents) works in. Not capped: a dropped cwd could later let a worktree in use look removable.
enum CwdSet {
    /// The `cwd` of a line, if it has one. Escapes or `"cwd": "` spacing defeat the raw scan; then a full parse.
    static func cwd(in line: LineView) -> String? {
        if let c = line.rawString(after: "\"cwd\":\""), !c.isEmpty { return c }
        if line.contains("\"cwd\""), let c = line.json()?["cwd"] as? String, !c.isEmpty { return c }
        return nil
    }

    static func insert(_ c: String, into set: inout Set<String>) {
        set.insert(c)
    }
}
```

In `TranscriptSummary` add after `public var cwd: String?`:

```swift
    /// Every cwd recorded in the main transcript and its subagent transcripts, sorted.
    public var cwds: [String] = []
```

In `TranscriptAccumulator`: add `var cwds: Set<String> = []` after `var cwd: String?`; replace the `if cwd == nil { ... }` block in `consume` with:

```swift
        if let c = CwdSet.cwd(in: line) {
            if cwd == nil { cwd = c }
            CwdSet.insert(c, into: &cwds)
        }
```

Add `cwds` to `CodingKeys` (`case cwd, cwds, times, lastTs, compactions, usage, tracker`), encode `try c.encode(cwds.sorted(), forKey: .cwds)` after the cwd line, decode `cwds = Set(try c.decode([String].self, forKey: .cwds))` after the cwd line, and in `summary(...)` add `s.cwds = cwds.sorted()` after `s.cwd = cwd`.

In `SubagentAccumulator` add `var cwds: Set<String> = []` and at the top of `consume`:

```swift
        if let c = CwdSet.cwd(in: line) { CwdSet.insert(c, into: &cwds) }
```

(`SubagentAccumulator` uses synthesized `Codable`; the new key is required on decode, which the version bump makes safe.)

In `summarise`, after `ends.merge(...)` inside the subagent loop add `subCwds.formUnion(r.view.cwds)`, declare `var subCwds = Set<String>()` before the loop, and after `e.subs = subs` add:

```swift
        s.cwds = Array(Set(s.cwds).union(subCwds)).sorted()
```

Bump the version and its doc:

```swift
    /// 6: every cwd a main or subagent transcript records is kept (`cwds`), for worktree use.
    static let fileVersion = 6
```

In `Scanner.swift`, add to `LiveSessionReport` after `transcriptPath`:

```swift
    /// Every cwd the session's transcripts record (main and subagents); nil when no transcript was found.
    public var cwds: [String]? = nil
```

and in `liveReports` pass `cwds: s?.cwds` as the last argument of the `LiveSessionReport(...)` call.

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter CwdSetTests 2>&1 | grep -E "✘|Test run"` → `4 tests ... passed`.
Then the full suite: `swift test 2>&1 | grep -E "✘|Test run"` → both runs pass. Existing tests that pinned `fileVersion == 5` (grep `fileVersion`) must use `TranscriptCache.fileVersion`, not a literal; fix any literal found.

- [ ] **Step 5: Commit**

```bash
git add Sources/SessionMonitorCore/Transcript.swift Sources/SessionMonitorCore/Scanner.swift Tests/SessionMonitorCoreTests/CwdSetTests.swift
git commit -m "Cache v6: keep every cwd a session and its subagents record

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: Worktree membership and four new blockers

**Files:**
- Create: `Sources/SessionMonitorCore/WorktreeList.swift`
- Modify: `Sources/SessionMonitorCore/Leftovers.swift` (`WorktreeFacts`, `WorktreeSafety.order`/`blockers`, `WorktreeInspector.inspect`)
- Modify: `Sources/SessionMonitorCore/Scanner.swift` (leftovers block ~231-247)
- Modify: `Sources/MonitorUI/Model.swift` (`Merge.combine`, `Merge.relabel`)
- Modify: `Sources/MonitorUI/Store.swift` (`refreshFast` resolved paths)
- Test: `Tests/SessionMonitorCoreTests/WorktreeMembershipTests.swift` (create), `Tests/MonitorUITests/RelabelSessionCwdTests.swift` (create)

**Interfaces:**
- Consumes: `LiveSessionReport.cwds` (Task 1).
- Produces:
  - `struct WorktreeEntry { path: String; head: String?; branch: String?; locked: Bool; bare: Bool }`
  - `enum WorktreeList { static func parse(_ z: String) -> [WorktreeEntry]; static func list(repo: String) -> [WorktreeEntry]?; static func adminDir(worktree: String) -> String? }`
  - `enum WorktreeMembership { case unchecked, failed, entries([WorktreeEntry]) }`
  - `WorktreeInspector.inspect(_:liveCwds:liveUnknown:now:sessionCwds:membership:activeWindow:)` (new params defaulted: `[]`, `.unchecked`, `nil`)
  - blocker names `in_use_by_session`, `recently_active`, `locked`, `not_a_worktree`
  - `Merge.relabel(_:liveCwds:liveUnknown:sessionCwds:resolve:)`

- [ ] **Step 1: Write the failing tests**

`Tests/SessionMonitorCoreTests/WorktreeMembershipTests.swift`:

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

private func repoWithWorktree() throws -> (dir: TempDir, repo: URL, wt: URL) {
    let d = try TempDir()
    let repo = d.path("r")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    _ = try sh(repo, "git", "init", "-q", "-b", "main")
    _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
    _ = try sh(repo, "git", "worktree", "add", "-q", ".claude/worktrees/a", "-b", "a")
    return (d, repo, repo.appendingPathComponent(".claude/worktrees/a"))
}

@Suite struct WorktreeMembershipTests {
    @Test func parsesPorcelainZ() {
        let z = "worktree /r\0HEAD abc\0branch refs/heads/main\0\0worktree /r/.claude/worktrees/a\0HEAD def\0detached\0locked because\0\0"
        let e = WorktreeList.parse(z)
        #expect(e.map(\.path) == ["/r", "/r/.claude/worktrees/a"])
        #expect(e[0].branch == "refs/heads/main" && !e[0].locked)
        #expect(e[1].branch == nil && e[1].locked && e[1].head == "def")
    }

    @Test func listsRealWorktrees() throws {
        let (d, repo, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let e = try #require(WorktreeList.list(repo: repo.path))
        #expect(e.map { WorktreeInspector.resolved($0.path) }.contains(WorktreeInspector.resolved(wt.path)))
    }

    @Test func adminDirFollowsGitdirLineAbsoluteAndRelative() throws {
        let d = try TempDir()
        try d.write("wt/.git", "gitdir: /x/.git/worktrees/a-1\n")
        #expect(WorktreeList.adminDir(worktree: d.path("wt").path) == "/x/.git/worktrees/a-1")
        try d.write("wt2/.git", "gitdir: ../r/.git/worktrees/b\n")
        #expect(WorktreeList.adminDir(worktree: d.path("wt2").path)
                == URL(fileURLWithPath: d.path("r/.git/worktrees/b").path).standardizedFileURL.path)
        #expect(WorktreeList.adminDir(worktree: d.path("none").path) == nil)
    }

    @Test func memberWorktreeIsNotBlockedByMembership() throws {
        let (d, repo, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970,
                                          membership: .entries(WorktreeList.list(repo: repo.path) ?? []))
        #expect(!r.blockers.contains("not_a_worktree"))
        #expect(!r.blockers.contains("locked"))
    }

    @Test func lockedWorktreeIsBlocked() throws {
        let (d, repo, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        _ = try sh(repo, "git", "worktree", "lock", wt.path)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970,
                                          membership: .entries(WorktreeList.list(repo: repo.path) ?? []))
        #expect(r.blockers.contains("locked"))
    }

    @Test func cloneUnderWorktreesIsNotAWorktree() throws {
        let (d, repo, _) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let clone = repo.appendingPathComponent(".claude/worktrees/clone")
        _ = try sh(d.url, "git", "clone", "-q", repo.path, clone.path)
        let r = WorktreeInspector.inspect(clone, liveCwds: [], now: Date().timeIntervalSince1970,
                                          membership: .entries(WorktreeList.list(repo: repo.path) ?? []))
        #expect(r.blockers.contains("not_a_worktree"))
    }

    @Test func failedListingBlocksAsNotAWorktree() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970, membership: .failed)
        #expect(r.blockers.contains("not_a_worktree"))
    }

    @Test func sessionCwdInsideWorktreeBlocks() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970,
                                          sessionCwds: [wt.appendingPathComponent("src").path])
        #expect(r.blockers.contains("in_use_by_session"))
        #expect(!r.liveSession)
    }

    @Test func recentGitActivityBlocksOnlyWhenAsked() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        let now = Date().timeIntervalSince1970
        #expect(!WorktreeInspector.inspect(wt, liveCwds: [], now: now).blockers.contains("recently_active"))
        #expect(WorktreeInspector.inspect(wt, liveCwds: [], now: now, activeWindow: 1800).blockers.contains("recently_active"))
        // An hour later the same admin files are old.
        #expect(!WorktreeInspector.inspect(wt, liveCwds: [], now: now + 3600, activeWindow: 1800).blockers.contains("recently_active"))
    }

    @Test func missingAdminDirCountsAsRecentlyActive() throws {
        let (d, _, wt) = try repoWithWorktree()
        defer { withExtendedLifetime(d) {} }
        try "gitdir: /nonexistent/.git/worktrees/a\n".write(to: wt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        let r = WorktreeInspector.inspect(wt, liveCwds: [], now: Date().timeIntervalSince1970 + 3600, activeWindow: 1800)
        #expect(r.blockers.contains("recently_active"))
    }

    @Test func newBlockersHaveAnOrder() {
        #expect(WorktreeSafety.ordered(["not_a_worktree", "locked", "recently_active", "in_use_by_session", "uncommitted_changes"])
                == ["uncommitted_changes", "in_use_by_session", "recently_active", "locked", "not_a_worktree"])
    }
}
```

`Tests/MonitorUITests/RelabelSessionCwdTests.swift`:

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RelabelSessionCwdTests {
    @Test func subagentCwdFromFastScanBlocksTheWorktree() {
        let now = Date().timeIntervalSince1970
        var full: Report? = SampleReports.clear(now: now)
        let wt = full!.leftovers!.worktrees.first { $0.safeToRemove }!
        var fast = SampleReports.clear(now: now)
        fast.leftovers = nil
        fast.live[0].cwds = [wt.path + "/src"]
        let r = Merge.step(full: &full, fast: fast, resolve: { $0 })
        let after = r.leftovers!.worktrees.first { $0.path == wt.path }!
        #expect(after.blockers.contains("in_use_by_session"))
        #expect(!after.safeToRemove)
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter "WorktreeMembershipTests|RelabelSessionCwdTests" 2>&1 | grep -E "error:|✘|Test run"`
Expected: compile errors (`cannot find 'WorktreeList'`, extra arguments to `inspect`, `cwds`/`sessionCwds` unknown in relabel path).

- [ ] **Step 3: Implement `WorktreeList.swift`**

```swift
import Foundation

/// One entry of `git worktree list --porcelain -z`.
public struct WorktreeEntry: Equatable, Sendable {
    public var path: String
    public var head: String?
    /// Full ref (`refs/heads/x`); nil when detached or bare.
    public var branch: String?
    public var locked: Bool
    public var bare: Bool
}

/// Whether a worktree under `.claude/worktrees` is one of its repo's linked worktrees.
public enum WorktreeMembership: Sendable {
    /// Not checked (tests, old callers): no `not_a_worktree` / `locked` blocker.
    case unchecked
    /// `git worktree list` failed: fail closed (`not_a_worktree`).
    case failed
    case entries([WorktreeEntry])
}

public enum WorktreeList {
    /// Records are NUL-terminated lines; an empty line ends a worktree.
    public static func parse(_ z: String) -> [WorktreeEntry] {
        var out: [WorktreeEntry] = []
        var cur: WorktreeEntry?
        for line in z.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) {
            if line.isEmpty {
                if let c = cur { out.append(c) }
                cur = nil
                continue
            }
            if line.hasPrefix("worktree ") {
                if let c = cur { out.append(c) }
                cur = WorktreeEntry(path: String(line.dropFirst(9)), head: nil, branch: nil, locked: false, bare: false)
            } else if line.hasPrefix("HEAD ") {
                cur?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                cur?.branch = String(line.dropFirst(7))
            } else if line == "locked" || line.hasPrefix("locked ") {
                cur?.locked = true
            } else if line == "bare" {
                cur?.bare = true
            }
        }
        if let c = cur { out.append(c) }
        return out
    }

    /// nil when git fails.
    public static func list(repo: String) -> [WorktreeEntry]? {
        Run.gitOut(["-C", repo, "worktree", "list", "--porcelain", "-z"]).map(parse)
    }

    /// The admin dir named by the worktree's `.git` file (`gitdir: <path>`), relative paths resolved
    /// against the worktree folder. nil when `.git` is missing, not a regular file, or has no such line.
    public static func adminDir(worktree: String) -> String? {
        let gitFile = (worktree as NSString).appendingPathComponent(".git")
        var st = stat()
        guard lstat(gitFile, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              let text = try? String(contentsOfFile: gitFile, encoding: .utf8) else { return nil }
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir: ") }) else { return nil }
        let p = String(line.dropFirst("gitdir: ".count)).trimmingCharacters(in: .whitespaces)
        let abs = p.hasPrefix("/") ? p : (worktree as NSString).appendingPathComponent(p)
        return URL(fileURLWithPath: abs).standardizedFileURL.path
    }
}
```

- [ ] **Step 4: Implement the blockers in `Leftovers.swift`**

Add to `WorktreeFacts` (after `liveSessionsUnknown`):

```swift
    /// A live session's transcript (or a subagent's) records a cwd inside the worktree.
    public var inUseBySession = false
    /// Git admin files (index, HEAD, logs/HEAD) changed recently, or could not be read.
    public var recentlyActive = false
    public var locked = false
    /// Not one of the repo's linked worktrees (or the list could not be read).
    public var notAWorktree = false
```

`WorktreeSafety.order` becomes:

```swift
    static let order = ["uncommitted_changes", "head_not_on_any_branch", "unpushed_commits", "submodules_not_checked",
                        "live_session", "live_sessions_unknown", "secret_like_ignored_files",
                        "in_use_by_session", "recently_active", "locked", "not_a_worktree"]
```

In `blockers(_:)`, the new blockers apply even when git failed (a broken checkout must still show `not_a_worktree` / `recently_active`). Add a helper and use it in both returns:

```swift
    /// Blockers that do not depend on `git status` succeeding.
    static func sessionAndAdminBlockers(_ f: WorktreeFacts) -> [String] {
        var b: [String] = []
        if f.inUseBySession { b.append("in_use_by_session") }
        if f.recentlyActive { b.append("recently_active") }
        if f.locked { b.append("locked") }
        if f.notAWorktree { b.append("not_a_worktree") }
        return b
    }
```

The early return becomes `if f.gitError { return ["git_error"] + sessionAndAdminBlockers(f) }`, and before the final `return b` add `b += sessionAndAdminBlockers(f)`. Add a test to `WorktreeMembershipTests`:

```swift
    @Test func gitErrorKeepsTheNewBlockers() {
        var f = WorktreeFacts(dirtyCount: 0, headOnBranch: true, upstream: nil, ahead: nil, secretLikeIgnored: [],
                              liveSession: false, gitError: true)
        f.notAWorktree = true
        f.recentlyActive = true
        #expect(WorktreeSafety.blockers(f) == ["git_error", "recently_active", "not_a_worktree"])
    }
```

(Match `WorktreeFacts`' existing memberwise initialiser; adjust the argument list to its real one.)

Change `inspect`'s signature to:

```swift
    public static func inspect(_ dir: URL, liveCwds: [String], liveUnknown: Bool = false, now: Double,
                               sessionCwds: [String] = [], membership: WorktreeMembership = .unchecked,
                               activeWindow: Double? = nil) -> WorktreeReport {
```

After the `let live = liveCwds.contains { ... }` block add:

```swift
        let inUse = !live && sessionCwds.contains { c in
            let rc = resolved(c)
            return rc == realPath || rc.hasPrefix(realPath + "/")
        }
        var locked = false, notMember = false
        switch membership {
        case .unchecked: break
        case .failed: notMember = true
        case .entries(let es):
            if let e = es.first(where: { resolved($0.path) == realPath }) { locked = e.locked } else { notMember = true }
        }
        var recent = false
        if let window = activeWindow {
            if let admin = WorktreeList.adminDir(worktree: path) {
                var newest: Double?
                for f in ["index", "HEAD", "logs/HEAD"] {
                    var st = stat()
                    if lstat((admin as NSString).appendingPathComponent(f), &st) == 0 {
                        newest = max(newest ?? 0, Double(st.st_mtimespec.tv_sec))
                    }
                }
                // No admin file readable: fail closed.
                recent = newest.map { now - $0 < window } ?? true
            } else {
                recent = true
            }
        }
```

and pass them into `WorktreeFacts(...)`: add `inUseBySession: inUse, recentlyActive: recent, locked: locked, notAWorktree: notMember` (as labelled arguments after `liveSessionsUnknown:`).

- [ ] **Step 5: Wire the scanner**

In `Scanner.run`'s leftovers block replace the inspect loop with:

```swift
            let sessionCwds = live.flatMap { summaries[$0.sessionId]?.cwds ?? [] }
            let wts = o.projectsDir.map { WorktreeInspector.discover(projectsDir: $0) } ?? []
            // One `git worktree list` per repo.
            let repoOf = { (u: URL) in u.standardizedFileURL.path.components(separatedBy: "/.claude/worktrees/").first ?? u.path }
            let lists = Locked<[String: WorktreeMembership]>([:])
            let repoPaths = Array(Set(wts.map(repoOf)))
            DispatchQueue.concurrentPerform(iterations: repoPaths.count) { i in
                let m: WorktreeMembership = WorktreeList.list(repo: repoPaths[i]).map { .entries($0) } ?? .failed
                lists.mutate { $0[repoPaths[i]] = m }
            }
            let membership = lists.get
            let reports = Locked<[WorktreeReport]>([])
            DispatchQueue.concurrentPerform(iterations: wts.count) { i in
                let r = WorktreeInspector.inspect(wts[i], liveCwds: liveCwds, liveUnknown: sessionsDirError != nil, now: o.now,
                                                  sessionCwds: sessionCwds, membership: membership[repoOf(wts[i])] ?? .failed,
                                                  activeWindow: 1800)
                reports.mutate { $0.append(r) }
            }
```

Expose the lists for Task 7 by keeping `membership` in a local named `worktreeLists` (Task 7 reads it); no other change here.

- [ ] **Step 6: `Merge.relabel` and the store**

In `Model.swift` change `relabel`'s signature to `static func relabel(_ l: Leftovers, liveCwds: [String], liveUnknown: Bool = false, sessionCwds: [String] = [], resolve: ...)`, compute `let used = sessionCwds.map(resolve)` beside `cwds`, and replace the end of the per-worktree closure (from `guard !w.blockers.contains("live_session")`) with:

```swift
            let wp = resolve(w.path)
            let inside = { (c: String) in c == wp || c.hasPrefix(wp + "/") }
            if !w.blockers.contains("live_session"), cwds.contains(where: inside) {
                w.liveSession = true
                w.blockers = WorktreeSafety.ordered(w.blockers + ["live_session"])
            } else if !w.blockers.contains("live_session"), !w.blockers.contains("in_use_by_session"), used.contains(where: inside) {
                w.blockers = WorktreeSafety.ordered(w.blockers + ["in_use_by_session"])
            }
            return w
```

In `combine`, pass `sessionCwds: fast.live.flatMap { $0.cwds ?? [] }` to `relabel`.

In `Store.refreshFast`, the resolve loop becomes:

```swift
            for p in r.live.compactMap(\.cwd) + r.live.flatMap({ $0.cwds ?? [] }) + worktreePaths {
                resolvedPaths[p] = WorktreeInspector.resolved(p)
            }
```

- [ ] **Step 7: Run to verify they pass**

Run: `swift test --filter "WorktreeMembershipTests|RelabelSessionCwdTests" 2>&1 | grep -E "✘|Test run"` → pass.
Full suite: `swift test 2>&1 | grep -E "✘|Test run"` → pass (existing `inspect` callers keep defaults, so no recently_active in old tests).

- [ ] **Step 8: Commit**

```bash
git add Sources/SessionMonitorCore/WorktreeList.swift Sources/SessionMonitorCore/Leftovers.swift Sources/SessionMonitorCore/Scanner.swift Sources/MonitorUI/Model.swift Sources/MonitorUI/Store.swift Tests/SessionMonitorCoreTests/WorktreeMembershipTests.swift Tests/MonitorUITests/RelabelSessionCwdTests.swift
git commit -m "Worktrees: membership check and in_use_by_session, recently_active, locked, not_a_worktree blockers

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: All transcript folders, sized, with per-file cwd

**Files:**
- Modify: `Sources/SessionMonitorCore/Leftovers.swift` (`TranscriptFolders`)
- Test: `Tests/SessionMonitorCoreTests/FolderInventoryTests.swift` (create)

**Interfaces:**
- Produces:
  - `struct FolderSession { id: String; path: String; cwd: String?; cwdState: CwdState; bytes: Int64; lastModified: Double? }` (bytes = the `.jsonl` plus its `<id>/` folder)
  - `struct FolderInventory { name: String; path: String; sessions: [FolderSession]; hasMemory: Bool; sizeBytes: Int64; var removableWhole: Bool }`
  - `TranscriptFolders.inventory(projectsRoot: URL, knownCwds: [String: String]) -> [FolderInventory]` (`knownCwds`: session id → cwd from in-window summaries, so those files are not read again)
  - `TranscriptFolders.index` and the report's `transcriptFolders` are unchanged.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct FolderInventoryTests {
    @Test func everyFolderIsListedAndSized() throws {
        let d = try TempDir()
        let live = d.path("repo")
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        try d.writeJSONL("projects/-repo/S1.jsonl", [userPrompt(0, cwd: live.path)])
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])
        #expect(inv.count == 1)
        #expect(inv[0].sizeBytes > 0)
        #expect(inv[0].sessions.map(\.cwdState) == [.exists])
        #expect(!inv[0].removableWhole)
    }

    @Test func goneFolderIsRemovableOnlyWhenEveryFileIsGone() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-gone/S1.jsonl", [userPrompt(0, cwd: d.path("gone-a").path)])
        try d.writeJSONL("projects/-gone/S2.jsonl", [userPrompt(0, cwd: d.path("gone-b").path)])
        #expect(TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])[0].removableWhole)
        // One session in the same folder still points at an existing folder.
        try FileManager.default.createDirectory(at: d.path("here"), withIntermediateDirectories: true)
        try d.writeJSONL("projects/-gone/S3.jsonl", [userPrompt(0, cwd: d.path("here").path)])
        #expect(!TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])[0].removableWhole)
    }

    @Test func unknownCwdOrMemoryBlocksWholeRemoval() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-g1/S1.jsonl", [userPrompt(0, cwd: d.path("gone").path)])
        try d.writeJSONL("projects/-g1/S2.jsonl", [["type": "summary"]]) // no cwd anywhere
        try d.writeJSONL("projects/-g2/S3.jsonl", [userPrompt(0, cwd: d.path("gone2").path)])
        try d.write("projects/-g2/memory/MEMORY.md", "x")
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])
        #expect(inv.first { $0.name == "-g1" }?.removableWhole == false)
        let g2 = try #require(inv.first { $0.name == "-g2" })
        #expect(g2.hasMemory && !g2.removableWhole)
    }

    @Test func knownCwdIsUsedWithoutReading() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-x/S1.jsonl", [["type": "summary"]])
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: ["S1": "/nowhere/at/all"])
        #expect(inv[0].sessions[0].cwd == "/nowhere/at/all")
    }

    @Test func sessionBytesIncludeItsFolder() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-x/S1.jsonl", [userPrompt(0)])
        try d.write("projects/-x/S1/subagents/agent-a.jsonl", String(repeating: "x", count: 10_000))
        let s = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])[0].sessions[0]
        #expect(s.bytes >= 10_000)
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter FolderInventoryTests 2>&1 | grep -E "error:|Test run"` → `cannot find 'inventory'`/`FolderInventory`.

- [ ] **Step 3: Implement** (append to `Leftovers.swift`, after `TranscriptFolder`)

```swift
/// One transcript of a folder, with the cwd it records.
public struct FolderSession: Sendable, Equatable {
    public var id: String
    public var path: String
    public var cwd: String?
    public var cwdState: CwdState
    /// The `.jsonl` and its `<id>/` folder (subagents, title).
    public var bytes: Int64
    public var lastModified: Double?
}

/// Every transcript folder, for the Projects view (the report's `transcriptFolders` stays gone/undetermined only).
public struct FolderInventory: Sendable, Equatable {
    public var name: String
    public var path: String
    public var sessions: [FolderSession]
    /// Holds Claude Code's per-project `memory/` folder: never removed as a whole.
    public var hasMemory: Bool
    public var sizeBytes: Int64

    /// Every transcript's cwd is known and gone, there is at least one, and no `memory/`.
    public var removableWhole: Bool {
        !sessions.isEmpty && !hasMemory && sessions.allSatisfy { $0.cwd != nil && $0.cwdState == .gone }
    }
}

extension TranscriptFolders {
    public static func inventory(projectsRoot: URL, knownCwds: [String: String]) -> [FolderInventory] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: projectsRoot.path)) ?? []).sorted()
        return names.compactMap { name in
            let dir = projectsRoot.appendingPathComponent(name)
            var st = stat()
            guard lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
            let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileAllocatedSizeKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
            let sessions = files.map { f -> FolderSession in
                let id = f.deletingPathExtension().lastPathComponent
                let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileAllocatedSizeKey])
                let cwd = knownCwds[id] ?? firstCwd(f)
                let sub = dir.appendingPathComponent(id)
                return FolderSession(id: id, path: f.path, cwd: cwd, cwdState: cwd.map(cwdState) ?? .undetermined,
                                     bytes: Int64(v?.fileAllocatedSize ?? 0) + treeSize(sub),
                                     lastModified: v?.contentModificationDate?.timeIntervalSince1970)
            }
            var isDir: ObjCBool = false
            let memory = fm.fileExists(atPath: dir.appendingPathComponent("memory").path, isDirectory: &isDir) && isDir.boolValue
            return FolderInventory(name: name, path: dir.path, sessions: sessions, hasMemory: memory, sizeBytes: treeSize(dir))
        }
    }
}
```

- [ ] **Step 4: Run to verify they pass**, then the full suite (`swift test 2>&1 | grep -E "✘|Test run"`).

- [ ] **Step 5: Commit**

```bash
git add Sources/SessionMonitorCore/Leftovers.swift Tests/SessionMonitorCoreTests/FolderInventoryTests.swift
git commit -m "Transcript folders: inventory of every folder with per-file cwd and size

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Local branches

**Files:**
- Create: `Sources/SessionMonitorCore/Branches.swift`
- Test: `Tests/SessionMonitorCoreTests/BranchTests.swift` (create)

**Interfaces:**
- Consumes: `WorktreeEntry` (Task 2).
- Produces:
  - `struct BranchInfo { name: String; tip: String; upstream: String?; upstreamExists: Bool; merged: Bool; noOwnCommits: Bool; notInDefault: Int?; checkedOutAt: String?; isDefaultLocal: Bool; lastCommitAt: Double?; var selectable: Bool }`
  - `enum BranchInspector { static func defaultRef(repo: String) -> String?; static func list(repo: String, worktrees: [WorktreeEntry]) -> [BranchInfo]? }`

`selectable` (used for purple colouring in phase 1 and selection in phase 2) = `merged && !noOwnCommits && !isDefaultLocal && checkedOutAt == nil`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

private func commit(_ repo: URL, _ msg: String) throws {
    _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", msg)
}

private func fixture() throws -> (TempDir, URL) {
    let d = try TempDir()
    let r = d.path("r")
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    _ = try sh(r, "git", "init", "-q", "-b", "main")
    try commit(r, "i")
    // merged: one own commit, then fast-forwarded into main
    _ = try sh(r, "git", "checkout", "-q", "-b", "done"); try commit(r, "d"); _ = try sh(r, "git", "checkout", "-q", "main")
    _ = try sh(r, "git", "merge", "-q", "--ff-only", "done")
    // unmerged: two own commits
    _ = try sh(r, "git", "checkout", "-q", "-b", "wip"); try commit(r, "w1"); try commit(r, "w2"); _ = try sh(r, "git", "checkout", "-q", "main")
    // fresh: created at main, never moved
    _ = try sh(r, "git", "branch", "fresh")
    // squash-merged: own commit squashed into main
    _ = try sh(r, "git", "checkout", "-q", "-b", "sq"); try commit(r, "s"); _ = try sh(r, "git", "checkout", "-q", "main")
    _ = try sh(r, "git", "merge", "-q", "--squash", "sq"); try commit(r, "squash sq")
    // checked out in a worktree
    _ = try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/w", "-b", "inwt")
    return (d, r)
}

@Suite struct BranchTests {
    @Test func classifiesLocalBranches() throws {
        let (d, r) = try fixture()
        defer { withExtendedLifetime(d) {} }
        let wts = try #require(WorktreeList.list(repo: r.path))
        let b = Dictionary(uniqueKeysWithValues: try #require(BranchInspector.list(repo: r.path, worktrees: wts)).map { ($0.name, $0) })
        #expect(BranchInspector.defaultRef(repo: r.path) == "refs/heads/main")
        #expect(b["main"]?.isDefaultLocal == true && b["main"]?.selectable == false)
        #expect(b["done"]?.merged == true && b["done"]?.noOwnCommits == false && b["done"]?.selectable == true)
        #expect(b["wip"]?.merged == false && b["wip"]?.notInDefault == 2)
        #expect(b["fresh"]?.merged == true && b["fresh"]?.noOwnCommits == true && b["fresh"]?.selectable == false)
        #expect(b["sq"]?.merged == false && b["sq"]?.notInDefault == 1) // squash looks unmerged
        #expect(b["inwt"]?.checkedOutAt != nil && b["inwt"]?.selectable == false)
    }

    @Test func remoteDefaultAndTrackedUpstream() throws {
        let (d, r) = try fixture()
        defer { withExtendedLifetime(d) {} }
        let c = d.path("c")
        _ = try sh(d.url, "git", "clone", "-q", r.path, c.path)
        _ = try sh(c, "git", "branch", "-q", "--track", "done", "origin/done")
        let b = try #require(BranchInspector.list(repo: c.path, worktrees: WorktreeList.list(repo: c.path) ?? []))
        #expect(BranchInspector.defaultRef(repo: c.path) == "refs/remotes/origin/main")
        let done = try #require(b.first { $0.name == "done" })
        #expect(done.upstream == "refs/remotes/origin/done" && done.upstreamExists)
        #expect(b.first { $0.name == "main" }?.isDefaultLocal == true)
    }

    @Test func noDefaultBranchMeansNothingMerged() throws {
        let d = try TempDir()
        let r = d.path("r")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        _ = try sh(r, "git", "init", "-q", "-b", "trunk")
        try commit(r, "i")
        _ = try sh(r, "git", "branch", "x")
        let b = try #require(BranchInspector.list(repo: r.path, worktrees: WorktreeList.list(repo: r.path) ?? []))
        #expect(BranchInspector.defaultRef(repo: r.path) == nil)
        #expect(b.allSatisfy { !$0.merged })
    }
}
```

- [ ] **Step 2: Run to verify they fail** (`swift test --filter BranchTests`) → `cannot find 'BranchInspector'`.

- [ ] **Step 3: Implement `Branches.swift`**

```swift
import Foundation

public struct BranchInfo: Sendable, Equatable {
    public var name: String
    public var tip: String
    /// Full upstream ref (`refs/remotes/origin/x`), when configured.
    public var upstream: String?
    public var upstreamExists: Bool
    /// The tip is in the default branch.
    public var merged: Bool
    /// Its reflog holds only the creation entry: never moved since it was made.
    public var noOwnCommits: Bool
    /// Commits not in the default branch (nil when merged or unknown).
    public var notInDefault: Int?
    /// Worktree path (main checkout included) that has it checked out.
    public var checkedOutAt: String?
    /// The local branch of the same short name as the default (e.g. `main`).
    public var isDefaultLocal: Bool
    public var lastCommitAt: Double?

    /// Merged, has moved since it was made, not the default's local counterpart, not checked out.
    public var selectable: Bool { merged && !noOwnCommits && !isDefaultLocal && checkedOutAt == nil }
}

public enum BranchInspector {
    /// `refs/remotes/origin/HEAD`'s target, else local `main`, else local `master`, else nil.
    public static func defaultRef(repo: String) -> String? {
        if let t = Run.gitOut(["-C", repo, "symbolic-ref", "-q", "refs/remotes/origin/HEAD"], acceptFailure: true)?
            .trimmingCharacters(in: .whitespacesAndNewlines), t.hasPrefix("refs/") { return t }
        let heads = Set((Run.gitOut(["-C", repo, "for-each-ref", "--format=%(refname)", "refs/heads/main", "refs/heads/master"]) ?? "")
            .split(separator: "\n").map(String.init))
        return ["refs/heads/main", "refs/heads/master"].first(where: heads.contains)
    }

    /// nil when git fails.
    public static func list(repo: String, worktrees: [WorktreeEntry]) -> [BranchInfo]? {
        guard let out = Run.gitOut(["-C", repo, "for-each-ref",
                                    "--format=%(refname)%00%(objectname)%00%(upstream)%00%(committerdate:unix)", "refs/heads"])
        else { return nil }
        let def = defaultRef(repo: repo)
        // refs/heads/<name> or refs/remotes/<remote>/<name>; <name> may contain '/'.
        let defShort = def.map { d -> String in
            let parts = d.split(separator: "/", omittingEmptySubsequences: false)
            return parts.dropFirst(d.hasPrefix("refs/remotes/") ? 3 : 2).joined(separator: "/")
        }
        let remotes = Set((Run.gitOut(["-C", repo, "for-each-ref", "--format=%(refname)", "refs/remotes"]) ?? "")
            .split(separator: "\n").map(String.init))
        let merged: Set<String> = def.map { d in
            Set((Run.gitOut(["-C", repo, "for-each-ref", "--merged", d, "--format=%(refname)", "refs/heads"]) ?? "")
                .split(separator: "\n").map(String.init))
        } ?? []
        var checkedOut: [String: String] = [:]
        for w in worktrees { if let b = w.branch { checkedOut[b] = w.path } }
        return out.split(separator: "\n").compactMap { line -> BranchInfo? in
            let f = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4, f[0].hasPrefix("refs/heads/") else { return nil }
            let ref = f[0], name = String(ref.dropFirst("refs/heads/".count))
            let isMerged = merged.contains(ref)
            var noOwn = false
            var notIn: Int?
            if isMerged {
                let log = Run.gitOut(["-C", repo, "reflog", "show", "--format=%gs", ref], acceptFailure: true) ?? ""
                let entries = log.split(separator: "\n")
                noOwn = entries.count == 1 && entries[0].hasPrefix("branch: Created from")
            } else if let d = def {
                notIn = Run.gitOut(["-C", repo, "rev-list", "--count", "\(d)..\(ref)"])
                    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            return BranchInfo(name: name, tip: f[1], upstream: f[2].isEmpty ? nil : f[2],
                              upstreamExists: !f[2].isEmpty && remotes.contains(f[2]), merged: isMerged,
                              noOwnCommits: noOwn, notInDefault: notIn, checkedOutAt: checkedOut[ref],
                              isDefaultLocal: name == defShort, lastCommitAt: Double(f[3]))
        }
    }
}
```

Add to `BranchTests` (uses the same fixture style):

```swift
    @Test func defaultWithSlashKeepsTheFullName() throws {
        let d = try TempDir()
        let r = d.path("r")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        _ = try sh(r, "git", "init", "-q", "-b", "release/stable")
        try commit(r, "i")
        _ = try sh(r, "git", "branch", "stable")
        _ = try sh(r, "git", "update-ref", "refs/remotes/origin/release/stable", "HEAD")
        _ = try sh(r, "git", "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/release/stable")
        let b = try #require(BranchInspector.list(repo: r.path, worktrees: WorktreeList.list(repo: r.path) ?? []))
        #expect(b.first { $0.name == "release/stable" }?.isDefaultLocal == true)
        #expect(b.first { $0.name == "stable" }?.isDefaultLocal == false)
    }
```

Note for the implementer: `defaultRef` for a repo with a local `main` and no remote returns `refs/heads/main`, and then local `main` is both the default and its own local counterpart (`isDefaultLocal`), which is intended.

- [ ] **Step 4: Run to verify they pass**, then the full suite.

- [ ] **Step 5: Commit**

```bash
git add Sources/SessionMonitorCore/Branches.swift Tests/SessionMonitorCoreTests/BranchTests.swift
git commit -m "Branches: default branch, merged, no own commits, upstream and checkout facts

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: Session leftover files

**Files:**
- Create: `Sources/SessionMonitorCore/SessionFiles.swift`
- Test: `Tests/SessionMonitorCoreTests/SessionFilesTests.swift` (create)

**Interfaces:**
- Produces:
  - `struct SessionLeftover { enum Kind: String { case fileHistory, sessionEnv, taskOutput }; kind: Kind; sessionId: String; path: String; bytes: Int64; lastModified: Double? }`
  - `enum SessionFiles { static func list(claudeDir: URL, tmpRoot: URL) -> [SessionLeftover]; static func isInside(_ path: String, root: String) -> Bool; static var defaultTmpRoot: URL }`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct SessionFilesTests {
    @Test func listsFileHistorySessionEnvAndTaskOutputBySession() throws {
        let d = try TempDir()
        try d.write("claude/file-history/S1/abc@v1", String(repeating: "x", count: 5_000))
        try FileManager.default.createDirectory(at: d.path("claude/session-env/S2"), withIntermediateDirectories: true)
        try d.write("tmp/-repo/S3/tasks/b1.output", String(repeating: "y", count: 3_000))
        let l = SessionFiles.list(claudeDir: d.path("claude"), tmpRoot: d.path("tmp"))
        #expect(Set(l.map { "\($0.kind.rawValue):\($0.sessionId)" }) == ["fileHistory:S1", "sessionEnv:S2", "taskOutput:S3"])
        #expect(l.first { $0.kind == .fileHistory }!.bytes >= 5_000)
        #expect(l.first { $0.kind == .taskOutput }!.path.hasSuffix("/S3/tasks"))
    }

    @Test func linksAreNeverCounted() throws {
        let d = try TempDir()
        try d.write("outside/big", String(repeating: "z", count: 50_000))
        try d.write("tmp/-repo/S3/tasks/real.output", "ok")
        try FileManager.default.createSymbolicLink(at: d.path("tmp/-repo/S3/tasks/link.output"), withDestinationURL: d.path("outside/big"))
        // A linked session folder under file-history is skipped entirely.
        try FileManager.default.createDirectory(at: d.path("claude/file-history"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("claude/file-history/S9"), withDestinationURL: d.path("outside"))
        let l = SessionFiles.list(claudeDir: d.path("claude"), tmpRoot: d.path("tmp"))
        #expect(l.first { $0.kind == .taskOutput }!.bytes < 50_000)
        #expect(!l.contains { $0.sessionId == "S9" })
    }

    @Test func insideChecksTheResolvedParent() throws {
        let d = try TempDir()
        try d.write("root/a/f", "x")
        try d.write("elsewhere/f", "x")
        try FileManager.default.createSymbolicLink(at: d.path("root/linked"), withDestinationURL: d.path("elsewhere"))
        #expect(SessionFiles.isInside(d.path("root/a/f").path, root: d.path("root").path))
        #expect(!SessionFiles.isInside(d.path("root/linked/f").path, root: d.path("root").path)) // parent leaves the root
        #expect(!SessionFiles.isInside(d.path("root/linked").path, root: d.path("root").path))   // the item is a link
        #expect(!SessionFiles.isInside(d.path("elsewhere/f").path, root: d.path("root").path))
    }
}
```

- [ ] **Step 2: Run to verify they fail** → `cannot find 'SessionFiles'`.

- [ ] **Step 3: Implement `SessionFiles.swift`**

```swift
import Foundation

/// A session's files outside its transcript: listed and measured only, never opened.
public struct SessionLeftover: Sendable, Equatable {
    public enum Kind: String, Sendable { case fileHistory, sessionEnv, taskOutput }
    public var kind: Kind
    public var sessionId: String
    /// The session's folder (file history, session env) or its `tasks` folder (task output).
    public var path: String
    /// Regular files only; links are not followed or counted.
    public var bytes: Int64
    public var lastModified: Double?
}

public enum SessionFiles {
    public static var defaultTmpRoot: URL { URL(fileURLWithPath: "/private/tmp/claude-\(getuid())") }

    /// The item is not a link and its parent, resolved, lies inside the resolved root.
    public static func isInside(_ path: String, root: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return false }
        let parent = WorktreeInspector.resolved((path as NSString).deletingLastPathComponent)
        let r = WorktreeInspector.resolved(root)
        return parent == r || parent.hasPrefix(r + "/")
    }

    public static func list(claudeDir: URL, tmpRoot: URL) -> [SessionLeftover] {
        var out: [SessionLeftover] = []
        for (kind, dir) in [(SessionLeftover.Kind.fileHistory, claudeDir.appendingPathComponent("file-history")),
                            (.sessionEnv, claudeDir.appendingPathComponent("session-env"))] {
            for (name, path) in children(dir.path) where isDirectory(path) && isInside(path, root: dir.path) {
                out.append(SessionLeftover(kind: kind, sessionId: name, path: path, bytes: regularBytes(path),
                                           lastModified: mtime(path)))
            }
        }
        // <tmpRoot>/<folder>/<session id>/tasks/
        for (_, folder) in children(tmpRoot.path) where isDirectory(folder) {
            for (sid, sdir) in children(folder) where isDirectory(sdir) {
                let tasks = (sdir as NSString).appendingPathComponent("tasks")
                guard isDirectory(tasks), isInside(tasks, root: tmpRoot.path) else { continue }
                out.append(SessionLeftover(kind: .taskOutput, sessionId: sid, path: tasks, bytes: regularBytes(tasks),
                                           lastModified: mtime(tasks)))
            }
        }
        return out
    }

    static func children(_ dir: String) -> [(String, String)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .map { ($0, (dir as NSString).appendingPathComponent($0)) }
    }

    /// A real directory (lstat: a link to one is not).
    static func isDirectory(_ p: String) -> Bool {
        var st = stat()
        return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func mtime(_ p: String) -> Double? {
        var st = stat()
        return lstat(p, &st) == 0 ? Double(st.st_mtimespec.tv_sec) : nil
    }

    /// Allocated size of regular files below `dir`; the enumerator does not descend into links.
    static func regularBytes(_ dir: String) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileAllocatedSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let e = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys)
        while let u = e?.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isSymbolicLink != true, v?.isRegularFile == true { total += Int64(v?.fileAllocatedSize ?? 0) }
        }
        return total
    }
}
```

- [ ] **Step 4: Run to verify they pass**, then the full suite.

- [ ] **Step 5: Commit**

```bash
git add Sources/SessionMonitorCore/SessionFiles.swift Tests/SessionMonitorCoreTests/SessionFilesTests.swift
git commit -m "Session files: list file history, session folders and task output, links never followed

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: Projects: assignment and inventory builder

**Files:**
- Create: `Sources/SessionMonitorCore/Projects.swift`
- Test: `Tests/SessionMonitorCoreTests/ProjectTests.swift` (create)

**Interfaces:**
- Consumes: `TranscriptSummary.cwds` (1), `WorktreeEntry` (2), `FolderInventory`/`FolderSession` (3), `BranchInfo` (4), `SessionLeftover` (5), `WorktreeReport`, `HealthFlag`.
- Produces:
  - `enum ProjectKey: Hashable { case repo(String), gone(String), noRepo }`
  - `enum ProjectAssigner { static func repos(projectsDir: URL) -> [String]; static func assign(_ path: String?, repos: [String]) -> ProjectKey }`
  - `struct ProjectSession { id; title: String?; cwd: String?; paths: [String]; bytes: Int64; subagentCount: Int?; lastActivity: Double?; inWindow: Bool; worktree: String?; flags: [HealthFlag] }`
  - `struct Project { enum Kind { case repo, gone, noRepo }; id: String; kind; name: String; path: String?; sessions: [ProjectSession]; worktrees: [WorktreeReport]; branches: [BranchInfo]; branchesFailed: Bool; folders: [FolderInventory]; leftovers: [SessionLeftover] }`
  - `struct ProjectInventory { projects: [Project]; generatedAt: Double }`
  - `struct LiveState { sessionIds: Set<String>; unknown: Bool }` with `func inUse(_ sessionId: String) -> Bool` (true when `unknown`)
  - `extension Project { func removableBytes(_ live: LiveState) -> Int64; func inUseBytes(_ live: LiveState) -> Int64 }`
  - `enum ProjectBuilder { struct Input {...}; static func build(_ i: Input, now: Double, title: (String) -> String?) -> ProjectInventory }`
  - `ProjectBuilder.readTitle(transcriptPath:) -> String?`

Project ids: `repo:<resolved path>`, `gone:<path>`, `norepo`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

private func mkRepo(_ u: URL) throws {
    try FileManager.default.createDirectory(at: u.appendingPathComponent(".git"), withIntermediateDirectories: true)
}

@Suite struct ProjectAssignerTests {
    @Test func rulesInOrder() throws {
        let d = try TempDir()
        let repo = d.path("p/app")
        try mkRepo(repo)
        let r = WorktreeInspector.resolved(repo.path)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        // A worktree's .git is a file: rule 1 assigns it to the repo, even when the folder is gone.
        try d.write("p/app/.claude/worktrees/w/.git", "gitdir: x\n")
        #expect(ProjectAssigner.assign(repo.appendingPathComponent("src").path, repos: [r]) == .repo(r))
        #expect(ProjectAssigner.assign(repo.appendingPathComponent(".claude/worktrees/w/x").path, repos: [r]) == .repo(r))
        #expect(ProjectAssigner.assign(repo.appendingPathComponent(".claude/worktrees/gone-one").path, repos: [r]) == .repo(r))
        // Walk-up steps over a .git file (submodule or outside worktree) to the enclosing repo.
        try d.write("p/app/vendor/sub/.git", "gitdir: y\n")
        #expect(ProjectAssigner.assign(repo.appendingPathComponent("vendor/sub").path, repos: [r]) == .repo(r))
        // An unknown repo reached by walk-up is a project too.
        try mkRepo(d.path("other"))
        #expect(ProjectAssigner.assign(d.path("other/x").path, repos: [r]) == .repo(WorktreeInspector.resolved(d.path("other").path)))
        // Gone, no repo above: a gone project keyed by the path.
        let gone = d.path("deleted/proj").path
        #expect(ProjectAssigner.assign(gone, repos: [r]) == .gone(gone))
        // Existing, no repo: no repo. Unknown cwd: no repo.
        try FileManager.default.createDirectory(at: d.path("plain"), withIntermediateDirectories: true)
        #expect(ProjectAssigner.assign(d.path("plain").path, repos: [r]) == .noRepo)
        #expect(ProjectAssigner.assign(nil, repos: [r]) == .noRepo)
    }

    @Test func symlinkedRepoPathIsOneProject() throws {
        let d = try TempDir()
        try mkRepo(d.path("real"))
        try FileManager.default.createSymbolicLink(at: d.path("alias"), withDestinationURL: d.path("real"))
        let r = WorktreeInspector.resolved(d.path("real").path)
        #expect(ProjectAssigner.assign(d.path("alias/sub").path, repos: [r]) == .repo(r))
    }

    @Test func reposAreFoundOneLevelDeep() throws {
        let d = try TempDir()
        try mkRepo(d.path("a"))
        try mkRepo(d.path("group/b"))
        try FileManager.default.createDirectory(at: d.path("notrepo"), withIntermediateDirectories: true)
        let found = Set(ProjectAssigner.repos(projectsDir: d.url).map { ($0 as NSString).lastPathComponent })
        #expect(found == ["a", "b"])
    }
}

@Suite struct ProjectBuilderTests {
    func input(_ repo: String) -> ProjectBuilder.Input {
        var main = TranscriptSummary(sessionId: "S1", path: "/c/projects/-app/S1.jsonl")
        main.cwd = repo; main.cwds = [repo]; main.bytes = 100; main.subagentBytes = 50; main.subagentCount = 1; main.lastTimestamp = 10
        let folder = FolderInventory(name: "-app", path: "/c/projects/-app", sessions: [
            FolderSession(id: "S1", path: "/c/projects/-app/S1.jsonl", cwd: repo, cwdState: .exists, bytes: 150, lastModified: 10),
            FolderSession(id: "S2", path: "/c/projects/-app/S2.jsonl", cwd: repo + "/.claude/worktrees/w", cwdState: .gone, bytes: 70, lastModified: 5),
        ], hasMemory: false, sizeBytes: 220)
        let goneFolder = FolderInventory(name: "-old", path: "/c/projects/-old", sessions: [
            FolderSession(id: "S3", path: "/c/projects/-old/S3.jsonl", cwd: "/gone/old", cwdState: .gone, bytes: 30, lastModified: 1),
        ], hasMemory: false, sizeBytes: 30)
        return ProjectBuilder.Input(
            summaries: [main], folders: [folder, goneFolder], worktrees: [], repos: [repo],
            branches: [repo: []], branchesFailed: [], leftovers: [
                SessionLeftover(kind: .fileHistory, sessionId: "S2", path: "/c/file-history/S2", bytes: 9, lastModified: nil),
                SessionLeftover(kind: .sessionEnv, sessionId: "S9", path: "/c/session-env/S9", bytes: 0, lastModified: nil),
            ], healthFlags: [:], assign: { p, _ in
                guard let p else { return .noRepo }
                return p.hasPrefix(repo) ? .repo(repo) : .gone(p)
            })
    }

    @Test func groupsByProject() throws {
        let inv = ProjectBuilder.build(input("/r/app"), now: 100, title: { _ in nil })
        let app = try #require(inv.projects.first { $0.id == "repo:/r/app" })
        #expect(app.sessions.map(\.id).sorted() == ["S1", "S2"])
        #expect(app.sessions.first { $0.id == "S1" }?.bytes == 150)       // the file and its folder
        #expect(app.sessions.first { $0.id == "S1" }?.inWindow == true)
        #expect(app.sessions.first { $0.id == "S2" }?.worktree == "/r/app/.claude/worktrees/w")
        #expect(app.leftovers.map(\.sessionId) == ["S2"])
        let gone = try #require(inv.projects.first { $0.kind == .gone })
        #expect(gone.folders.map(\.name) == ["-old"] && gone.name == "old")
        #expect(inv.projects.first { $0.kind == .noRepo }?.leftovers.map(\.sessionId) == ["S9"]) // orphan
    }

    @Test func unknownCwdFolderGoesToNoRepo() {
        var i = input("/r/app")
        i.folders.append(FolderInventory(name: "-x", path: "/c/projects/-x", sessions: [
            FolderSession(id: "S7", path: "/c/projects/-x/S7.jsonl", cwd: nil, cwdState: .undetermined, bytes: 1, lastModified: 1),
        ], hasMemory: false, sizeBytes: 1))
        i.folders.append(FolderInventory(name: "-vol", path: "/c/projects/-vol", sessions: [
            FolderSession(id: "S8", path: "/c/projects/-vol/S8.jsonl", cwd: "/Volumes/Off/x", cwdState: .undetermined, bytes: 1, lastModified: 1),
        ], hasMemory: false, sizeBytes: 1))
        let inv = ProjectBuilder.build(i, now: 100, title: { _ in nil })
        #expect(inv.projects.first { $0.kind == .noRepo }?.folders.map(\.name).sorted() == ["-vol", "-x"])
    }

    @Test func branchesAreOrderedMergedNoOwnUnmerged() {
        func b(_ n: String, merged: Bool, noOwn: Bool = false, def: Bool = false) -> BranchInfo {
            BranchInfo(name: n, tip: "0", upstream: nil, upstreamExists: false, merged: merged, noOwnCommits: noOwn,
                       notInDefault: merged ? nil : 1, checkedOutAt: nil, isDefaultLocal: def, lastCommitAt: nil)
        }
        var i = input("/r/app")
        i.branches = ["/r/app": [b("a-wip", merged: false), b("main", merged: true, def: true), b("b-fresh", merged: true, noOwn: true), b("c-done", merged: true)]]
        let app = ProjectBuilder.build(i, now: 100, title: { _ in nil }).projects.first { $0.id == "repo:/r/app" }!
        #expect(app.branches.map(\.name) == ["c-done", "main", "b-fresh", "a-wip"])
    }

    @Test func duplicateSessionIdIsOneRowWithBothFiles() throws {
        var i = input("/r/app")
        i.folders.append(FolderInventory(name: "-app2", path: "/c/projects/-app2", sessions: [
            FolderSession(id: "S1", path: "/c/projects/-app2/S1.jsonl", cwd: "/r/app", cwdState: .exists, bytes: 5, lastModified: 2),
        ], hasMemory: false, sizeBytes: 5))
        let app = try #require(ProjectBuilder.build(i, now: 100, title: { _ in nil }).projects.first { $0.id == "repo:/r/app" })
        #expect(app.sessions.filter { $0.id == "S1" }.count == 1)
        #expect(app.sessions.first { $0.id == "S1" }?.paths.count == 2)
        #expect(app.sessions.first { $0.id == "S1" }?.bytes == 155) // each file counted once
    }

    @Test func removableBytesRespectLiveState() throws {
        let inv = ProjectBuilder.build(input("/r/app"), now: 100, title: { _ in nil })
        let app = try #require(inv.projects.first { $0.id == "repo:/r/app" })
        let none = LiveState(sessionIds: [], unknown: false)
        #expect(app.removableBytes(none) == 150 + 70 + 9)
        #expect(app.removableBytes(LiveState(sessionIds: ["S1"], unknown: false)) == 70 + 9)
        #expect(app.removableBytes(LiveState(sessionIds: [], unknown: true)) == 0) // nothing session-bound when unknown
    }

    @Test func titleIsReadOnlyFromCustomTitleFile() throws {
        let d = try TempDir()
        try d.writeJSONL("p/S1.jsonl", [userPrompt(0)])
        try d.write("p/S1/custom-title.json", #"{"customTitle":"Fix the thing"}"#)
        #expect(ProjectBuilder.readTitle(transcriptPath: d.path("p/S1.jsonl").path) == "Fix the thing")
        #expect(ProjectBuilder.readTitle(transcriptPath: d.path("p/S2.jsonl").path) == nil)
    }
}
```

- [ ] **Step 2: Run to verify they fail** → `cannot find 'ProjectAssigner'`.

- [ ] **Step 3: Implement `Projects.swift`**

```swift
import Foundation

public enum ProjectKey: Hashable, Sendable {
    case repo(String)
    case gone(String)
    case noRepo

    public var id: String {
        switch self {
        case .repo(let p): "repo:\(p)"
        case .gone(let p): "gone:\(p)"
        case .noRepo: "norepo"
        }
    }
}

public enum ProjectAssigner {
    /// Directories with a `.git` folder among the children of `projectsDir` and one level below
    /// (the levels the worktree scan visits), resolved.
    public static func repos(projectsDir: URL) -> [String] {
        let level1 = SessionFiles.children(projectsDir.path).map(\.1).filter(SessionFiles.isDirectory)
        let level2 = level1.flatMap { SessionFiles.children($0).map(\.1).filter(SessionFiles.isDirectory) }
        return (level1 + level2).filter(hasGitFolder).map(WorktreeInspector.resolved).sorted()
    }

    static func hasGitFolder(_ dir: String) -> Bool {
        SessionFiles.isDirectory((dir as NSString).appendingPathComponent(".git"))
    }

    /// Spec "Assigning a path to a project", rules 1-4.
    public static func assign(_ path: String?, repos: [String]) -> ProjectKey {
        guard let path, !path.isEmpty else { return .noRepo }
        let p = WorktreeInspector.resolved(path)
        // 1. Inside a known repo's .claude/worktrees (existing or not).
        if let r = repos.first(where: { p.hasPrefix($0 + "/.claude/worktrees/") }) { return .repo(r) }
        // 2. Walk up the existing part to the first `.git` folder (a `.git` file is stepped over).
        var dir = p
        while !dir.isEmpty, dir != "/" {
            if FileManager.default.fileExists(atPath: dir), hasGitFolder(dir) { return .repo(dir) }
            dir = (dir as NSString).deletingLastPathComponent
        }
        // 3. Gone, with no repo above it.
        if !FileManager.default.fileExists(atPath: p) { return .gone(URL(fileURLWithPath: path).standardizedFileURL.path) }
        // 4.
        return .noRepo
    }
}

public struct ProjectSession: Sendable, Identifiable, Equatable {
    public var id: String
    /// `customTitle`, in memory only.
    public var title: String?
    public var cwd: String?
    /// Main transcript files (two when the same id is in two folders).
    public var paths: [String]
    /// Transcripts plus their `<id>/` folders.
    public var bytes: Int64
    public var subagentCount: Int?
    public var lastActivity: Double?
    /// Read by this scan (in the `--days` window).
    public var inWindow: Bool
    /// The worktree it ran in, when its cwd is inside `<repo>/.claude/worktrees/<name>`.
    public var worktree: String?
    public var flags: [HealthFlag]
}

public struct Project: Sendable, Identifiable {
    public enum Kind: Sendable { case repo, gone, noRepo }
    public var id: String
    public var kind: Kind
    public var name: String
    public var path: String?
    public var sessions: [ProjectSession] = []
    public var worktrees: [WorktreeReport] = []
    public var branches: [BranchInfo] = []
    public var branchesFailed = false
    /// For a repo: folders of its gone worktrees. For a gone project: its own folders.
    public var folders: [FolderInventory] = []
    public var leftovers: [SessionLeftover] = []

    /// What phase 2 could offer: safe worktrees, selectable branches (0 bytes), transcripts and
    /// leftovers of sessions not in use, gone folders removable as a whole (counted once with their sessions).
    public func removableBytes(_ live: LiveState) -> Int64 {
        let wt = worktrees.filter(\.safeToRemove).reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        let tr = sessions.filter { !live.inUse($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
        let lo = leftovers.filter { !live.inUse($0.sessionId) }.reduce(Int64(0)) { $0 + $1.bytes }
        // A whole folder's sessions are already in `sessions` when they belong here; add only the rest of it.
        let ids = Set(sessions.map(\.id))
        let fo = folders.filter { $0.removableWhole && !$0.sessions.contains { live.inUse($0.id) } }
            .reduce(Int64(0)) { acc, f in acc + max(0, f.sizeBytes - f.sessions.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.bytes }) }
        return wt + tr + lo + fo
    }

    public func inUseBytes(_ live: LiveState) -> Int64 {
        let wt = worktrees.filter { !$0.safeToRemove }.reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        let tr = sessions.filter { live.inUse($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
        return wt + tr
    }
}

/// Which sessions are live now. With `unknown` (the sessions folder could not be read) every
/// session counts as in use, so nothing tied to a session is offered.
public struct LiveState: Sendable, Equatable {
    public var sessionIds: Set<String>
    public var unknown: Bool
    public init(sessionIds: Set<String>, unknown: Bool) { self.sessionIds = sessionIds; self.unknown = unknown }
    public func inUse(_ sessionId: String) -> Bool { unknown || sessionIds.contains(sessionId) }
}

public struct ProjectInventory: Sendable {
    public var projects: [Project]
    public var generatedAt: Double
    public init(projects: [Project], generatedAt: Double) { self.projects = projects; self.generatedAt = generatedAt }
}

public enum ProjectBuilder {
    public struct Input {
        public var summaries: [TranscriptSummary]
        public var folders: [FolderInventory]
        public var worktrees: [WorktreeReport]
        public var repos: [String]
        /// Per repo (resolved path); a repo missing here had no branch listing.
        public var branches: [String: [BranchInfo]]
        public var branchesFailed: Set<String>
        public var leftovers: [SessionLeftover]
        public var healthFlags: [String: [HealthFlag]]
        /// `ProjectAssigner.assign` in production; injectable for tests.
        public var assign: (String?, [String]) -> ProjectKey = ProjectAssigner.assign
    }

    /// Spec: merged first, then "no own commits", then unmerged (by merge state only; the default's
    /// local branch sorts like any other).
    static func branchRank(_ b: BranchInfo) -> Int {
        if b.merged { return b.noOwnCommits ? 1 : 0 }
        return 2
    }

    public static func readTitle(transcriptPath: String) -> String? {
        let f = (transcriptPath as NSString).deletingPathExtension + "/custom-title.json"
        guard let d = FileManager.default.contents(atPath: f),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let t = o["customTitle"] as? String, !t.isEmpty else { return nil }
        return t
    }

    public static func build(_ i: Input, now: Double, title: (String) -> String? = readTitle) -> ProjectInventory {
        var projects: [ProjectKey: Project] = [:]
        func project(_ k: ProjectKey) -> Project {
            if let p = projects[k] { return p }
            switch k {
            case .repo(let p): return Project(id: k.id, kind: .repo, name: (p as NSString).lastPathComponent, path: p)
            case .gone(let p): return Project(id: k.id, kind: .gone, name: (p as NSString).lastPathComponent, path: p)
            case .noRepo: return Project(id: k.id, kind: .noRepo, name: "No repo", path: nil)
            }
        }
        func update(_ k: ProjectKey, _ f: (inout Project) -> Void) { var p = project(k); f(&p); projects[k] = p }
        for r in i.repos { update(.repo(r)) { _ in } }
        update(.noRepo) { _ in } // always present: live sessions outside any repo land here

        // Sessions: every transcript on disk, joined with this scan's summaries; one row per id.
        let byId = Dictionary(i.summaries.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        var sessions: [String: ProjectSession] = [:]
        for f in i.folders {
            for s in f.sessions {
                let sum = byId[s.id]
                var row = sessions[s.id] ?? ProjectSession(
                    id: s.id, title: nil, cwd: sum?.cwd ?? s.cwd, paths: [], bytes: 0,
                    subagentCount: sum?.subagentCount, lastActivity: sum?.lastTimestamp ?? s.lastModified,
                    inWindow: sum != nil, worktree: nil, flags: i.healthFlags[s.id] ?? [])
                row.paths.append(s.path)
                row.bytes += s.bytes // this file and its folder; a duplicate id adds its own file, not the summary again
                sessions[s.id] = row
            }
        }
        var keyOf: [String: ProjectKey] = [:]
        for var s in sessions.values {
            let k = i.assign(s.cwd, i.repos)
            if case .repo(let r) = k, let c = s.cwd.map(WorktreeInspector.resolved), c.hasPrefix(r + "/.claude/worktrees/") {
                let name = c.dropFirst((r + "/.claude/worktrees/").count).split(separator: "/").first.map(String.init) ?? ""
                s.worktree = r + "/.claude/worktrees/" + name
            }
            s.title = s.paths.lazy.compactMap(title).first
            keyOf[s.id] = k
            update(k) { $0.sessions.append(s) }
        }
        // Worktrees: by their repo; not a worktree of it → no repo.
        for w in i.worktrees {
            let k: ProjectKey = w.blockers.contains("not_a_worktree") ? .noRepo : .repo(WorktreeInspector.resolved(w.repo))
            update(k) { $0.worktrees.append(w) }
        }
        for (r, b) in i.branches { update(.repo(r)) { $0.branches = b } }
        for r in i.branchesFailed { update(.repo(r)) { $0.branchesFailed = true } }
        // Folders: by their most recent session's cwd; a repo keeps only folders of its gone worktrees.
        for f in i.folders {
            guard let newest = f.sessions.max(by: { ($0.lastModified ?? 0) < ($1.lastModified ?? 0) }) else { continue }
            // Spec rule 4: unknown cwd (nil, or undetermined such as an unmounted volume) → "No repo", never "gone".
            let k = (newest.cwd == nil || newest.cwdState == .undetermined) ? ProjectKey.noRepo : i.assign(newest.cwd, i.repos)
            switch k {
            case .gone: update(k) { $0.folders.append(f) }
            case .repo(let r):
                if newest.cwdState == .gone, newest.cwd.map(WorktreeInspector.resolved)?.hasPrefix(r + "/.claude/worktrees/") == true {
                    update(k) { $0.folders.append(f) }
                }
            case .noRepo:
                // Only unknown-cwd folders are shown under "No repo" (with an "unknown folder" tag).
                if newest.cwd == nil || newest.cwdState == .undetermined { update(k) { $0.folders.append(f) } }
            }
        }
        // Leftovers: by their session; none → no repo.
        for l in i.leftovers { update(keyOf[l.sessionId] ?? .noRepo) { $0.leftovers.append(l) } }

        let list = projects.values.map { p -> Project in
            var p = p
            p.sessions.sort { ($0.lastActivity ?? 0) > ($1.lastActivity ?? 0) }
            p.worktrees = Leftovers.ordered(p.worktrees)
            p.branches.sort { (branchRank($0), $0.name) < (branchRank($1), $1.name) }
            p.folders.sort { $0.sizeBytes > $1.sizeBytes }
            return p
        }.filter { $0.kind != .gone || !$0.sessions.isEmpty || !$0.folders.isEmpty || !$0.leftovers.isEmpty || !$0.worktrees.isEmpty }
        return ProjectInventory(projects: list.sorted { $0.name.lowercased() < $1.name.lowercased() }, generatedAt: now)
    }
}
```

- [ ] **Step 4: Run to verify they pass**, then the full suite.

- [ ] **Step 5: Commit**

```bash
git add Sources/SessionMonitorCore/Projects.swift Tests/SessionMonitorCoreTests/ProjectTests.swift
git commit -m "Projects: assign sessions, worktrees, branches, folders and leftovers to projects

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: Scanner and store produce the inventory

**Files:**
- Modify: `Sources/SessionMonitorCore/Scanner.swift`
- Modify: `Sources/MonitorUI/Store.swift`
- Test: `Tests/SessionMonitorCoreTests/ProjectScanTests.swift` (create)

**Interfaces:**
- Consumes: everything from Tasks 2-6.
- Produces:
  - `ScanOptions.includeProjects: Bool` (default false), `ScanOptions.tmpRoot: URL` (default `SessionFiles.defaultTmpRoot`)
  - `struct ScanResult { report: Report; inventory: ProjectInventory? }`, `Scanner.scan(_:) -> ScanResult`; `Scanner.run` = `scan(o).report`
  - `Store.inventory: ProjectInventory?` (`@Published`), `Store.show(_ r: Report, inventory: ProjectInventory?)`

- [ ] **Step 1: Write the failing test**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct ProjectScanTests {
    @Test func fullScanBuildsTheInventory() throws {
        let d = try TempDir()
        let repo = d.path("Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try sh(repo, "git", "init", "-q", "-b", "main")
        _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        try d.writeJSONL("claude/projects/-app/S1.jsonl", [userPrompt(Date().timeIntervalSince1970 - base, cwd: repo.path)])
        try FileManager.default.createDirectory(at: d.path("claude/sessions"), withIntermediateDirectories: true)
        var o = ScanOptions(claudeDir: d.path("claude"), projectsDir: d.path("Projects"), days: 14,
                            now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.tmpRoot = d.path("tmp")
        let res = Scanner.scan(o)
        let inv = try #require(res.inventory)
        let app = try #require(inv.projects.first { $0.name == "app" })
        #expect(app.sessions.map(\.id) == ["S1"])
        #expect(app.branches.map(\.name) == ["main"])
        #expect(Scanner.run(o).stats.transcriptsScanned == res.report.stats.transcriptsScanned)
    }

    @Test func repoReachedOnlyFromASessionCwdGetsBranches() throws {
        let d = try TempDir()
        let repo = d.path("elsewhere/lib") // not under projectsDir
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try sh(repo, "git", "init", "-q", "-b", "main")
        _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        try d.writeJSONL("claude/projects/-lib/S1.jsonl", [userPrompt(Date().timeIntervalSince1970 - base, cwd: repo.path)])
        try FileManager.default.createDirectory(at: d.path("claude/sessions"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d.path("Projects"), withIntermediateDirectories: true)
        var o = ScanOptions(claudeDir: d.path("claude"), projectsDir: d.path("Projects"), days: 14,
                            now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.tmpRoot = d.path("tmp")
        let lib = try #require(Scanner.scan(o).inventory?.projects.first { $0.name == "lib" })
        #expect(lib.branches.map(\.name) == ["main"])
    }

    @Test func noInventoryUnlessAsked() throws {
        let d = try TempDir()
        try FileManager.default.createDirectory(at: d.path("claude/projects"), withIntermediateDirectories: true)
        let o = ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 1, now: 0, includeLeftovers: false)
        #expect(Scanner.scan(o).inventory == nil)
    }
}
```

- [ ] **Step 2: Run to verify it fails** → `has no member 'includeProjects'` / `scan`.

- [ ] **Step 3: Implement in `Scanner.swift`**

Add to `ScanOptions`:

```swift
    /// Also build the Projects inventory (needs `includeLeftovers`). Full scans only.
    public var includeProjects = false
    /// Where task output lives (`/private/tmp/claude-<uid>`); tests point it elsewhere.
    public var tmpRoot: URL = SessionFiles.defaultTmpRoot
```

Add after `Report`:

```swift
public struct ScanResult: Sendable {
    public var report: Report
    public var inventory: ProjectInventory?
}
```

Rename `public static func run(_ o: ScanOptions) -> Report` to `public static func scan(_ o: ScanOptions) -> ScanResult` and add:

```swift
    public static func run(_ o: ScanOptions) -> Report { scan(o).report }
```

Declare `var worktreeLists: [String: WorktreeMembership] = [:]` before `var leftovers: Leftovers?`, set `worktreeLists = membership` inside the leftovers block (Task 2 named it `membership`). Replace the final `return Report(...)` with `let report = Report(...)` (same arguments) and then:

```swift
        var inventory: ProjectInventory?
        if o.includeProjects, let l = leftovers {
            let knownCwds = summaries.compactMapValues(\.cwd)
            let folders = TranscriptFolders.inventory(projectsRoot: projects, knownCwds: knownCwds)
            // Repos the worktree scan visits, plus any repo root a session cwd walks up to (spec: Projects).
            let found = o.projectsDir.map { ProjectAssigner.repos(projectsDir: $0) } ?? []
            var repoSet = Set(found)
            for c in Set(folders.flatMap { $0.sessions.compactMap(\.cwd) } + live.compactMap(\.cwd)) {
                if case .repo(let r) = ProjectAssigner.assign(c, repos: found) { repoSet.insert(r) }
            }
            let repos = repoSet.sorted()
            let lists = worktreeLists // a `let` copy: a mutable local cannot be captured by the concurrent closure
            let branchOut = Locked<([String: [BranchInfo]], Set<String>)>(([:], []))
            DispatchQueue.concurrentPerform(iterations: repos.count) { i in
                let r = repos[i]
                let wts: [WorktreeEntry]
                if case .entries(let e)? = lists.first(where: { WorktreeInspector.resolved($0.key) == r })?.value {
                    wts = e
                } else {
                    wts = WorktreeList.list(repo: r) ?? []
                }
                let b = BranchInspector.list(repo: r, worktrees: wts)
                branchOut.mutate { if let b { $0.0[r] = b } else { $0.1.insert(r) } }
            }
            let input = ProjectBuilder.Input(
                summaries: Array(summaries.values), folders: folders, worktrees: l.worktrees, repos: repos,
                branches: branchOut.get.0, branchesFailed: branchOut.get.1,
                leftovers: SessionFiles.list(claudeDir: o.claudeDir, tmpRoot: o.tmpRoot), healthFlags: flagsById)
            inventory = ProjectBuilder.build(input, now: o.now)
        }
        return ScanResult(report: report, inventory: inventory)
```

- [ ] **Step 4: Implement in `Store.swift`**

Add `@Published public private(set) var inventory: ProjectInventory?` after `report`. In `refreshFull` set `opts.includeProjects = true`, replace `let r = Scanner.run(opts)` with `let res = Scanner.scan(opts); let r = res.report; let inv = res.inventory`, and inside the `MainActor.run` block add `self.inventory = inv`. Add:

```swift
    /// Shows a report and inventory without scanning (snapshots).
    public func show(_ r: Report, inventory: ProjectInventory?) {
        show(r)
        self.inventory = inventory
    }
```

- [ ] **Step 5: Run to verify it passes**, then the full suite. Also time a real full scan once: `swift build -c release && time .build/release/ccsm --no-leftovers >/dev/null` is unaffected; the inventory runs only in the app (note the app's full-scan time before/after in the task report from the app log or a stopwatch on first launch).

- [ ] **Step 6: Commit**

```bash
git add Sources/SessionMonitorCore/Scanner.swift Sources/MonitorUI/Store.swift Tests/SessionMonitorCoreTests/ProjectScanTests.swift
git commit -m "Scanner.scan builds the Projects inventory on full scans; Store publishes it

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: Projects section plumbing and the row model

**Files:**
- Modify: `Sources/MonitorUI/Navigation.swift`, `Sources/MonitorUI/Summaries.swift`, `Sources/MonitorUI/Rows.swift` (`Route.resolved`)
- Modify: `Sources/SessionMonitorCore/SampleReports.swift` (add `SampleProjects`)
- Create: `Sources/MonitorUI/ProjectRows.swift`
- Test: `Tests/MonitorUITests/ProjectRowsTests.swift` (create)

**Interfaces:**
- Consumes: `ProjectInventory`, `Project`, `LiveState` (6), `Report`.
- Produces:
  - `SidebarSection.projects` (first case; title "Projects", group "Projects", image `book.closed`)
  - `enum Tone { case open, done, attention, broken, idle }`, `struct Tag { text: String; tone: Tone }`
  - `enum ProjectGroup: String, CaseIterable { live, worktrees, branches, transcripts, leftovers, goneFolders }` with `title`
  - `struct ProjectListRow { id; name; subtitle; tone; systemImage }`
  - `struct ProjectItemRow { id; group; systemImage; tone; title; tags: [Tag]; detail: String; indent: Bool; children: [ProjectItemRow]; facts: [Fact]; actions: [RowAction] }`
  - `enum ProjectRows { static let goneId = "gone"; static func live(_ r: Report?) -> LiveState; static func list(_ inv: ProjectInventory, report: Report?) -> [ProjectListRow]; static func page(_ id: String, _ inv: ProjectInventory, report: Report?, now: Double) -> [ProjectItemRow]; static func header(_ id: String, _ inv: ProjectInventory, report: Report?) -> (title: String, path: String?, summary: String)? }`
  - `SampleProjects.inventory(now:) -> ProjectInventory` (matches `SampleReports.attention` paths)

Row ids: `"<project id>|<kind>:<key>"`, e.g. `repo:/Users/me/Projects/shop|worktree:/Users/me/Projects/shop/.claude/worktrees/numbers`. A row's id is unique across the whole section.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct ProjectRowsTests {
    let now = 1_796_400_000.0

    @Test func projectsSectionComesFirst() {
        #expect(SidebarSection.allCases.first == .projects)
        #expect(SidebarSection.projects.group == "Projects")
    }

    @Test func listOrdersNeedsYouFirstThenRemovable() {
        let r = SampleReports.attention(now: now)
        let rows = ProjectRows.list(SampleProjects.inventory(now: now), report: r)
        #expect(rows.first?.tone == .attention) // the project with the waiting session
        #expect(rows.last?.id == ProjectRows.goneId) // gone projects collapse into one row at the end
    }

    @Test func pageGroupsAreInSpecOrder() {
        let inv = SampleProjects.inventory(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let groups = ProjectRows.page(id, inv, report: SampleReports.attention(now: now), now: now).map(\.group)
        var seen: [ProjectGroup] = []
        for g in groups where seen.last != g { seen.append(g) }
        #expect(seen == ProjectGroup.allCases.filter(seen.contains))
    }

    @Test func toneFollowsStatus() {
        let inv = SampleProjects.inventory(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let rows = ProjectRows.page(id, inv, report: SampleReports.attention(now: now), now: now)
        let wts = rows.filter { $0.group == .worktrees }
        #expect(wts.contains { $0.tone == .done && $0.systemImage == "arrow.triangle.merge" })   // safe
        #expect(wts.contains { $0.tone == .open && $0.systemImage == "arrow.triangle.branch" })  // live session
        #expect(rows.filter { $0.group == .branches }.contains { $0.tags.contains { $0.text == "default" } })
    }

    @Test func unknownLiveListMakesSessionRowsIdle() {
        var r = SampleReports.attention(now: now)
        r.stats.sessionsDirError = "EACCES"
        let inv = SampleProjects.inventory(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let tr = ProjectRows.page(id, inv, report: r, now: now).filter { $0.group == .transcripts }
        #expect(tr.allSatisfy { $0.tone != .done })
    }

    @Test func rowIdsAreUniqueAcrossTheSection() {
        let inv = SampleProjects.inventory(now: now)
        let r = SampleReports.attention(now: now)
        let ids = (inv.projects.map(\.id) + [ProjectRows.goneId]).flatMap { ProjectRows.page($0, inv, report: r, now: now) }
            .flatMap { [$0] + $0.children }.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func worktreeRowsFollowTheCurrentReport() {
        let inv = SampleProjects.inventory(now: now)
        let shop = inv.projects.first { $0.name == "shop" }!
        let safe = shop.worktrees.first { $0.safeToRemove }!
        var r = SampleReports.attention(now: now)
        let i = r.leftovers!.worktrees.firstIndex { $0.path == safe.path }!
        r.leftovers!.worktrees[i].blockers = ["in_use_by_session"] // what a fast scan relabel sets
        let row = ProjectRows.page(shop.id, inv, report: r, now: now).first { $0.id == "\(shop.id)|worktree:\(safe.path)" }!
        #expect(row.tone == .open)
    }

    @Test func orphanLeftoversAreGrayNoSession() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].leftovers.append(SessionLeftover(kind: .sessionEnv, sessionId: "nobody", path: "/x/nobody", bytes: 0, lastModified: nil))
        let rows = ProjectRows.page(inv.projects[i].id, inv, report: nil, now: now).flatMap(\.children)
        let orphan = rows.first { $0.id.hasSuffix("leftover:sessionEnv:nobody") }!
        #expect(orphan.tone == .idle && orphan.tags.map(\.text) == ["no session"])
    }

    @Test func liveSessionGoesByItsCwd() {
        let inv = SampleProjects.inventory(now: now)
        var s = SampleReports.attention(now: now).live[0]
        s.cwd = "/Users/me/Projects/atlas/sub"
        #expect(ProjectRows.projectId(ofLive: s, inv, resolve: { $0 }) == "repo:/Users/me/Projects/atlas")
        s.cwd = "/somewhere/else"
        #expect(ProjectRows.projectId(ofLive: s, inv, resolve: { $0 }) == "norepo")
        var r = SampleReports.attention(now: now)
        r.live = [s]
        #expect(ProjectRows.list(inv, report: r).contains { $0.id == "norepo" }) // shown although otherwise empty
    }

    @Test func manyEndedTranscriptsFold() {
        var inv = SampleProjects.inventory(now: now)
        let i = inv.projects.firstIndex { $0.name == "shop" }!
        inv.projects[i].sessions = (0..<30).map {
            ProjectSession(id: "x\($0)", title: nil, cwd: nil, paths: ["/p/x\($0).jsonl"], bytes: 10, subagentCount: 0,
                           lastActivity: now - Double($0), inWindow: true, worktree: nil, flags: [])
        }
        let tr = ProjectRows.page(inv.projects[i].id, inv, report: nil, now: now).filter { $0.group == .transcripts }
        #expect(tr.count == 21)
        #expect(tr.last?.title == "+ 10 more ended")
    }
}
```

- [ ] **Step 2: Run to verify they fail** → `has no member 'projects'`, `cannot find 'ProjectRows'`.

- [ ] **Step 3: Section plumbing**

`Navigation.swift`: `case projects, sessions, tasks, health, worktrees, folders`; title `.projects: "Projects"`; group `.projects: "Projects"`; image `.projects: "book.closed"`.

`Summaries.swift`: `text` gets `case .projects: return nil` (the toolbar summary for this section comes from `ProjectRows.header`, Task 9); `badge` gets `case .projects: return SidebarBadge(count: 0, alert: false)`; `emptyText(_:)` gets `case .projects: "No projects found"`.

`Rows.swift` `Route.resolved`: `case .projects: return self` (rows are validated by the view, which has the inventory).

- [ ] **Step 4: Sample inventory** (append to `SampleReports.swift`)

```swift
/// A fixed inventory matching `SampleReports.attention` (same made-up paths).
public enum SampleProjects {
    public static func inventory(now: Double) -> ProjectInventory {
        let shop = "/Users/me/Projects/shop", atlas = "/Users/me/Projects/atlas"
        let full = SampleReports.attention(now: now)
        let wts = full.leftovers?.worktrees ?? []
        func session(_ id: String, _ cwd: String, _ mb: Int64, _ ago: Double, title: String? = nil, wt: String? = nil) -> ProjectSession {
            ProjectSession(id: id, title: title, cwd: cwd, paths: ["/Users/me/.claude/projects/x/\(id).jsonl"],
                           bytes: mb << 20, subagentCount: 2, lastActivity: now - ago, inWindow: true, worktree: wt, flags: [])
        }
        func branch(_ n: String, merged: Bool, noOwn: Bool = false, def: Bool = false, out: String? = nil, notIn: Int? = nil,
                    upstream: Bool = false) -> BranchInfo {
            BranchInfo(name: n, tip: "0000000", upstream: upstream ? "refs/remotes/origin/\(n)" : nil, upstreamExists: upstream,
                       merged: merged, noOwnCommits: noOwn, notInDefault: notIn, checkedOutAt: out, isDefaultLocal: def,
                       lastCommitAt: now - 86_400 * 3)
        }
        let shopProject = Project(
            id: "repo:\(shop)", kind: .repo, name: "shop", path: shop,
            sessions: [session("s-audit", shop + "/.claude/worktrees/search-filters", 84, 74_000, title: "Recent sessions audit", wt: shop + "/.claude/worktrees/search-filters"),
                       session("s-docs", shop + "/.claude/worktrees/numbers", 40, 17_000, title: "Numbers formatting", wt: shop + "/.claude/worktrees/numbers"),
                       session("s-old1", shop, 212, 86_400 * 12, title: "CSV export"),
                       session("s-old2", shop, 31, 86_400 * 3)],
            worktrees: wts.filter { $0.repo == shop },
            branches: [branch("main", merged: true, def: true, out: shop), branch("old-export", merged: true),
                       branch("develop", merged: true, upstream: true), branch("fresh", merged: true, noOwn: true),
                       branch("vat-rates", merged: false, notIn: 4)],
            folders: [FolderInventory(name: "-Users-me-Projects-shop--claude-worktrees-tax-fix", path: "/Users/me/.claude/projects/-Users-me-Projects-shop--claude-worktrees-tax-fix",
                                      sessions: [FolderSession(id: "s-tax", path: "/Users/me/.claude/projects/t/s-tax.jsonl", cwd: shop + "/.claude/worktrees/tax-fix",
                                                               cwdState: .gone, bytes: 96 << 20, lastModified: now - 86_400 * 20)],
                                      hasMemory: false, sizeBytes: 96 << 20)],
            leftovers: [SessionLeftover(kind: .fileHistory, sessionId: "s-old1", path: "/Users/me/.claude/file-history/s-old1", bytes: 61 << 20, lastModified: now - 86_400 * 12),
                        SessionLeftover(kind: .taskOutput, sessionId: "s-old1", path: "/private/tmp/claude-501/x/s-old1/tasks", bytes: 1 << 20, lastModified: now - 86_400 * 12),
                        SessionLeftover(kind: .sessionEnv, sessionId: "s-old2", path: "/Users/me/.claude/session-env/s-old2", bytes: 0, lastModified: now - 86_400 * 3)])
        let atlasProject = Project(id: "repo:\(atlas)", kind: .repo, name: "atlas", path: atlas,
                                  sessions: [session("s-atlas", atlas, 120, 30, title: "Atlas")],
                                  worktrees: wts.filter { $0.repo == atlas },
                                  branches: [branch("main", merged: true, def: true, out: atlas)])
        let gone = Project(id: "gone:/Users/me/Projects/old-prototype", kind: .gone, name: "old-prototype",
                           path: "/Users/me/Projects/old-prototype",
                           sessions: [session("s-proto", "/Users/me/Projects/old-prototype", 410, 86_400 * 40)],
                           folders: [FolderInventory(name: "-Users-me-Projects-old-prototype", path: "/Users/me/.claude/projects/-Users-me-Projects-old-prototype",
                                                     sessions: [FolderSession(id: "s-proto", path: "/Users/me/.claude/projects/p/s-proto.jsonl",
                                                                              cwd: "/Users/me/Projects/old-prototype", cwdState: .gone,
                                                                              bytes: 410 << 20, lastModified: now - 86_400 * 40)],
                                                     hasMemory: true, sizeBytes: 410 << 20)])
        let noRepo = Project(id: "norepo", kind: .noRepo, name: "No repo", path: nil) // the builder always adds it
        return ProjectInventory(projects: [atlasProject, gone, shopProject, noRepo], generatedAt: now)
    }
}
```

`Project`'s memberwise init needs to be public for this; add to `Project` in `Projects.swift`:

```swift
    public init(id: String, kind: Kind, name: String, path: String?, sessions: [ProjectSession] = [],
                worktrees: [WorktreeReport] = [], branches: [BranchInfo] = [], branchesFailed: Bool = false,
                folders: [FolderInventory] = [], leftovers: [SessionLeftover] = []) {
        self.id = id; self.kind = kind; self.name = name; self.path = path; self.sessions = sessions
        self.worktrees = worktrees; self.branches = branches; self.branchesFailed = branchesFailed
        self.folders = folders; self.leftovers = leftovers
    }
```

and public memberwise inits for `ProjectSession`, `BranchInfo`, `FolderInventory`, `FolderSession`, `SessionLeftover` (each `public init(...)` assigning every stored property in declaration order) so `MonitorUI` and the sample can build them.

- [ ] **Step 5: `ProjectRows.swift`**

```swift
import Foundation
import SessionMonitorCore

/// GitHub's colour roles: open (green), done (purple), attention (amber), broken (red), idle (gray).
public enum Tone: Sendable, Equatable { case open, done, attention, broken, idle }

public struct Tag: Equatable, Hashable, Sendable {
    public var text: String
    public var tone: Tone
}

public enum ProjectGroup: String, CaseIterable, Sendable {
    case live, worktrees, branches, transcripts, leftovers, goneFolders, unknownFolders, gone
    public var title: String {
        switch self {
        case .live: "Live"
        case .worktrees: "Worktrees"
        case .branches: "Branches"
        case .transcripts: "Transcripts"
        case .leftovers: "Leftovers of ended sessions"
        case .goneFolders: "Folders of gone worktrees"
        case .unknownFolders: "Folders with unknown cwd"
        case .gone: "Gone folders"
        }
    }
}

public struct ProjectListRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var tone: Tone
    public var systemImage: String
}

public struct ProjectItemRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var group: ProjectGroup
    public var systemImage: String
    public var tone: Tone
    public var title: String
    public var tags: [Tag] = []
    public var detail: String = ""
    public var indent = false
    public var children: [ProjectItemRow] = []
    public var facts: [Fact] = []
    public var actions: [RowAction] = []
}

public enum ProjectRows {
    /// The collapsed row (and page) of all gone projects.
    public static let goneId = "gone"
    static let transcriptLimit = 20

    public static func live(_ r: Report?) -> LiveState {
        LiveState(sessionIds: Set(r?.live.map(\.sessionId) ?? []), unknown: r?.stats.sessionsDirError != nil)
    }

    static func needsYou(_ p: Project, _ r: Report?) -> Bool {
        guard let r else { return false }
        let ids = Set(p.sessions.map(\.id))
        return r.needsYou.contains { ids.contains($0.sessionId) && $0.status == "waiting" }
            || r.backgroundTasks.contains { ids.contains($0.sessionId) && $0.state == .stuck }
    }

    public static func list(_ inv: ProjectInventory, report: Report?) -> [ProjectListRow] {
        let live = live(report)
        let liveHere = Set(report?.live.map { projectId(ofLive: $0, inv) } ?? [])
        let real = inv.projects.filter { $0.kind != .gone }.map { current($0, report: report) }
            .filter { p in p.kind != .noRepo || liveHere.contains(p.id) || !p.sessions.isEmpty || !p.worktrees.isEmpty
                || !p.folders.isEmpty || !p.leftovers.isEmpty }
            .sorted { a, b in
                (needsYou(a, report) ? 0 : 1, -a.removableBytes(live), a.name.lowercased())
                    < (needsYou(b, report) ? 0 : 1, -b.removableBytes(live), b.name.lowercased())
            }
        var rows = real.map { p -> ProjectListRow in
            let waiting = report.map { r in r.needsYou.filter { n in n.status == "waiting" && p.sessions.contains { $0.id == n.sessionId } }.count } ?? 0
            let removable = p.removableBytes(live)
            var parts: [String] = []
            if waiting > 0 { parts.append("\(waiting) waiting") }
            parts.append(removable > 0 ? "\(Fmt.bytes(removable)) removable" : "nothing to clean")
            let tone: Tone = needsYou(p, report) ? .attention : removable > 0 ? .done : .idle
            return ProjectListRow(id: p.id, name: p.name, subtitle: parts.joined(separator: " · "), tone: tone,
                                  systemImage: p.kind == .noRepo ? "questionmark.folder" : "book.closed")
        }
        let gone = inv.projects.filter { $0.kind == .gone }
        if !gone.isEmpty {
            let bytes = gone.reduce(Int64(0)) { $0 + $1.removableBytes(live) }
            rows.append(ProjectListRow(id: goneId, name: "+ \(gone.count) gone folder\(gone.count == 1 ? "" : "s")",
                                       subtitle: Fmt.bytes(bytes), tone: .broken, systemImage: "book.closed"))
        }
        return rows
    }

    public static func header(_ id: String, _ inv: ProjectInventory, report: Report?) -> (title: String, path: String?, summary: String)? {
        let live = live(report)
        if id == goneId {
            let gone = inv.projects.filter { $0.kind == .gone }
            return ("Gone folders", nil, "\(gone.count) · \(Fmt.bytes(gone.reduce(0) { $0 + $1.removableBytes(live) })) removable")
        }
        guard let p0 = inv.projects.first(where: { $0.id == id }) else { return nil }
        let p = current(p0, report: report)
        return (p.name, p.path, "\(Fmt.bytes(p.removableBytes(live))) removable · \(Fmt.bytes(p.inUseBytes(live))) in use")
    }

    public static func page(_ id: String, _ inv: ProjectInventory, report: Report?, now: Double) -> [ProjectItemRow] {
        if id == goneId {
            return inv.projects.filter { $0.kind == .gone }.flatMap { p in p.folders.map { var r = folderRow($0, project: p.id, report: report, now: now); r.group = .gone; return r } }
        }
        guard let p0 = inv.projects.first(where: { $0.id == id }) else { return [] }
        let p = current(p0, report: report)
        let live = live(report)
        var rows: [ProjectItemRow] = []
        rows += liveRows(p, inv, report: report, now: now)
        rows += p.worktrees.map { worktreeRow($0, project: p.id) }
        rows += p.branches.map { branchRow($0, project: p.id, now: now) }
        rows += transcriptRows(p, live: live, now: now)
        rows += leftoverRows(p, live: live)
        if p.kind == .repo { rows += p.folders.map { folderRow($0, project: p.id, report: report, now: now) } }
        if p.kind == .noRepo { rows += p.folders.map { var r = folderRow($0, project: p.id, report: report, now: now); r.group = .unknownFolders; return r } }
        return rows
    }

    // MARK: groups

    /// The project with its worktrees replaced by the current report's (the fast scan relabels them
    /// every 10 s, so `in_use_by_session` / `live_session` show without waiting for the next full scan).
    public static func current(_ p: Project, report: Report?) -> Project {
        guard let now = report?.leftovers?.worktrees else { return p }
        var p = p
        let byPath = Dictionary(now.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        p.worktrees = p.worktrees.map { byPath[$0.path] ?? $0 }
        return p
    }

    /// Spec: a live session belongs to the project of its cwd. The cwd is resolved (project paths are
    /// realpaths), then the repo or gone project whose path is the longest prefix wins (nested repos go to
    /// the inner one, worktrees under `.claude/worktrees` to their repo); else "No repo".
    static func projectId(ofLive s: LiveSessionReport, _ inv: ProjectInventory,
                          resolve: (String) -> String = WorktreeInspector.resolved) -> String {
        guard let cwd = s.cwd else { return ProjectKey.noRepo.id }
        let c = resolve(cwd) + "/"
        let owner = inv.projects.filter { $0.kind != .noRepo }.filter { p in p.path.map { c.hasPrefix($0 + "/") } ?? false }
            .max { ($0.path?.count ?? 0) < ($1.path?.count ?? 0) }
        return owner?.id ?? ProjectKey.noRepo.id
    }

    static func liveRows(_ p: Project, _ inv: ProjectInventory, report: Report?, now: Double) -> [ProjectItemRow] {
        guard let r = report else { return [] }
        let sessions = r.live.filter { projectId(ofLive: $0, inv) == p.id }
        return sessions.map { s in
            let (tone, image): (Tone, String) = switch s.status {
            case "waiting": (.attention, "exclamationmark.bubble")
            case "busy": (.open, "circle.dotted")
            default: (.idle, "pause.circle")
            }
            var children: [ProjectItemRow] = []
            if let c = s.cwd, c.contains("/.claude/worktrees/") {
                children.append(ProjectItemRow(id: "\(p.id)|livewt:\(s.pid)", group: .live, systemImage: "arrow.triangle.branch",
                                               tone: .open, title: Fmt.path(c), indent: true))
            }
            for t in r.backgroundTasks where t.sessionId == s.sessionId {
                let tt: Tone = t.state == .stuck ? .broken : t.state == .running ? .open : .idle
                children.append(ProjectItemRow(id: "\(p.id)|task:\(s.sessionId)/\(t.id)", group: .live,
                                               systemImage: t.state == .stuck ? "xmark.circle" : "terminal", tone: tt,
                                               title: t.label.isEmpty ? t.tool : t.label,
                                               tags: [Tag(text: "\(t.state.rawValue) \(Fmt.duration(t.ageSeconds))", tone: tt)],
                                               detail: t.outputIdleSeconds.map { "output idle \(Fmt.duration($0))" } ?? "", indent: true))
            }
            let status = s.status ?? "unknown"
            return ProjectItemRow(id: "\(p.id)|live:\(s.pid)", group: .live, systemImage: image, tone: tone,
                                  title: s.name ?? String(s.sessionId.prefix(8)),
                                  tags: [Tag(text: "\(status) \(Fmt.duration(s.statusAgeSeconds))", tone: tone)],
                                  detail: Fmt.path(s.cwd), children: children,
                                  facts: facts([("Session", s.sessionId), ("Folder", s.cwd), ("Status", status)]),
                                  actions: s.cwd.map { [.reveal("Reveal in Finder", path: $0), .copy("Copy path", text: $0)] } ?? [])
        }
    }

    static func worktreeRow(_ w: WorktreeReport, project: String) -> ProjectItemRow {
        let b = Set(w.blockers)
        let inUse = !b.intersection(["live_session", "in_use_by_session", "recently_active"]).isEmpty
        let broken = !b.intersection(["head_not_on_any_branch", "git_error"]).isEmpty
        let tone: Tone = w.safeToRemove ? .done : broken ? .broken : inUse ? .open : .attention
        let image: String = w.safeToRemove ? "arrow.triangle.merge"
            : inUse ? "arrow.triangle.branch"
            : b.contains("uncommitted_changes") ? "doc.badge.ellipsis"
            : b.contains("unpushed_commits") ? "arrow.up.circle"
            : broken ? "xmark.circle" : "exclamationmark.triangle"
        var tags: [Tag] = []
        if w.safeToRemove { tags.append(Tag(text: "safe", tone: .done)) }
        if w.dirtyCount > 0 { tags.append(Tag(text: "\(w.dirtyCount) uncommitted", tone: .attention)) }
        if let a = w.ahead, a > 0 { tags.append(Tag(text: "\(a) unpushed", tone: .attention)) }
        for s in w.secretLikeIgnored.prefix(2) { tags.append(Tag(text: (s as NSString).lastPathComponent, tone: .attention)) }
        for x in ["live_session": "live session", "in_use_by_session": "in use (subagent)", "recently_active": "recently active",
                  "locked": "locked", "head_not_on_any_branch": "detached HEAD", "git_error": "git error",
                  "live_sessions_unknown": "sessions unknown", "submodules_not_checked": "submodules"]
            .sorted(by: { $0.key < $1.key }) where b.contains(x.key) {
            tags.append(Tag(text: x.value, tone: x.key == "live_session" || x.key == "in_use_by_session" || x.key == "recently_active" ? .open
                             : x.key == "head_not_on_any_branch" || x.key == "git_error" ? .broken : .attention))
        }
        let name = (w.path as NSString).lastPathComponent
        return ProjectItemRow(id: "\(project)|worktree:\(w.path)", group: .worktrees, systemImage: image, tone: tone,
                              title: name, tags: tags,
                              detail: "\(w.sizeBytes.map(Fmt.bytes) ?? "?") · \(w.ageDays)d",
                              facts: facts([("Path", w.path), ("Branch", w.branch ?? "detached"),
                                                      ("Blockers", w.blockers.isEmpty ? "none" : w.blockers.joined(separator: "\n"))]),
                              actions: [.reveal("Reveal in Finder", path: w.path), .copy("Copy path", text: w.path)])
    }

    static func branchRow(_ b: BranchInfo, project: String, now: Double) -> ProjectItemRow {
        let (tone, image, tags): (Tone, String, [Tag])
        if b.isDefaultLocal {
            (tone, image, tags) = (.idle, "arrow.triangle.branch", [Tag(text: "default", tone: .idle)])
        } else if let at = b.checkedOutAt {
            (tone, image, tags) = (.open, "arrow.triangle.branch", [Tag(text: "checked out in \((at as NSString).lastPathComponent)", tone: .open)])
        } else if b.merged && b.noOwnCommits {
            (tone, image, tags) = (.idle, "arrow.triangle.branch", [Tag(text: "no own commits", tone: .idle)])
        } else if b.merged {
            var t = [Tag(text: "merged", tone: .done)]
            if b.upstreamExists, let u = b.upstream { t.append(Tag(text: "tracks \(u.replacingOccurrences(of: "refs/remotes/", with: ""))", tone: .idle)) }
            (tone, image, tags) = (.done, "arrow.triangle.merge", t)
        } else {
            let n = b.notInDefault.map { "\($0) not in main" } ?? "not merged"
            (tone, image, tags) = (.attention, "arrow.triangle.pull", [Tag(text: n, tone: .attention)])
        }
        return ProjectItemRow(id: "\(project)|branch:\(b.name)", group: .branches, systemImage: image, tone: tone,
                              title: b.name, tags: tags,
                              detail: b.lastCommitAt.map { "\(Fmt.duration(now - $0)) ago" } ?? "",
                              facts: facts([("Branch", b.name), ("Tip", String(b.tip.prefix(10))), ("Upstream", b.upstream)]),
                              actions: [.copy("Copy name", text: b.name)])
    }

    static func transcriptRows(_ p: Project, live: LiveState, now: Double) -> [ProjectItemRow] {
        func row(_ s: ProjectSession) -> ProjectItemRow {
            let inUse = live.inUse(s.id)
            let tone: Tone = live.sessionIds.contains(s.id) ? .open : inUse ? .idle : .done
            var tags: [Tag] = []
            if live.sessionIds.contains(s.id) { tags.append(Tag(text: "live", tone: .open)) }
            else if live.unknown { tags.append(Tag(text: "sessions unknown", tone: .idle)) }
            if let n = s.subagentCount, n > 0 { tags.append(Tag(text: Fmt.plural(n, "subagent"), tone: .idle)) }
            if let w = s.worktree { tags.append(Tag(text: (w as NSString).lastPathComponent, tone: .idle)) }
            if s.cwd == nil { tags.append(Tag(text: "unknown folder", tone: .idle)) }
            for f in s.flags { tags.append(Tag(text: f.kind.replacingOccurrences(of: "_", with: " "), tone: .attention)) }
            let ended = s.lastActivity.map { "\(Fmt.duration(now - $0)) ago" } ?? "?"
            return ProjectItemRow(id: "\(p.id)|session:\(s.id)", group: .transcripts,
                                  systemImage: tone == .open ? "circle.dotted" : "checkmark.circle", tone: tone,
                                  title: s.title ?? "\(s.id.prefix(8))", tags: tags, detail: "\(Fmt.bytes(s.bytes)) · \(ended)",
                                  facts: facts([("Session", s.id), ("Folder", s.cwd), ("Files", s.paths.joined(separator: "\n"))]),
                                  actions: s.paths.first.map { [.reveal("Reveal in Finder", path: $0), .copy("Copy path", text: $0)] } ?? [])
        }
        // Live transcripts always show; only ended ones fold, past 20.
        let liveOnes = p.sessions.filter { live.sessionIds.contains($0.id) }
        let ended = p.sessions.filter { !live.sessionIds.contains($0.id) }
        guard ended.count > transcriptLimit else { return (liveOnes + ended).map(row) }
        let shown = ended.prefix(transcriptLimit), rest = ended.dropFirst(transcriptLimit)
        let bytes = rest.reduce(Int64(0)) { $0 + $1.bytes }
        return (liveOnes + shown).map(row) + [ProjectItemRow(id: "\(p.id)|session-more", group: .transcripts, systemImage: "ellipsis.circle",
                                                tone: .done, title: "+ \(rest.count) more ended", detail: Fmt.bytes(bytes),
                                                children: rest.map { var r = row($0); r.indent = true; return r })]
    }

    static func leftoverRows(_ p: Project, live: LiveState) -> [ProjectItemRow] {
        let kinds: [(SessionLeftover.Kind, String, String, String)] = [
            (.fileHistory, "File history", "clock.arrow.circlepath", "of"),
            (.taskOutput, "Task output", "terminal", "of"),
            (.sessionEnv, "Session folders", "folder", "of"),
        ]
        return kinds.compactMap { kind, title, image, _ in
            let items = p.leftovers.filter { $0.kind == kind && !live.inUse($0.sessionId) }
            guard !items.isEmpty else { return nil }
            let bytes = items.reduce(Int64(0)) { $0 + $1.bytes }
            var tags: [Tag] = []
            if kind == .fileHistory { tags.append(Tag(text: "file copies", tone: .attention)) }
            let ids = Set(p.sessions.map(\.id))
            let children = items.map { l in
                let orphan = !ids.contains(l.sessionId) // no transcript for this session anywhere
                return ProjectItemRow(id: "\(p.id)|leftover:\(kind.rawValue):\(l.sessionId)", group: .leftovers, systemImage: image,
                               tone: orphan ? .idle : .done, title: String(l.sessionId.prefix(8)),
                               tags: orphan ? [Tag(text: "no session", tone: .idle)] : [], detail: Fmt.bytes(l.bytes), indent: true,
                               facts: facts([("Path", l.path)]),
                               actions: [.reveal("Reveal in Finder", path: l.path), .copy("Copy path", text: l.path)])
            }
            return ProjectItemRow(id: "\(p.id)|leftovers:\(kind.rawValue)", group: .leftovers, systemImage: image, tone: .done,
                                  title: "\(title) of \(Fmt.plural(items.count, "session"))", tags: tags,
                                  detail: Fmt.bytes(bytes), children: children)
        }
    }

    static func folderRow(_ f: FolderInventory, project: String, report: Report?, now: Double) -> ProjectItemRow {
        let live = live(report)
        let inUse = f.sessions.contains { live.inUse($0.id) }
        let ok = f.removableWhole && !inUse
        var tags: [Tag] = [Tag(text: Fmt.plural(f.sessions.count, "session"), tone: .idle)]
        if f.hasMemory { tags.append(Tag(text: "memory, kept", tone: .attention)) }
        let existing = f.sessions.filter { $0.cwdState == .exists }.count
        if existing > 0 { tags.append(Tag(text: "\(existing) with existing folder", tone: .attention)) }
        if f.sessions.contains(where: { $0.cwd == nil || $0.cwdState == .undetermined }) { tags.append(Tag(text: "unknown folder", tone: .idle)) }
        let age = f.sessions.compactMap(\.lastModified).max().map { "\(Fmt.duration(now - $0)) ago" } ?? "?"
        return ProjectItemRow(id: "\(project)|folder:\(f.path)", group: .goneFolders, systemImage: "folder.badge.minus",
                              tone: ok ? .done : .attention, title: f.sessions.first?.cwd.map { ($0 as NSString).lastPathComponent } ?? f.name,
                              tags: tags, detail: "\(Fmt.bytes(f.sizeBytes)) · \(age)",
                              facts: facts([("Folder", f.path), ("Recorded folder", f.sessions.first?.cwd)]),
                              actions: [.reveal("Reveal in Finder", path: f.path), .copy("Copy path", text: f.path)])
    }
}
```

- [ ] **Step 5: Run to verify they pass**, then the full suite (`swift test`). Fix exhaustive-switch errors the compiler reports for `.projects` in any file not listed (add `case .projects:` mirroring the nearest sibling's "no data" branch).

- [ ] **Step 6: Commit**

```bash
git add Sources/MonitorUI Sources/SessionMonitorCore/SampleReports.swift Sources/SessionMonitorCore/Projects.swift Sources/SessionMonitorCore/Leftovers.swift Sources/SessionMonitorCore/Branches.swift Sources/SessionMonitorCore/SessionFiles.swift Tests/MonitorUITests/ProjectRowsTests.swift
git commit -m "Projects section: navigation entry, sample inventory and row model

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 9: Projects view, inspector and snapshot

**Files:**
- Create: `Sources/MonitorUI/Window/ProjectsView.swift`
- Modify: `Sources/MonitorUI/Window/MainWindow.swift`, `Sources/MonitorUI/Window/DetailView.swift`
- Modify: `Sources/CCSessionMonitor/main.swift`
- Test: `Tests/MonitorUITests/ProjectsViewTests.swift` (create)

**Interfaces:**
- Consumes: `ProjectRows`, `Store.inventory` (7, 8).
- Produces: `ProjectsView(store:selection:projectId:filter:)`; `MainWindow.init(store:actions:section:selectedId:projectId:)`; `DetailView` finds a `.projects` row by id; snapshot flag `--project <id>`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@MainActor @Suite struct ProjectsViewTests {
    let now = 1_796_400_000.0

    @Test func rowLookupFindsChildrenToo() {
        let inv = SampleProjects.inventory(now: now)
        let r = SampleReports.attention(now: now)
        let id = inv.projects.first { $0.name == "shop" }!.id
        let child = ProjectRows.page(id, inv, report: r, now: now).flatMap(\.children).first!
        #expect(ProjectRows.find(child.id, inv, report: r, now: now)?.id == child.id)
        #expect(ProjectRows.project(ofRow: child.id) == id)
    }

    @Test func snapshotRendersTheSection() {
        let store = Store()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        let png = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .projects, selectedId: nil,
                                          projectId: "repo:/Users/me/Projects/shop"), width: 1100, height: 640, chrome: true)
        #expect((png?.count ?? 0) > 10_000)
    }
}
```

- [ ] **Step 2: Run to verify they fail** → `has no member 'find'`, extra argument `projectId`.

- [ ] **Step 3: Row lookup** (append to `ProjectRows` in `ProjectRows.swift`)

```swift
    /// The project id a row id belongs to (`<project>|<row>`).
    public static func project(ofRow id: String) -> String? {
        id.split(separator: "|", maxSplits: 1).first.map(String.init)
    }

    /// A row (or a child row) by id.
    public static func find(_ id: String, _ inv: ProjectInventory, report: Report?, now: Double) -> ProjectItemRow? {
        guard let p = project(ofRow: id) else { return nil }
        for r in page(p, inv, report: report, now: now) {
            if r.id == id { return r }
            if let c = r.children.first(where: { $0.id == id }) { return c }
        }
        return nil
    }
```

- [ ] **Step 4: `ProjectsView.swift`**

```swift
import SessionMonitorCore
import SwiftUI

extension Tone {
    var color: Color {
        switch self {
        case .open: .green
        case .done: .purple
        case .attention: .orange
        case .broken: .red
        case .idle: .secondary
        }
    }
}

/// A tag as wide as its text.
struct TagView: View {
    let tag: Tag
    var body: some View {
        Text(tag.text).font(.caption2.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .foregroundStyle(tag.tone.color)
            .background(tag.tone.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }
}

struct ProjectsView: View {
    @ObservedObject var store: Store
    @Binding var selection: String?
    @Binding var projectId: String?
    let filter: String
    let now: Double
    @State private var expanded: Set<String> = []

    var body: some View {
        if let inv = store.inventory {
            let list = ProjectRows.list(inv, report: store.report)
            HStack(spacing: 0) {
                List(selection: Binding(get: { projectId ?? list.first?.id }, set: { projectId = $0; selection = nil })) {
                    ForEach(list.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: p.systemImage).foregroundStyle(p.tone.color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name).lineLimit(1)
                                Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .tag(p.id)
                    }
                }
                .frame(width: 230)
                Divider()
                page(inv, id: projectId ?? list.first?.id)
            }
        } else {
            ContentUnavailableView { Label("Scanning…", systemImage: "hourglass") }
        }
    }

    @ViewBuilder func page(_ inv: ProjectInventory, id: String?) -> some View {
        if let id, let h = ProjectRows.header(id, inv, report: store.report) {
            let rows = ProjectRows.page(id, inv, report: store.report, now: now)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(h.title).font(.title3.weight(.semibold))
                        if let p = h.path { Text(Fmt.path(p)).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        Text(h.summary).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 6)
                    ForEach(ProjectGroup.allCases, id: \.self) { g in
                        let gr = rows.filter { $0.group == g }
                        if !gr.isEmpty {
                            Text(g.title).font(.caption).foregroundStyle(.tertiary).padding(.top, 12).padding(.bottom, 2)
                            ForEach(gr) { r in
                                rowView(r)
                                if !r.children.isEmpty, r.group != .live ? expanded.contains(r.id) : true {
                                    ForEach(r.children) { rowView($0) }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        } else {
            ContentUnavailableView("No projects found", systemImage: "book.closed")
        }
    }

    func rowView(_ r: ProjectItemRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !r.children.isEmpty, r.group != .live {
                Button { if expanded.contains(r.id) { expanded.remove(r.id) } else { expanded.insert(r.id) } } label: {
                    Image(systemName: expanded.contains(r.id) ? "chevron.down" : "chevron.right").font(.caption2)
                }
                .buttonStyle(.plain)
            }
            Image(systemName: r.systemImage).foregroundStyle(r.tone.color).frame(width: 16)
            Text(r.title).lineLimit(1).layoutPriority(1)
            ForEach(r.tags, id: \.self) { TagView(tag: $0) }
            Spacer(minLength: 8)
            Text(r.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
        .padding(.vertical, 4)
        .padding(.leading, r.indent ? 24 : 0)
        .contentShape(Rectangle())
        .background(selection == r.id ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .onTapGesture { selection = r.id }
        .overlay(alignment: .bottom) { Divider().opacity(r.indent ? 0 : 1) }
    }
}
```

- [ ] **Step 5: Wire `MainWindow`**

- Add `@AppStorage("window.project") private var projectId: String?` — `@AppStorage` does not store an optional String directly; use `@AppStorage("window.project") private var storedProject = ""` and a computed `Binding<String?>`: `Binding(get: { storedProject.isEmpty ? nil : storedProject }, set: { storedProject = $0 ?? "" })`.
- `init(store:actions:section:selectedId:projectId: String? = nil)`; when `projectId` is given set `initialProject` and in `apply`/`onAppear` assign `storedProject = initialProject`.
- Sidebar groups: `ForEach(["Projects", "Now", "History", "Cleanup"], id: \.self)`.
- In `content(now:)` add before `case .sessions`: `case .projects: ProjectsView(store: store, selection: $selection, projectId: projectBinding, filter: filter, now: now)`.
- Toolbar principal text: for `.projects` show `ProjectRows.header(projectId ?? "", inv, report:)?.summary`; otherwise as today:

```swift
                Text(section == .projects
                     ? (store.inventory.flatMap { ProjectRows.header(storedProject, $0, report: store.report)?.summary } ?? "")
                     : (Summaries.text(section, store.report) ?? "")).foregroundStyle(.secondary)
```

- [ ] **Step 6: `DetailView`**

Add the case:

```swift
        case .projects:
            guard let inv = store.inventory else { return nil }
            return ProjectRows.find(id, inv, report: r, now: now)
                .map { Selected(title: $0.title, subtitle: $0.tags.map(\.text).joined(separator: " · "), facts: $0.facts, actions: $0.actions) }
```

- [ ] **Step 7: Snapshot flag** in `Sources/CCSessionMonitor/main.swift`

In the `--window` branch, replace `store.show(SampleReports.attention(now: now))` with `store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))` and pass `projectId: value("--project")` to `MainWindow(...)`. Update `snapshotUsage()` text: `--window projects|sessions|tasks|health|worktrees|folders [--project <id>] [--select <row id>] [--width <points>]`.

- [ ] **Step 8: Run tests, then look at it**

Run: `swift test --filter ProjectsViewTests` → pass; full suite → pass.
Render and inspect (read the PNG with the Read tool; check colours, tags hugging their text, groups in order, no clipped header):

```bash
swift build && .build/debug/CCSessionMonitor --snapshot /tmp/projects-shop.png --window projects --project repo:/Users/me/Projects/shop
.build/debug/CCSessionMonitor --snapshot /tmp/projects-gone.png --window projects --project gone
```

Fix anything that reads badly (e.g. if `doc.badge.ellipsis` or `arrow.up.circle` reads badly, say so in the report; no custom symbols in this task).

- [ ] **Step 9: Commit**

```bash
git add Sources/MonitorUI Sources/CCSessionMonitor/main.swift Tests/MonitorUITests/ProjectsViewTests.swift
git commit -m "Projects view: project list, grouped page, inspector and snapshot flag

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 10: Docs and live check

**Files:**
- Modify: `README.md`
- Modify: `NOTES.md` (only if reviewers leave P2s)

- [ ] **Step 1: README**
  - In "Report sections" → `leftovers.worktrees`, add the four blockers: `in_use_by_session` (a live session's or subagent's transcript records a folder inside it), `recently_active` (git's index/HEAD for it changed in the last 30 min, or could not be read), `locked`, `not_a_worktree` (not in the repo's `git worktree list`).
  - Note `live[].cwds` (every cwd the session's transcripts record).
  - In "Transcript cache": the cache keeps every recorded cwd per session; "A file from another cache version is ignored" stays, and add that version 6 rereads everything once on first launch.
  - In "Menu bar app": a paragraph on the Projects section: what a project is (git repo; worktrees and their sessions under their repo; gone folders collapsed), the groups, the colours (green in use, purple safe to remove, amber needs a look, red stuck/broken, gray idle), read-only.
  - Snapshot usage line: add `projects` and `--project <id>`.
- [ ] **Step 2: Build the app and check it live**

```bash
scripts/make-app.sh
```

Install and launch as in the repo's usual procedure (explicit PID kill after `pgrep -x CCSessionMonitor` + `ps -o args=`; `rm -rf ~/Applications/CCSessionMonitor.app && cp -R dist/CCSessionMonitor.app ~/Applications/ && open ~/Applications/CCSessionMonitor.app`; verify shasum and `CFBundleVersion`). Wait for the first full scan (cache v6 rereads everything, ~7 s plus git and folder listing), then check the Projects section on screen (see memory note "On-screen check of the menu bar app"). Record: full-scan time, project count, the largest removable project, and that no row shows a path under `/private/tmp` that is a link.
- [ ] **Step 3: Commit**

```bash
git add README.md NOTES.md
git commit -m "README: Projects section, new worktree blockers, cache v6

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
