# Projects View, Phase 2 (removal) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the user tick removable rows on a project page, review every step in a preview sheet, and move the ticked worktrees, branches, transcripts, gone folders and session leftovers to the Trash (branches: deleted with a sha-pinned `update-ref`), each re-checked right before its step.

**Architecture:** A new core `Remover` runs typed `RemovalItem`s one at a time. Before each step it takes a fresh `RecheckContext` (a live-only scan: `~/.claude/sessions` plus `kill(pid, 0)`), re-applies the listing's rules (`WorktreeInspector.inspect`, `BranchInspector.list`, `TranscriptFolders.folder(at:)`), checks the path with `RemovalGuard` (no link, inside its root), and only then calls an injected `trash` closure (`FileManager.trashItem` in the app, a fake in tests) or `Run.gitWrite` (git with hooks off). The UI side is pure: `RemovalSelection` decides which page rows are tickable and what ticking one implies, `RemovalText` writes the preview and result lines; `ProjectsView` adds checkboxes, a bottom bar and `RemovalSheet`, and `Store.remove` runs the batch off the main actor with scans paused.

**Tech Stack:** Swift 6, SwiftPM, swift-testing (`@Test`, `#expect`), SwiftUI (macOS 15), `/usr/bin/git` 2.54, `/usr/bin/du`.

**Spec:** `docs/superpowers/specs/2026-12-08-projects-view-design.md`, section "Phase 2: removal" and the artefact table ("Root it must be under", "Removable when", "Loses"). Phase 1 is on `main` (2fa8794).

**Long-plan note:** 9 tasks. Progress is tracked in `.superpowers/sdd/progress.md` under a `## Phase 2` heading (append; phase 1's lines stay). If the session ends, a fresh session resumes from that ledger and `git log`. Work on branch `feat/projects-removal` cut from `main`.

**Git facts checked on git 2.54 before writing this plan** (so steps rely on them):
- With the worktree folder moved away, `git -C <repo> worktree remove <path>` exits 0 and drops only that entry; another worktree whose folder is also missing keeps its record.
- If something reappeared at the path (a folder without `.git`), `git worktree remove` refuses (exit 128).
- `git update-ref -d refs/heads/<b> <wrong sha>` refuses (exit 1) and leaves the branch.
- `-c core.hooksPath=/dev/null` stops `.git/hooks/reference-transaction` from running on `update-ref -d`; without it the hook runs.
- `git config --remove-section branch.<b>` exits 128 when there is no such section.
- `git update-ref -d refs/heads/alias <sha>` on a symbolic ref `alias → main` deletes `main` (found in plan review; hence `isSymref` and `--no-deref`).

**Accepted residual races** (plan review, Codex): between the last check and the act there is a window of milliseconds in which another process could put a valid worktree back at the path or check the branch out. Every path is re-checked by `RemovalGuard` immediately before its move, and the worktree's absence is checked under both spellings right before `git worktree remove`; closing the window fully would need locks git does not offer. Not handled beyond that.

## Global Constraints

- HANDOFF.md, verbatim: "Read-only by default. Never delete or kill without an explicit user action and a preview." / "Kill by explicit PID only, never by pattern (`pkill -f` self-matches)." / "Worktree removal must show gitignored files that would be lost (`.env` is not counted as "work" by Claude's own cleanup)." / "Transcripts are plaintext and can contain secrets: index metadata, never copy content into the tool's own logs or database."
- Nothing starts ticked. The only control that removes anything is the preview sheet's "Move N items to Trash" button. "Select all safe" ticks safe worktrees, merged branches that do not track an existing upstream ref (with their worktree when they have one) and leftover rows; never transcripts and never gone folders.
- Files and folders only go to the Trash (`FileManager.trashItem`, injected as `trash`). Never `removeItem`, `rm`, `unlink` on user data. A volume without a Trash: the item is skipped and reported; nothing is deleted outright.
- Every path the app removes passes `RemovalGuard.refusal(...) == nil`: its root is a real directory (lstat, not a link), the item exists, is not a link and has the expected type, and its parent, resolved with `realpath`, lies inside the resolved root. Symbolic links are never followed and never removed. Paths come from the scan's listings, never from transcript text.
- Roots: worktree `<repo>/.claude/worktrees/`; transcript and gone folder `~/.claude/projects/` (a gone folder directly in it); file history `~/.claude/file-history/` (the session's folder directly in it); session folder `~/.claude/session-env/` (likewise); task output `/private/tmp/claude-<uid>/` (regular files directly in `<root>/<folder>/<session id>/tasks/` only; links there stay).
- Git runs only through `Run.gitOut` (reads) and `Run.gitWrite` (writes = `gitOut` plus `-c core.hooksPath=/dev/null`). A symbolic branch ref is never offered or deleted, and `update-ref` always gets `--no-deref`. Worktree: trash the folder first, then, only with nothing left at the path (lstat ENOENT), `git worktree remove <path>` without `--force`. Never `git worktree prune`, never `git worktree remove` on a present folder, never `git branch -d/-D`. Branch: `git update-ref -d refs/heads/<name> <tip sha>`, then `git config --local --remove-section branch.<name>` only if that section exists.
- Each item is checked again right before its step with the listing's rules (still safe, session still not in use, tip unchanged, still inside its root, still not a link). "Not in use" is re-read at that moment (a live-only scan). A changed item is skipped and reported; items run one at a time. A worktree's own branch runs only after its worktree step removed it in the same batch.
- With `stats.sessionsDirError` set (live list unknown), nothing tied to a session is selectable or removed.
- Never open file contents under `~/.claude/file-history`, `session-env` or `/private/tmp/claude-<uid>`: list names, types and sizes only.
- Session titles (`customTitle`) stay in memory only. Removal results are shown in the sheet and never written to disk or logs.
- `Report` / `ccsm --json` unchanged (schemaVersion 1, no new fields). `ccsm` gets no removal command.
- Tests never touch the real Trash, `~/.claude` or `~/Projects`: core tests pass a `FakeTrash` and temp roots; the only `Store.remove` test passes an empty item list.
- Test fixtures: a `TempDir` deletes its folder on deinit; any test that drops the `TempDir` binding keeps it alive with `defer { withExtendedLifetime(d) {} }`.
- TDD: every task shows its new tests failing before the code (a compile error counts), then passing; run the full suite (`swift test`) at the end of each task and confirm both counts went up from the baseline (236 tests / 84 suites core, 139 / 56 UI on `main` at 2fa8794).
- Commits end with exactly `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

---

## File map

| File | Task | Responsibility |
| --- | --- | --- |
| `Sources/SessionMonitorCore/Removal.swift` (create) | 1 | `RemovalItem`, `RemovalOutcome`, `RemovalResult`, `TrashedPath`, `RemovalRoots`, `RecheckContext`, `RemovalGuard`, `Trash.system` |
| `Sources/SessionMonitorCore/Leftovers.swift` (modify) | 1, 2, 3 | `Run.gitWrite`; `TranscriptFolders.folder(at:knownCwds:)`; `inspect(measure:)` |
| `Sources/SessionMonitorCore/Remover.swift` (create) | 2, 3, 4 | the steps |
| `Sources/SessionMonitorCore/IgnoredSummary.swift` (create) | 5 | a worktree's ignored files for the preview |
| `Sources/MonitorUI/RemovalSelection.swift` (create) | 6 | tickable rows, coupling, "Select all safe", bytes, items |
| `Sources/MonitorUI/RemovalText.swift` (create) | 7 | preview entries, ignored lines, result summary |
| `Sources/MonitorUI/Window/RemovalSheet.swift` (create) | 8 | the preview / progress / results sheet |
| `Sources/MonitorUI/Window/ProjectsView.swift`, `MainWindow.swift` (modify) | 8 | checkboxes, bottom bar, sheet |
| `Sources/MonitorUI/Store.swift`, `Actions.swift` (modify) | 8 | `remove`, `ignoredSummaries`, scans paused while removing |
| `Sources/CCSessionMonitor/main.swift` (modify) | 8 | `--tick all-safe`, `--sheet preview|results` snapshots |
| `README.md` (modify) | 9 | read-only statements, git row, Projects paragraph, "Not yet" |
| Tests: `Tests/SessionMonitorCoreTests/RemovalGuardTests.swift`, `RemovalSupport.swift`, `RemoverFileTests.swift`, `RemoverWorktreeTests.swift`, `RemoverBranchTests.swift`, `IgnoredSummaryTests.swift`; `Tests/MonitorUITests/RemovalSelectionTests.swift`, `RemovalTextTests.swift`, `RemovalSheetTests.swift` (create) | 1-8 | |

---

### Task 1: Removal types, path guard, git writes with hooks off

**Files:**
- Create: `Sources/SessionMonitorCore/Removal.swift`
- Modify: `Sources/SessionMonitorCore/Leftovers.swift` (`enum Run`, after `gitOut`)
- Test: `Tests/SessionMonitorCoreTests/RemovalGuardTests.swift` (create)

**Interfaces:**
- Consumes: `SessionFiles.isInside(_:root:)`, `SessionFiles.isDirectory(_:)`, `WorktreeInspector.resolved(_:)`, `LiveState`, `Report`, `Run.gitOut`.
- Produces:
  - `public enum RemovalItem: Sendable, Hashable { case worktree(path: String, repo: String); case branch(repo: String, name: String, tip: String, afterWorktree: String?); case transcript(sessionId: String, paths: [String]); case goneFolder(path: String); case leftover(kind: SessionLeftover.Kind, sessionId: String, path: String) }`
  - `public enum RemovalOutcome: Sendable, Equatable { case removed; case skipped(String); case partial(String) }`
  - `public struct TrashedPath: Sendable, Equatable { original: String; inTrash: String? }`
  - `public struct RemovalResult: Sendable, Equatable { item: RemovalItem; outcome: RemovalOutcome; trashed: [TrashedPath] }`
  - `public struct RemovalRoots: Sendable { projects, fileHistory, sessionEnv, tmpRoot: String; init(claudeDir: URL, tmpRoot: URL = SessionFiles.defaultTmpRoot) }`
  - `public struct RecheckContext: Sendable { live: LiveState; liveCwds: [String]; sessionCwds: [String]; init(live:liveCwds:sessionCwds:); init(report: Report) }`
  - `public enum RemovalGuard { enum Kind { directory, regularFile }; static func refusal(_ path: String, root: String, kind: Kind, direct: Bool = false) -> String?; static func isAbsent(_ path: String) -> Bool }`
  - `public enum Trash { static let system: @Sendable (URL) throws -> URL? }`
  - `Run.gitWrite(_ args: [String]) -> String?` (internal)

- [ ] **Step 1: Write the failing tests**

Create `Tests/SessionMonitorCoreTests/RemovalGuardTests.swift`:

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

/// Every removed path: root is real, item is no link and of the right type, parent resolves inside the root.
@Suite struct RemovalGuardTests {
    let fm = FileManager.default

    @Test func plainFolderAndFileInsideRootPass() throws {
        let d = try TempDir()
        try d.write("root/a/f.txt", "x")
        let root = d.path("root").path
        #expect(RemovalGuard.refusal(d.path("root/a").path, root: root, kind: .directory) == nil)
        #expect(RemovalGuard.refusal(d.path("root/a/f.txt").path, root: root, kind: .regularFile) == nil)
        #expect(RemovalGuard.refusal(d.path("root/a").path, root: root, kind: .directory, direct: true) == nil)
    }

    @Test func linkIsRefusedAndNotFollowed() throws {
        let d = try TempDir()
        try d.write("elsewhere/keep.txt", "x")
        try fm.createDirectory(at: d.path("root"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: d.path("root/l"), withDestinationURL: d.path("elsewhere"))
        #expect(RemovalGuard.refusal(d.path("root/l").path, root: d.path("root").path, kind: .directory) == "is a symbolic link")
        // A trailing slash would make lstat follow the link.
        #expect(RemovalGuard.refusal(d.path("root/l").path + "/", root: d.path("root").path, kind: .directory) == "is not a plain path")
    }

    @Test func pathBehindALinkedParentIsRefused() throws {
        let d = try TempDir()
        try d.write("elsewhere/x/f.txt", "x")
        try fm.createDirectory(at: d.path("root"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: d.path("root/a"), withDestinationURL: d.path("elsewhere"))
        let why = RemovalGuard.refusal(d.path("root/a/x").path, root: d.path("root").path, kind: .directory)
        #expect(why?.hasPrefix("is outside") == true)
    }

    @Test func outOfRootWrongTypeMissingAndNotDirectAreRefused() throws {
        let d = try TempDir()
        try d.write("root/a/b/f.txt", "x")
        try d.write("other/g.txt", "x")
        let root = d.path("root").path
        #expect(RemovalGuard.refusal(d.path("other").path, root: root, kind: .directory)?.hasPrefix("is outside") == true)
        #expect(RemovalGuard.refusal(d.path("root/a/b/f.txt").path, root: root, kind: .directory) == "is not a folder")
        #expect(RemovalGuard.refusal(d.path("root/nope").path, root: root, kind: .directory) == "no longer there")
        #expect(RemovalGuard.refusal(d.path("root/a/b").path, root: root, kind: .directory, direct: true)?.hasPrefix("is not directly in") == true)
    }

    @Test func rootThatIsALinkRefusesEverything() throws {
        let d = try TempDir()
        try d.write("real/a/f.txt", "x")
        try fm.createSymbolicLink(at: d.path("root"), withDestinationURL: d.path("real"))
        #expect(RemovalGuard.refusal(d.path("root/a").path, root: d.path("root").path, kind: .directory)?.hasPrefix("its root") == true)
    }

    @Test func absentMeansNothingAtAllNotEvenADanglingLink() throws {
        let d = try TempDir()
        #expect(RemovalGuard.isAbsent(d.path("none").path))
        try fm.createSymbolicLink(at: d.path("dangling"), withDestinationURL: d.path("none"))
        #expect(!RemovalGuard.isAbsent(d.path("dangling").path))
        #expect(!RemovalGuard.isAbsent(d.url.path))
    }

    @Test func recheckContextFromReport() {
        var r = SampleReports.attention(now: 1_796_400_000)
        let c = RecheckContext(report: r)
        #expect(c.live.sessionIds == Set(r.live.map(\.sessionId)) && !c.live.unknown)
        #expect(c.liveCwds == r.live.compactMap(\.cwd))
        r.stats.sessionsDirError = "unreadable"
        #expect(RecheckContext(report: r).live.unknown)
    }

    @Test func gitWriteNeverRunsTheRepoHooks() throws {
        let d = try TempDir()
        let r = d.path("r")
        try fm.createDirectory(at: r, withIntermediateDirectories: true)
        try sh(r, "git", "init", "-q", "-b", "main")
        try sh(r, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        try sh(r, "git", "branch", "m1")
        let marker = d.path("HOOKRAN").path
        try d.write("r/.git/hooks/reference-transaction", "#!/bin/sh\ntouch '\(marker)'\n")
        try sh(r, "chmod", "+x", ".git/hooks/reference-transaction")
        let sha = try sh(r, "git", "rev-parse", "m1").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(Run.gitWrite(["-C", r.path, "update-ref", "-d", "refs/heads/m1", sha]) != nil)
        #expect(!fm.fileExists(atPath: marker))
        #expect((try? sh(r, "git", "rev-parse", "--verify", "-q", "refs/heads/m1")) == nil)
        // Control: the hook is live without the override.
        _ = Run.gitOut(["-C", r.path, "branch", "m2"])
        #expect(fm.fileExists(atPath: marker))
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemovalGuardTests 2>&1 | tail -15`
Expected: compile errors (`cannot find 'RemovalGuard' in scope`, `RecheckContext`, `gitWrite`).

- [ ] **Step 3: Write the implementation**

Create `Sources/SessionMonitorCore/Removal.swift`:

```swift
import Foundation

/// One thing the user ticked. Paths come from the scan's listings, never from transcript text.
public enum RemovalItem: Sendable, Hashable {
    /// A safe worktree under `<repo>/.claude/worktrees/`.
    case worktree(path: String, repo: String)
    /// A merged local branch, pinned to the tip the preview showed. `afterWorktree`: the worktree it is checked
    /// out in; the branch step runs only when that worktree was removed earlier in the same batch.
    case branch(repo: String, name: String, tip: String, afterWorktree: String?)
    /// A session's main transcript files (two when its id is in two folders); each one's `<id>/` folder goes too.
    case transcript(sessionId: String, paths: [String])
    /// A transcript folder in which every session's cwd is known and gone.
    case goneFolder(path: String)
    case leftover(kind: SessionLeftover.Kind, sessionId: String, path: String)
}

public enum RemovalOutcome: Sendable, Equatable {
    /// Every part is in the Trash (or went there with an earlier item of the same batch).
    case removed
    /// Checked again and left alone: nothing of it was touched.
    case skipped(String)
    /// Some parts done; the text says what is left.
    case partial(String)
}

public struct TrashedPath: Sendable, Equatable {
    public var original: String
    /// Where the system put it; nil when it did not say.
    public var inTrash: String?
    public init(original: String, inTrash: String?) { self.original = original; self.inTrash = inTrash }
}

public struct RemovalResult: Sendable, Equatable {
    public var item: RemovalItem
    public var outcome: RemovalOutcome
    public var trashed: [TrashedPath]
    public init(item: RemovalItem, outcome: RemovalOutcome, trashed: [TrashedPath] = []) {
        self.item = item; self.outcome = outcome; self.trashed = trashed
    }
}

/// The root each kind must lie under.
public struct RemovalRoots: Sendable {
    public var projects: String
    public var fileHistory: String
    public var sessionEnv: String
    public var tmpRoot: String
    public init(claudeDir: URL, tmpRoot: URL = SessionFiles.defaultTmpRoot) {
        projects = claudeDir.appendingPathComponent("projects").path
        fileHistory = claudeDir.appendingPathComponent("file-history").path
        sessionEnv = claudeDir.appendingPathComponent("session-env").path
        self.tmpRoot = tmpRoot.path
    }
}

/// Who is live at the moment a step runs.
public struct RecheckContext: Sendable {
    public var live: LiveState
    public var liveCwds: [String]
    /// Every cwd the live sessions' transcripts record (main and subagents).
    public var sessionCwds: [String]
    public init(live: LiveState, liveCwds: [String], sessionCwds: [String]) {
        self.live = live; self.liveCwds = liveCwds; self.sessionCwds = sessionCwds
    }

    /// From a fresh live-only scan, which re-reads `~/.claude/sessions` and `kill(pid, 0)`.
    public init(report: Report) {
        self.init(live: LiveState(sessionIds: Set(report.live.map(\.sessionId)), unknown: report.stats.sessionsDirError != nil),
                  liveCwds: report.live.compactMap(\.cwd), sessionCwds: report.live.flatMap { $0.cwds ?? [] })
    }
}

public enum RemovalGuard {
    public enum Kind: Sendable { case directory, regularFile }

    /// nil when `path` may be removed: the root is a real directory (not a link), the item exists, is not a
    /// link and has the expected type, and its parent, resolved, lies inside the resolved root (`direct`: is
    /// the root). Otherwise why not.
    public static func refusal(_ path: String, root: String, kind: Kind, direct: Bool = false) -> String? {
        guard SessionFiles.isDirectory(root) else { return "its root \(root) is missing or a link" }
        // `lstat("x/")` follows a link named x: a path must name the item itself.
        guard !path.hasSuffix("/"), !path.isEmpty else { return "is not a plain path" }
        var st = stat()
        guard lstat(path, &st) == 0 else { return "no longer there" }
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK { return "is a symbolic link" }
        guard type == (kind == .directory ? S_IFDIR : S_IFREG) else { return kind == .directory ? "is not a folder" : "is not a file" }
        guard SessionFiles.isInside(path, root: root) else { return "is outside \(root)" }
        if direct, WorktreeInspector.resolved((path as NSString).deletingLastPathComponent) != WorktreeInspector.resolved(root) {
            return "is not directly in \(root)"
        }
        return nil
    }

    /// Nothing is at `path`, not even a dangling link.
    public static func isAbsent(_ path: String) -> Bool {
        var st = stat()
        let (rc, err) = path.withCString { c -> (Int32, Int32) in
            let r = lstat(c, &st)
            return (r, errno) // read at once
        }
        return rc != 0 && (err == ENOENT || err == ENOTDIR)
    }
}

public enum Trash {
    /// Moves to the user's Trash; throws on a volume without one (then nothing is deleted).
    public static let system: @Sendable (URL) throws -> URL? = { u in
        var out: NSURL?
        try FileManager.default.trashItem(at: u, resultingItemURL: &out)
        return out as URL?
    }
}
```

In `Sources/SessionMonitorCore/Leftovers.swift`, inside `enum Run`, right after `gitOut`:

```swift
    /// A git write (removal only): `gitOut` plus `core.hooksPath=/dev/null`, so the inspected repo's hooks
    /// (e.g. `reference-transaction` on a ref delete) never run.
    static func gitWrite(_ args: [String]) -> String? {
        gitOut(["-c", "core.hooksPath=/dev/null"] + args)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter RemovalGuardTests 2>&1 | tail -15`
Expected: `✔ Suite RemovalGuardTests passed`, 8 tests.

- [ ] **Step 5: Full suite, then commit**

Run: `swift test 2>&1 | grep -E "Test run with|error:" | tail -5` (both runs pass; core count 244).

```bash
git add Sources/SessionMonitorCore/Removal.swift Sources/SessionMonitorCore/Leftovers.swift Tests/SessionMonitorCoreTests/RemovalGuardTests.swift
git commit -m "Removal types, path guard and git writes with hooks off

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: Remover for transcripts, gone folders and session leftovers

**Files:**
- Create: `Sources/SessionMonitorCore/Remover.swift`
- Modify: `Sources/SessionMonitorCore/Leftovers.swift` (`extension TranscriptFolders`, `inventory(projectsRoot:knownCwds:)`)
- Create: `Tests/SessionMonitorCoreTests/RemovalSupport.swift`, `Tests/SessionMonitorCoreTests/RemoverFileTests.swift`

**Interfaces:**
- Consumes: Task 1 types; `TranscriptFolders.firstCwd`, `cwdState`, `treeSize`; `FolderInventory.removableWhole`; `SessionFiles.children`.
- Produces:
  - `public static func TranscriptFolders.folder(at dir: URL, knownCwds: [String: String] = [:]) -> FolderInventory` (keys are standardized transcript paths).
  - `public struct Remover { var roots: RemovalRoots; var recheck: () -> RecheckContext; var trash: (URL) throws -> URL?; var now: () -> Double; init(roots:recheck:trash:); static func ordered(_:) -> [RemovalItem]; func run(_ items: [RemovalItem], progress: (Int, Int) -> Void = { _, _ in }) -> [RemovalResult] }`
  - `Remover.Batch` (internal): `trashed: [String]` (resolved), `removedWorktrees: Set<String>`, `covers(_:)`; `Remover.Part` (internal): `path`, `root`, `kind`, `direct`; `moveAll(_ parts: [Part], _:_:)` re-runs `RemovalGuard.refusal` right before each move.
  - Internal step functions `worktree(_:repo:_:_:)` and `branch(repo:name:tip:after:_:)` are stubs here returning `.skipped("not implemented")`; Tasks 3 and 4 replace them.
  - Test support: `final class FakeTrash` (`moved: [String]`, `failing: Set<String>`, `callAsFunction(_:)`), `let idle: RecheckContext`.

- [ ] **Step 1: Write the test support and the failing tests**

Create `Tests/SessionMonitorCoreTests/RemovalSupport.swift`:

```swift
import Foundation
@testable import SessionMonitorCore

/// Stands in for the user's Trash: moves items into a folder of the test's temp dir.
final class FakeTrash: @unchecked Sendable {
    let dir: URL
    private(set) var moved: [String] = []
    /// Paths whose move throws, like a volume without a Trash.
    var failing: Set<String> = []
    init(_ d: TempDir) throws {
        dir = d.path("Trash")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    func callAsFunction(_ u: URL) throws -> URL? {
        if failing.contains(u.path) { throw CocoaError(.featureUnsupported) }
        let to = dir.appendingPathComponent(UUID().uuidString + "-" + u.lastPathComponent)
        try FileManager.default.moveItem(at: u, to: to)
        moved.append(u.path)
        return to
    }
}

/// No live session, live list readable.
let idle = RecheckContext(live: LiveState(sessionIds: [], unknown: false), liveCwds: [], sessionCwds: [])

func remover(_ d: TempDir, _ trash: FakeTrash, ctx: RecheckContext = idle, later: Double = 0) -> Remover {
    var r = Remover(roots: RemovalRoots(claudeDir: d.path("claude"), tmpRoot: d.path("tmp")), recheck: { ctx },
                    trash: { try trash($0) })
    if later > 0 { r.now = { Date().timeIntervalSince1970 + later } }
    return r
}

func exists(_ u: URL) -> Bool { !RemovalGuard.isAbsent(u.path) }
```

Create `Tests/SessionMonitorCoreTests/RemoverFileTests.swift`:

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct RemoverFileTests {
    let fm = FileManager.default

    @Test func transcriptAndItsFolderGoToTheTrashNothingElse() throws {
        let d = try TempDir()
        let t = try d.writeJSONL("claude/projects/p/S1.jsonl", [userPrompt(0, cwd: d.url.path)])
        try d.write("claude/projects/p/S1/subagents/agent-a.jsonl", "{}\n")
        let other = try d.writeJSONL("claude/projects/p/S2.jsonl", [userPrompt(0, cwd: d.url.path)])
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.transcript(sessionId: "S1", paths: [t.path])])
        #expect(r.map(\.outcome) == [.removed])
        #expect(Set(trash.moved) == [t.path, d.path("claude/projects/p/S1").path])
        #expect(r[0].trashed.map(\.original).count == 2)
        #expect(exists(other))
    }

    @Test func sessionInUseOrUnknownIsSkipped() throws {
        let d = try TempDir()
        let t = try d.writeJSONL("claude/projects/p/S1.jsonl", [userPrompt(0)])
        let trash = try FakeTrash(d)
        let live = RecheckContext(live: LiveState(sessionIds: ["S1"], unknown: false), liveCwds: [], sessionCwds: [])
        let unknown = RecheckContext(live: LiveState(sessionIds: [], unknown: true), liveCwds: [], sessionCwds: [])
        #expect(remover(d, trash, ctx: live).run([.transcript(sessionId: "S1", paths: [t.path])])[0].outcome == .skipped("is in use"))
        #expect(remover(d, trash, ctx: unknown).run([.transcript(sessionId: "S1", paths: [t.path])])[0].outcome
                == .skipped("live sessions could not be read"))
        #expect(trash.moved.isEmpty && exists(t))
    }

    @Test func goneFolderGoesFirstAndItsTranscriptCountsAsDone() throws {
        let d = try TempDir()
        let gone = d.path("was-here").path // parent exists and is searchable: gone, not undetermined
        let t = try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: gone)])
        let trash = try FakeTrash(d)
        let folder = d.path("claude/projects/f").path
        // Given transcript first: `ordered` runs the folder first.
        let r = remover(d, trash).run([.transcript(sessionId: "S1", paths: [t.path]), .goneFolder(path: folder)])
        #expect(r.map(\.item) == [.goneFolder(path: folder), .transcript(sessionId: "S1", paths: [t.path])])
        #expect(r.map(\.outcome) == [.removed, .removed])
        #expect(trash.moved == [folder])
        #expect(r[1].trashed.isEmpty)
    }

    @Test func goneFolderWithOneExistingCwdOrMemoryIsNotRemovedWhole() throws {
        let d = try TempDir()
        try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        try d.writeJSONL("claude/projects/f/S2.jsonl", [userPrompt(0, cwd: d.url.path)]) // exists
        try d.writeJSONL("claude/projects/m/S3.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        try d.write("claude/projects/m/memory/MEMORY.md", "- x\n")
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([.goneFolder(path: d.path("claude/projects/f").path),
                                       .goneFolder(path: d.path("claude/projects/m").path)])
        #expect(r.map(\.outcome) == [.skipped("not every session's folder is known and gone"), .skipped("holds a memory folder")])
        #expect(trash.moved.isEmpty)
    }

    @Test func taskOutputMovesRegularFilesOnlyLinksStay() throws {
        let d = try TempDir()
        try d.write("tmp/x/S1/tasks/b1.output", "log")
        try d.write("elsewhere/agent.jsonl", "{}\n")
        try fm.createSymbolicLink(at: d.path("tmp/x/S1/tasks/a1.output"), withDestinationURL: d.path("elsewhere/agent.jsonl"))
        let trash = try FakeTrash(d)
        let tasks = d.path("tmp/x/S1/tasks").path
        let r = remover(d, trash).run([.leftover(kind: .taskOutput, sessionId: "S1", path: tasks)])
        #expect(r[0].outcome == .removed)
        #expect(trash.moved == [d.path("tmp/x/S1/tasks/b1.output").path])
        #expect(!RemovalGuard.isAbsent(d.path("tmp/x/S1/tasks/a1.output").path) && exists(d.path("elsewhere/agent.jsonl")))
    }

    @Test func fileHistoryAndSessionFolderGoWholeLinkedOneIsRefused() throws {
        let d = try TempDir()
        try d.write("claude/file-history/S1/abc@v1", "copy")
        try fm.createDirectory(at: d.path("claude/session-env/S2"), withIntermediateDirectories: true)
        try d.write("elsewhere/keep", "x")
        try fm.createSymbolicLink(at: d.path("claude/file-history/S3"), withDestinationURL: d.path("elsewhere"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([
            .leftover(kind: .fileHistory, sessionId: "S1", path: d.path("claude/file-history/S1").path),
            .leftover(kind: .sessionEnv, sessionId: "S2", path: d.path("claude/session-env/S2").path),
            .leftover(kind: .fileHistory, sessionId: "S3", path: d.path("claude/file-history/S3").path),
        ])
        #expect(r.map(\.outcome) == [.removed, .removed, .skipped("is a symbolic link")])
        #expect(exists(d.path("elsewhere/keep")) && !RemovalGuard.isAbsent(d.path("claude/file-history/S3").path))
    }

    @Test func noTrashMeansSkippedAndNothingDeleted() throws {
        let d = try TempDir()
        let t = try d.writeJSONL("claude/projects/p/S1.jsonl", [userPrompt(0)])
        let trash = try FakeTrash(d)
        trash.failing = [t.path]
        let r = remover(d, trash).run([.transcript(sessionId: "S1", paths: [t.path])])
        guard case .skipped(let why) = r[0].outcome else { Issue.record("not skipped: \(r[0].outcome)"); return }
        #expect(why.contains("nothing deleted"))
        #expect(exists(t))
    }

    @Test func everyStepRefusesLinksAndPathsOutsideItsRoot() throws {
        let d = try TempDir()
        try d.write("elsewhere/S1.jsonl", "{}\n")
        try d.write("elsewhere/f/S2.jsonl", "{}\n")
        try d.write("elsewhere/tasks/t.output", "log")
        try FileManager.default.createDirectory(at: d.path("claude/projects/p"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d.path("tmp/x/S3"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: d.path("claude/projects/p/S1.jsonl"), withDestinationURL: d.path("elsewhere/S1.jsonl"))
        try FileManager.default.createSymbolicLink(at: d.path("claude/projects/lf"), withDestinationURL: d.path("elsewhere/f"))
        try FileManager.default.createSymbolicLink(at: d.path("tmp/x/S3/tasks"), withDestinationURL: d.path("elsewhere/tasks"))
        let trash = try FakeTrash(d)
        let r = remover(d, trash).run([
            .transcript(sessionId: "S1", paths: [d.path("claude/projects/p/S1.jsonl").path]),                 // link
            .transcript(sessionId: "S2", paths: [d.path("claude/projects/lf/S2.jsonl").path]),                // behind a linked parent
            .transcript(sessionId: "S4", paths: [d.path("elsewhere/S4.jsonl").path]),                         // outside (and missing)
            .goneFolder(path: d.path("claude/projects/lf").path),                                              // link
            .leftover(kind: .taskOutput, sessionId: "S3", path: d.path("tmp/x/S3/tasks").path),               // link
            .transcript(sessionId: "S5", paths: []),
        ])
        #expect(r.allSatisfy { if case .skipped = $0.outcome { true } else { false } })
        #expect(trash.moved.isEmpty)
        #expect(exists(d.path("elsewhere/S1.jsonl")) && exists(d.path("elsewhere/f/S2.jsonl")) && exists(d.path("elsewhere/tasks/t.output")))
    }

    @Test func folderAndLeftoverOfALiveSessionStay() throws {
        let d = try TempDir()
        try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        try d.write("claude/file-history/S1/abc@v1", "copy")
        let trash = try FakeTrash(d)
        let live = RecheckContext(live: LiveState(sessionIds: ["S1"], unknown: false), liveCwds: [], sessionCwds: [])
        let unknown = RecheckContext(live: LiveState(sessionIds: [], unknown: true), liveCwds: [], sessionCwds: [])
        let items: [RemovalItem] = [.goneFolder(path: d.path("claude/projects/f").path),
                                    .leftover(kind: .fileHistory, sessionId: "S1", path: d.path("claude/file-history/S1").path)]
        #expect(remover(d, trash, ctx: live).run(items).map(\.outcome) == [.skipped("has session S1 in use"), .skipped("is in use")])
        #expect(remover(d, trash, ctx: unknown).run(items).map(\.outcome)
                == [.skipped("live sessions could not be read"), .skipped("live sessions could not be read")])
        #expect(trash.moved.isEmpty)
    }

    @Test func folderListingMatchesInventory() throws {
        let d = try TempDir()
        try d.writeJSONL("claude/projects/f/S1.jsonl", [userPrompt(0, cwd: d.path("was-here").path)])
        let root = d.path("claude/projects")
        let inv = TranscriptFolders.inventory(projectsRoot: root, knownCwds: [:])
        #expect(inv == [TranscriptFolders.folder(at: root.appendingPathComponent("f"))])
        #expect(inv.first?.removableWhole == true)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemoverFileTests 2>&1 | tail -15`
Expected: compile errors (`cannot find 'Remover' in scope`, `folder(at:)`).

- [ ] **Step 3: Write the implementation**

In `Sources/SessionMonitorCore/Leftovers.swift`, replace the body of `extension TranscriptFolders { public static func inventory(...) }` with a loop that calls a new `folder(at:knownCwds:)` (same logic, one folder at a time):

```swift
extension TranscriptFolders {
    /// `knownCwds`: transcript path → cwd already read by this scan (a session id may have files in two folders).
    public static func inventory(projectsRoot: URL, knownCwds: [String: String]) -> [FolderInventory] {
        let known = Dictionary(knownCwds.map { (URL(fileURLWithPath: $0.key).standardizedFileURL.path, $0.value) },
                               uniquingKeysWith: { a, _ in a })
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: projectsRoot.path)) ?? []).sorted()
        return names.compactMap { name in
            let dir = projectsRoot.appendingPathComponent(name)
            var st = stat()
            guard lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
            return folder(at: dir, knownCwds: known)
        }
    }

    /// One transcript folder, each transcript's cwd from `knownCwds` (standardized path → cwd) or its first
    /// lines. Also used by the removal step to check a gone folder again.
    public static func folder(at dir: URL, knownCwds known: [String: String] = [:]) -> FolderInventory {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileAllocatedSizeKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        let sessions = files.map { f -> FolderSession in
            let id = f.deletingPathExtension().lastPathComponent
            let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileAllocatedSizeKey])
            let cwd = known[f.standardizedFileURL.path] ?? firstCwd(f)
            let sub = dir.appendingPathComponent(id)
            return FolderSession(id: id, path: f.path, cwd: cwd, cwdState: cwd.map(cwdState) ?? .undetermined,
                                 bytes: Int64(v?.fileAllocatedSize ?? 0) + treeSize(sub),
                                 lastModified: v?.contentModificationDate?.timeIntervalSince1970)
        }
        var isDir: ObjCBool = false
        let memory = fm.fileExists(atPath: dir.appendingPathComponent("memory").path, isDirectory: &isDir) && isDir.boolValue
        return FolderInventory(name: dir.lastPathComponent, path: dir.path, sessions: sessions, hasMemory: memory, sizeBytes: treeSize(dir))
    }
}
```

Create `Sources/SessionMonitorCore/Remover.swift`:

```swift
import Foundation

/// Runs removal steps one at a time. Each item is checked again right before its step with the listing's rules;
/// a changed item is skipped and nothing of it is touched. Files only go to the Trash (`trash`); nothing is
/// deleted outright.
public struct Remover {
    public var roots: RemovalRoots
    /// Called before every item: who is live now.
    public var recheck: () -> RecheckContext
    public var trash: (URL) throws -> URL?
    /// Clock for the worktree's `recently_active` check.
    public var now: () -> Double = { Date().timeIntervalSince1970 }

    public init(roots: RemovalRoots, recheck: @escaping () -> RecheckContext,
                trash: @escaping (URL) throws -> URL? = Trash.system) {
        self.roots = roots; self.recheck = recheck; self.trash = trash
    }

    /// Worktrees, then branches (a worktree's own branch after it), gone folders, transcripts (a transcript
    /// inside a gone folder is then already in the Trash), leftovers. Duplicates dropped.
    public static func ordered(_ items: [RemovalItem]) -> [RemovalItem] {
        func rank(_ i: RemovalItem) -> Int {
            switch i {
            case .worktree: 0
            case .branch: 1
            case .goneFolder: 2
            case .transcript: 3
            case .leftover: 4
            }
        }
        var seen = Set<RemovalItem>()
        return items.filter { seen.insert($0).inserted }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// `progress(done, total)` before each item.
    public func run(_ items: [RemovalItem], progress: (Int, Int) -> Void = { _, _ in }) -> [RemovalResult] {
        var batch = Batch()
        let list = Self.ordered(items)
        var out: [RemovalResult] = []
        for (n, item) in list.enumerated() {
            progress(n, list.count)
            let ctx = recheck()
            switch item {
            case let .worktree(path, repo): out.append(worktree(path, repo: repo, ctx, &batch))
            case let .branch(repo, name, tip, after): out.append(branch(repo: repo, name: name, tip: tip, after: after, &batch))
            case let .transcript(id, paths): out.append(transcript(id, paths, ctx, &batch))
            case let .goneFolder(path): out.append(goneFolder(path, ctx, &batch))
            case let .leftover(kind, id, path): out.append(leftover(kind, id, path, ctx, &batch))
            }
        }
        progress(list.count, list.count)
        return out
    }

    /// What earlier steps of this batch did.
    struct Batch {
        /// Resolved original paths now in the Trash (resolved before the move, so a listing that gave
        /// `/var/...` and one that gave `/private/var/...` still match).
        var trashed: [String] = []
        /// Resolved paths of worktrees removed (folder and git record).
        var removedWorktrees: Set<String> = []
        /// The path went to the Trash with an earlier item (itself or a folder holding it).
        func covers(_ p: String) -> Bool {
            let s = WorktreeInspector.resolved(p) // gone now: resolves its deepest existing ancestor, then appends the rest
            return trashed.contains { s == $0 || s.hasPrefix($0 + "/") }
        }
    }

    /// One path to move, with the guard it must pass again right before the move.
    struct Part {
        var path: String
        var root: String
        var kind: RemovalGuard.Kind
        var direct = false
    }

    func inUse(_ id: String, _ ctx: RecheckContext) -> String? {
        if ctx.live.unknown { return "live sessions could not be read" }
        return ctx.live.sessionIds.contains(id) ? "is in use" : nil
    }

    /// Moves parts to the Trash in order, each re-checked by `RemovalGuard` immediately before its move (the
    /// item's own checks may have taken seconds); stops at the first refusal or failure.
    func moveAll(_ parts: [Part], _ item: RemovalItem, _ batch: inout Batch) -> RemovalResult {
        var out: [TrashedPath] = []
        for part in parts {
            let name = (part.path as NSString).lastPathComponent
            var why: String?
            if let refusal = RemovalGuard.refusal(part.path, root: part.root, kind: part.kind, direct: part.direct) {
                why = "\(name) \(refusal)"
            } else {
                let resolved = WorktreeInspector.resolved(part.path)
                do {
                    let to = try trash(URL(fileURLWithPath: part.path))
                    batch.trashed.append(resolved)
                    out.append(TrashedPath(original: part.path, inTrash: to?.path))
                } catch {
                    why = "could not move \(name) to the Trash (\(error.localizedDescription)); nothing deleted"
                }
            }
            if let why {
                return RemovalResult(item: item, outcome: out.isEmpty ? .skipped(why) : .partial("moved \(out.count) of \(parts.count); " + why),
                                     trashed: out)
            }
        }
        return RemovalResult(item: item, outcome: .removed, trashed: out)
    }

    // MARK: steps

    func transcript(_ id: String, _ paths: [String], _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.transcript(sessionId: id, paths: paths)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        guard !paths.isEmpty else { return skip("has no transcript file") }
        if let why = inUse(id, ctx) { return skip(why) }
        var todo: [Part] = []
        for p in paths {
            guard (p as NSString).lastPathComponent == id + ".jsonl" else { return skip("\(p) is not \(id).jsonl") }
            let folder = (p as NSString).deletingPathExtension
            for (path, kind) in [(p, RemovalGuard.Kind.regularFile), (folder, .directory)] {
                if RemovalGuard.isAbsent(path) {
                    if batch.covers(path) || kind == .directory { continue } // trashed with its folder; or no `<id>/` folder
                    return skip("\((path as NSString).lastPathComponent) is no longer there")
                }
                if let why = RemovalGuard.refusal(path, root: roots.projects, kind: kind) {
                    return skip("\((path as NSString).lastPathComponent) \(why)")
                }
                todo.append(Part(path: path, root: roots.projects, kind: kind))
            }
        }
        return moveAll(todo, item, &batch)
    }

    func goneFolder(_ path: String, _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.goneFolder(path: path)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        if let why = RemovalGuard.refusal(path, root: roots.projects, kind: .directory, direct: true) { return skip(why) }
        // The per-file cwd check again (first lines only), and the memory rule.
        let f = TranscriptFolders.folder(at: URL(fileURLWithPath: path))
        if f.hasMemory { return skip("holds a memory folder") }
        guard f.removableWhole else { return skip("not every session's folder is known and gone") }
        if ctx.live.unknown { return skip("live sessions could not be read") }
        if let s = f.sessions.first(where: { ctx.live.sessionIds.contains($0.id) }) { return skip("has session \(s.id.prefix(8)) in use") }
        return moveAll([Part(path: path, root: roots.projects, kind: .directory, direct: true)], item, &batch)
    }

    func leftover(_ kind: SessionLeftover.Kind, _ id: String, _ path: String, _ ctx: RecheckContext,
                  _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.leftover(kind: kind, sessionId: id, path: path)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        if let why = inUse(id, ctx) { return skip(why) }
        switch kind {
        case .fileHistory, .sessionEnv:
            guard (path as NSString).lastPathComponent == id else { return skip("is not session \(id.prefix(8))'s folder") }
            let root = kind == .fileHistory ? roots.fileHistory : roots.sessionEnv
            if let why = RemovalGuard.refusal(path, root: root, kind: .directory, direct: true) { return skip(why) }
            return moveAll([Part(path: path, root: root, kind: .directory, direct: true)], item, &batch)
        case .taskOutput:
            // `<tmpRoot>/<folder>/<session id>/tasks/`: its regular files only; links (to subagent transcripts) stay.
            let sessionDir = (path as NSString).deletingLastPathComponent
            guard (path as NSString).lastPathComponent == "tasks", (sessionDir as NSString).lastPathComponent == id
            else { return skip("is not session \(id.prefix(8))'s tasks folder") }
            if let why = RemovalGuard.refusal(path, root: roots.tmpRoot, kind: .directory) { return skip(why) }
            let files = SessionFiles.children(path).map(\.1)
                .filter { RemovalGuard.refusal($0, root: roots.tmpRoot, kind: .regularFile) == nil }
            return moveAll(files.map { Part(path: $0, root: roots.tmpRoot, kind: .regularFile) }, item, &batch)
        }
    }

    /// Task 3.
    func worktree(_ path: String, repo: String, _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        RemovalResult(item: .worktree(path: path, repo: repo), outcome: .skipped("not implemented"))
    }

    /// Task 4.
    func branch(repo: String, name: String, tip: String, after: String?, _ batch: inout Batch) -> RemovalResult {
        RemovalResult(item: .branch(repo: repo, name: name, tip: tip, afterWorktree: after), outcome: .skipped("not implemented"))
    }
}
```

`SessionFiles.children` is internal (`static func children`); `Remover` is in the same module, so no change is needed.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter "RemoverFileTests|FolderInventoryTests" 2>&1 | tail -15`
Expected: both suites pass (10 new tests; existing `FolderInventoryTests` unchanged and green).

- [ ] **Step 5: Mutation check, full suite, commit**

Mutation: in `transcript`, change `if batch.covers(path) || kind == .directory { continue }` to `if kind == .directory { continue }`; `goneFolderGoesFirstAndItsTranscriptCountsAsDone` must fail; restore. Then `swift test 2>&1 | grep -E "Test run with|error:" | tail -5`.

```bash
git add Sources/SessionMonitorCore/Remover.swift Sources/SessionMonitorCore/Leftovers.swift Tests/SessionMonitorCoreTests/RemovalSupport.swift Tests/SessionMonitorCoreTests/RemoverFileTests.swift
git commit -m "Remover: transcripts, gone folders and session leftovers to the Trash

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: Worktree step (Trash, then `git worktree remove`)

**Files:**
- Modify: `Sources/SessionMonitorCore/Remover.swift` (`worktree`)
- Modify: `Sources/SessionMonitorCore/Leftovers.swift` (`WorktreeInspector.inspect`: `measure` parameter)
- Create: `Tests/SessionMonitorCoreTests/RemoverWorktreeTests.swift`

**Interfaces:**
- Consumes: `WorktreeList.list(repo:)`, `WorktreeInspector.inspect(...)`, `RemovalGuard`, `Run.gitWrite`, `Remover.Batch.removedWorktrees`, test support from Task 2.
- Produces: `WorktreeInspector.inspect(..., activeWindow: Double? = nil, measure: Bool = true)` (`measure: false` skips `du`, `sizeBytes` nil); `Remover.worktree` real; on success the worktree's resolved path is in `batch.removedWorktrees` (Task 4 relies on it).

- [ ] **Step 1: Write the failing tests**

Create `Tests/SessionMonitorCoreTests/RemoverWorktreeTests.swift`:

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

/// A repo with worktrees `a` and `b` under `.claude/worktrees`.
private func repo() throws -> (TempDir, URL) {
    let d = try TempDir()
    let r = d.path("r")
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    try sh(r, "git", "init", "-q", "-b", "main")
    try sh(r, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
    try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/a", "-b", "a")
    try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/b", "-b", "b")
    return (d, r)
}

private func listed(_ r: URL) -> [String] {
    (WorktreeList.list(repo: r.path) ?? []).map { ($0.path as NSString).lastPathComponent }
}

/// Fresh admin files count as recently active: these tests run the clock two hours ahead.
private let later = 7200.0

@Suite struct RemoverWorktreeTests {
    @Test func safeWorktreeGoesToTrashThenItsRecordOnly() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        // Another worktree whose folder is missing (unmounted volume, say) must keep its record.
        try FileManager.default.moveItem(at: r.appendingPathComponent(".claude/worktrees/b"), to: d.path("b-away"))
        let trash = try FakeTrash(d)
        let a = r.appendingPathComponent(".claude/worktrees/a").path
        let res = remover(d, trash, later: later).run([.worktree(path: a, repo: r.path)])
        #expect(res[0].outcome == .removed)
        #expect(trash.moved == [a])
        #expect(listed(r).contains("b") && !listed(r).contains("a"))
    }

    @Test func dirtyOrInUseWorktreeIsSkippedUntouched() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let trash = try FakeTrash(d)
        let a = r.appendingPathComponent(".claude/worktrees/a")
        try "new".write(to: a.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let b = r.appendingPathComponent(".claude/worktrees/b").path
        let subagent = RecheckContext(live: LiveState(sessionIds: ["S1"], unknown: false), liveCwds: [], sessionCwds: [b + "/x"])
        let unknown = RecheckContext(live: LiveState(sessionIds: [], unknown: true), liveCwds: [], sessionCwds: [])
        let r1 = remover(d, trash, later: later).run([.worktree(path: a.path, repo: r.path)])
        let r2 = remover(d, trash, ctx: subagent, later: later).run([.worktree(path: b, repo: r.path)])
        let r3 = remover(d, trash, ctx: unknown, later: later).run([.worktree(path: b, repo: r.path)])
        for (res, blocker) in [(r1, "uncommitted_changes"), (r2, "in_use_by_session"), (r3, "live_sessions_unknown")] {
            guard case .skipped(let why) = res[0].outcome else { Issue.record("not skipped"); continue }
            #expect(why.contains(blocker))
        }
        #expect(trash.moved.isEmpty && listed(r).contains("a") && listed(r).contains("b"))
    }

    @Test func recentlyActiveWorktreeIsSkipped() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let trash = try FakeTrash(d)
        let res = remover(d, trash).run([.worktree(path: r.appendingPathComponent(".claude/worktrees/a").path, repo: r.path)])
        guard case .skipped(let why) = res[0].outcome else { Issue.record("not skipped"); return }
        #expect(why.contains("recently_active"))
    }

    @Test func somethingBackAtThePathKeepsTheRecord() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let fake = try FakeTrash(d)
        let a = r.appendingPathComponent(".claude/worktrees/a")
        var rm = remover(d, fake, later: later)
        rm.trash = { u in
            let to = try fake(u)
            // The clean worktree is back at its path at once (restored from the Trash, say): git would accept
            // it and delete it outright, so the step must not call git.
            try FileManager.default.copyItem(at: to!, to: u)
            return to
        }
        let res = rm.run([.worktree(path: a.path, repo: r.path)])
        guard case .partial(let why) = res[0].outcome else { Issue.record("not partial: \(res[0].outcome)"); return }
        #expect(why.contains("something is at its path again"))
        #expect(listed(r).contains("a"))
        #expect(FileManager.default.fileExists(atPath: a.appendingPathComponent(".git").path)) // git did not delete it
    }

    @Test func worktreeHoldingAnotherWorktreeIsSkipped() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/a/.claude/worktrees/x", "-b", "x")
        let trash = try FakeTrash(d)
        let res = remover(d, trash, later: later).run([.worktree(path: r.appendingPathComponent(".claude/worktrees/a").path, repo: r.path)])
        #expect(res[0].outcome == .skipped("holds another worktree, x"))
        #expect(trash.moved.isEmpty)
    }

    @Test func linkedOrForeignWorktreeIsRefused() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let trash = try FakeTrash(d)
        let l = r.appendingPathComponent(".claude/worktrees/l")
        try FileManager.default.createSymbolicLink(at: l, withDestinationURL: r.appendingPathComponent(".claude/worktrees/a"))
        let clone = r.appendingPathComponent(".claude/worktrees/c")
        try sh(d.url, "git", "clone", "-q", r.path, clone.path) // a clone is not a worktree of r
        let res = remover(d, trash, later: later).run([.worktree(path: l.path, repo: r.path), .worktree(path: clone.path, repo: r.path)])
        #expect(res[0].outcome == .skipped("is a symbolic link"))
        #expect(res[1].outcome == .skipped("not a worktree of \(r.path)"))
        #expect(trash.moved.isEmpty)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemoverWorktreeTests 2>&1 | tail -15`
Expected: FAIL: outcomes are `.skipped("not implemented")` (`recentlyActiveWorktreeIsSkipped` and the dirty test fail on the reason text; the success test fails on `.removed`).

- [ ] **Step 3: Write the implementation**

In `WorktreeInspector.inspect`, add the parameter `measure: Bool = true` after `activeWindow` and use it for the size:

```swift
    public static func inspect(_ dir: URL, liveCwds: [String], liveUnknown: Bool = false, now: Double,
                               sessionCwds: [String] = [], membership: WorktreeMembership = .unchecked,
                               activeWindow: Double? = nil, measure: Bool = true) -> WorktreeReport {
```

and in the returned `WorktreeReport(...)`, `sizeBytes: measure ? diskUsage(path) : nil`.

In `Remover.swift`, replace the `worktree` stub:

```swift
    func worktree(_ path: String, repo: String, _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.worktree(path: path, repo: repo)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        let root = (repo as NSString).appendingPathComponent(".claude/worktrees")
        if let why = RemovalGuard.refusal(path, root: root, kind: .directory) { return skip(why) }
        // The listing's rules again: fresh membership and live state, admin-file activity; no size needed.
        guard let entries = WorktreeList.list(repo: repo) else { return skip("git worktree list failed") }
        let real = WorktreeInspector.resolved(path)
        guard let entry = entries.first(where: { WorktreeInspector.resolved($0.path) == real }) else {
            return skip("not a worktree of \(repo)")
        }
        // A worktree registered inside this one (an ignored `.claude/` of its own) was never inspected.
        if let nested = entries.first(where: { WorktreeInspector.resolved($0.path).hasPrefix(real + "/") }) {
            return skip("holds another worktree, \((nested.path as NSString).lastPathComponent)")
        }
        let r = WorktreeInspector.inspect(URL(fileURLWithPath: path), liveCwds: ctx.liveCwds, liveUnknown: ctx.live.unknown,
                                          now: now(), sessionCwds: ctx.sessionCwds, membership: .entries(entries),
                                          activeWindow: 1800, measure: false)
        guard r.safeToRemove else { return skip("no longer safe: " + r.blockers.joined(separator: ", ")) }
        let moved = moveAll([Part(path: path, root: root, kind: .directory)], item, &batch)
        guard moved.outcome == .removed else { return moved }
        // Only with nothing at the path (in either spelling): `git worktree remove` on a present folder would
        // delete it outright.
        guard RemovalGuard.isAbsent(path), RemovalGuard.isAbsent(entry.path) else {
            return RemovalResult(item: item, outcome: .partial("folder moved to the Trash, but something is at its path again; git still lists the worktree"),
                                 trashed: moved.trashed)
        }
        guard Run.gitWrite(["-C", repo, "worktree", "remove", entry.path]) != nil else {
            return RemovalResult(item: item, outcome: .partial("folder moved to the Trash; git still lists the worktree"), trashed: moved.trashed)
        }
        batch.removedWorktrees.insert(real)
        return moved
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter "RemoverWorktreeTests|WorktreeMembershipTests|WorktreeTests" 2>&1 | tail -15`
Expected: all pass (6 new tests).

- [ ] **Step 5: Mutation check, full suite, commit**

Mutation: delete the `guard RemovalGuard.isAbsent(path), RemovalGuard.isAbsent(entry.path) else { ... }` block; `somethingBackAtThePathKeepsTheRecord` must fail (git now accepts the restored clean worktree and deletes it: the folder is gone and the outcome is `.removed`); restore. Full suite as in Task 1.

```bash
git add Sources/SessionMonitorCore/Remover.swift Sources/SessionMonitorCore/Leftovers.swift Tests/SessionMonitorCoreTests/RemoverWorktreeTests.swift
git commit -m "Remover: worktree to the Trash, then its git record

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Branch step (sha-pinned `update-ref -d`, config section)

**Files:**
- Modify: `Sources/SessionMonitorCore/Remover.swift` (`branch`; new `BranchConfig`)
- Modify: `Sources/SessionMonitorCore/Branches.swift` (`BranchInfo.isSymref`, `BranchInspector.list` format)
- Create: `Tests/SessionMonitorCoreTests/RemoverBranchTests.swift`

**Interfaces:**
- Consumes: `BranchInspector.list(repo:worktrees:)`, `BranchInfo.selectable/tip/checkedOutAt`, `WorktreeList.list`, `Run.gitWrite`, `batch.removedWorktrees` (Task 3).
- Produces: `Remover.branch` real; `enum BranchConfig { static func hasSection(repo: String, branch: String) -> Bool }` (internal); `BranchInfo.isSymref: Bool` (init parameter `isSymref: Bool = false`, last), and `selectable` is false for a symbolic ref. Why: `git update-ref -d refs/heads/alias <sha>` on `alias → main` deletes `main` (checked on git 2.54; all three plan reviewers or their reproductions agree).

- [ ] **Step 1: Write the failing tests**

Create `Tests/SessionMonitorCoreTests/RemoverBranchTests.swift`:

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

private func commit(_ dir: URL, _ msg: String) throws {
    try sh(dir, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", msg)
}

/// main; `done` merged with its own commit and upstream settings; `fresh` never moved; `wb` checked out in
/// worktree `w`, with its own commit, fast-forwarded into main.
private func repo() throws -> (TempDir, URL) {
    let d = try TempDir()
    let r = d.path("r")
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    try sh(r, "git", "init", "-q", "-b", "main")
    try commit(r, "i")
    try sh(r, "git", "checkout", "-q", "-b", "done"); try commit(r, "d"); try sh(r, "git", "checkout", "-q", "main")
    try sh(r, "git", "merge", "-q", "--ff-only", "done")
    try sh(r, "git", "config", "branch.done.remote", "origin")
    try sh(r, "git", "config", "branch.done.merge", "refs/heads/done")
    try sh(r, "git", "config", "branch.done.x.remote", "origin") // another branch's section: stays
    try sh(r, "git", "branch", "fresh")
    try sh(r, "git", "worktree", "add", "-q", ".claude/worktrees/w", "-b", "wb")
    try commit(r.appendingPathComponent(".claude/worktrees/w"), "own")
    try sh(r, "git", "merge", "-q", "--ff-only", "wb")
    return (d, r)
}

private func tip(_ r: URL, _ b: String) throws -> String {
    try sh(r, "git", "rev-parse", b).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func hasRef(_ r: URL, _ b: String) -> Bool { (try? sh(r, "git", "rev-parse", "--verify", "-q", "refs/heads/" + b)) != nil }

@Suite struct RemoverBranchTests {
    @Test func mergedBranchAndItsSettingsGo() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let res = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "done", tip: try tip(r, "done"), afterWorktree: nil)])
        #expect(res[0].outcome == .removed)
        #expect(!hasRef(r, "done"))
        #expect((try? sh(r, "git", "config", "--get", "branch.done.remote")) == nil)
        #expect((try? sh(r, "git", "config", "--get", "branch.done.x.remote")) != nil)
    }

    @Test func movedTipIsNotDeleted() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let old = try tip(r, "done")
        try sh(r, "git", "update-ref", "refs/heads/done", try tip(r, "main")) // moved, still merged
        let res = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "done", tip: old, afterWorktree: nil)])
        #expect(res[0].outcome == .skipped("moved since the preview"))
        #expect(hasRef(r, "done"))
    }

    @Test func checkedOutNoOwnCommitsAndDefaultAreSkipped() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let res = remover(d, try FakeTrash(d)).run([
            .branch(repo: r.path, name: "wb", tip: try tip(r, "wb"), afterWorktree: nil),
            .branch(repo: r.path, name: "fresh", tip: try tip(r, "fresh"), afterWorktree: nil),
            .branch(repo: r.path, name: "main", tip: try tip(r, "main"), afterWorktree: nil),
        ])
        #expect(res.map(\.outcome) == [.skipped("checked out in w"), .skipped("has no own commits"), .skipped("checked out in r")])
        #expect(hasRef(r, "wb") && hasRef(r, "fresh") && hasRef(r, "main"))
    }

    @Test func worktreesOwnBranchGoesOnlyAfterItsWorktree() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let w = r.appendingPathComponent(".claude/worktrees/w")
        let items: [RemovalItem] = [.branch(repo: r.path, name: "wb", tip: try tip(r, "wb"), afterWorktree: w.path),
                                    .worktree(path: w.path, repo: r.path)]
        // Dirty worktree: it stays, so its branch stays.
        try "x".write(to: w.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let blocked = remover(d, try FakeTrash(d), later: 7200).run(items)
        #expect(blocked[1].outcome == .skipped("its worktree w was not removed"))
        #expect(hasRef(r, "wb"))
        try FileManager.default.removeItem(at: w.appendingPathComponent("new.txt")) // test fixture only
        let res = remover(d, try FakeTrash(d), later: 7200).run(items)
        #expect(res.map(\.outcome) == [.removed, .removed])
        #expect(!hasRef(r, "wb"))
    }

    @Test func hooksNeverRun() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        let marker = d.path("HOOKRAN").path
        try d.write("r/.git/hooks/reference-transaction", "#!/bin/sh\ntouch '\(marker)'\n")
        try sh(r, "chmod", "+x", ".git/hooks/reference-transaction")
        _ = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "done", tip: try tip(r, "done"), afterWorktree: nil)])
        #expect(!hasRef(r, "done"))
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func symbolicBranchIsNeverOfferedOrDeleted() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        try sh(r, "git", "symbolic-ref", "refs/heads/alias", "refs/heads/main")
        let alias = try #require(BranchInspector.list(repo: r.path, worktrees: WorktreeList.list(repo: r.path) ?? [])?.first { $0.name == "alias" })
        #expect(alias.isSymref && !alias.selectable)
        let res = remover(d, try FakeTrash(d)).run([.branch(repo: r.path, name: "alias", tip: try tip(r, "main"), afterWorktree: nil)])
        #expect(res[0].outcome == .skipped("is a symbolic ref"))
        #expect(hasRef(r, "main") && hasRef(r, "alias"))
    }

    @Test func configSectionMatchesTheWholeName() throws {
        let (d, r) = try repo()
        defer { withExtendedLifetime(d) {} }
        #expect(BranchConfig.hasSection(repo: r.path, branch: "done"))
        try sh(r, "git", "config", "--remove-section", "branch.done")
        #expect(!BranchConfig.hasSection(repo: r.path, branch: "done")) // `branch.done.x.remote` is another branch's
        #expect(BranchConfig.hasSection(repo: r.path, branch: "done.x"))
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemoverBranchTests 2>&1 | tail -15`
Expected: compile error `cannot find 'BranchConfig' in scope`.

- [ ] **Step 3: Write the implementation**

In `Remover.swift`, replace the `branch` stub:

```swift
    func branch(repo: String, name: String, tip: String, after: String?, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.branch(repo: repo, name: name, tip: tip, afterWorktree: after)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        if let w = after, !batch.removedWorktrees.contains(WorktreeInspector.resolved(w)) {
            return skip("its worktree \((w as NSString).lastPathComponent) was not removed")
        }
        // The listing's rules, read again now.
        guard let wts = WorktreeList.list(repo: repo), let all = BranchInspector.list(repo: repo, worktrees: wts) else {
            return skip("git could not list the branches")
        }
        guard let b = all.first(where: { $0.name == name }) else { return skip("no longer exists") }
        if b.isSymref { return skip("is a symbolic ref") }
        guard b.tip == tip else { return skip("moved since the preview") }
        if let at = b.checkedOutAt { return skip("checked out in \((at as NSString).lastPathComponent)") }
        guard b.selectable else {
            return skip(!b.merged ? "is no longer merged" : b.isDefaultLocal ? "is the default branch" : "has no own commits")
        }
        // The sha pins the tip: a branch that moved since the check is not deleted.
        // `--no-deref`: never follow a symbolic ref to another branch (refused above; belt and braces).
        guard Run.gitWrite(["-C", repo, "update-ref", "--no-deref", "-d", "refs/heads/" + name, tip]) != nil else {
            return skip("git refused to delete it")
        }
        if BranchConfig.hasSection(repo: repo, branch: name),
           Run.gitWrite(["-C", repo, "config", "--local", "--remove-section", "branch." + name]) == nil {
            return RemovalResult(item: item, outcome: .partial("branch deleted; its branch.\(name) settings stay in the repo config"))
        }
        return RemovalResult(item: item, outcome: .removed)
    }
```

In `Sources/SessionMonitorCore/Branches.swift`:
- add `public var isSymref: Bool` to `BranchInfo`, an init parameter `isSymref: Bool = false` (last; existing callers unchanged), and `&& !isSymref` in `selectable`;
- in `BranchInspector.list`, use the format `"%(refname)%00%(objectname)%00%(upstream)%00%(committerdate:unix)%00%(symref)"`, require `f.count == 5`, and pass `isSymref: !f[4].isEmpty`.

At the end of `Remover.swift`:

```swift
enum BranchConfig {
    /// The repo's own config has a `branch.<name>` section: a key `branch.<name>.<variable>` (the name may
    /// contain dots, a variable never does).
    static func hasSection(repo: String, branch name: String) -> Bool {
        let out = Run.gitOut(["-C", repo, "config", "--local", "--null", "--list"]) ?? ""
        let prefix = "branch.\(name)."
        return out.split(separator: "\0").contains { e in
            let key = e.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return key.hasPrefix(prefix) && !key.dropFirst(prefix.count).contains(".")
        }
    }
}
```

`main` is the default's local counterpart and is checked out in the main checkout; the `checkedOutAt` check comes first, so its reason is "checked out in r", as the test expects.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter "RemoverBranchTests|BranchTests" 2>&1 | tail -15`
Expected: all pass (7 new tests).

- [ ] **Step 5: Mutation check, full suite, commit**

Mutation 0: remove the `if b.isSymref` line and `--no-deref` and set `selectable` back; `symbolicBranchIsNeverOfferedOrDeleted` must fail (and `main` is gone in its fixture); restore. Mutation 1: drop `tip` from the `update-ref` arguments and remove the `b.tip == tip` guard; `movedTipIsNotDeleted` must fail; restore. Mutation 2: replace `Run.gitWrite` with `Run.gitOut` in the `update-ref` call; `hooksNeverRun` must fail; restore. Full suite.

```bash
git add Sources/SessionMonitorCore/Remover.swift Sources/SessionMonitorCore/Branches.swift Tests/SessionMonitorCoreTests/RemoverBranchTests.swift
git commit -m "Remover: merged branch by sha-pinned update-ref, then its config section

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: Ignored files of a worktree, for the preview

**Files:**
- Create: `Sources/SessionMonitorCore/IgnoredSummary.swift`
- Create: `Tests/SessionMonitorCoreTests/IgnoredSummaryTests.swift`

**Interfaces:**
- Consumes: `Run.gitOut`, `Run.out`.
- Produces: `public struct IgnoredSummary: Sendable, Equatable { struct Entry { path: String; bytes: Int64?; init(path:bytes:) }; top: [Entry]; restCount: Int; restBytes: Int64; failed: Bool; init(top:restCount:restBytes:failed:); static func of(worktree: String, limit: Int = 10) -> IgnoredSummary; static func summarize(_ entries: [Entry], limit: Int) -> IgnoredSummary }`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct IgnoredSummaryTests {
    @Test func ignoredFoldersAreOneLineLargestFirst() throws {
        let d = try TempDir()
        let r = d.path("r")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        try sh(r, "git", "init", "-q", "-b", "main")
        try d.write("r/.gitignore", "build/\n*.log\n.env\n")
        try d.write("r/build/a.bin", String(repeating: "x", count: 200_000))
        try d.write("r/build/sub/b.bin", "x")
        try d.write("r/run.log", "x")
        try d.write("r/.env", "K=v")
        let s = IgnoredSummary.of(worktree: r.path)
        #expect(!s.failed)
        #expect(s.top.first?.path == "build/")
        #expect(Set(s.top.map(\.path)) == ["build/", "run.log", ".env"])
        #expect((s.top.first?.bytes ?? 0) >= 200_000)
        let one = IgnoredSummary.of(worktree: r.path, limit: 1)
        #expect(one.top.map(\.path) == ["build/"] && one.restCount == 2 && one.restBytes > 0)
    }

    @Test func notARepoIsAFailureNotEmpty() throws {
        let d = try TempDir()
        #expect(IgnoredSummary.of(worktree: d.url.path).failed)
    }

    @Test func unknownSizesSortLast() {
        let s = IgnoredSummary.summarize([.init(path: "a", bytes: nil), .init(path: "b", bytes: 5), .init(path: "c", bytes: 9)], limit: 2)
        #expect(s.top.map(\.path) == ["c", "b"] && s.restCount == 1 && s.restBytes == 0)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter IgnoredSummaryTests 2>&1 | tail -15`
Expected: compile error `cannot find 'IgnoredSummary' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Sources/SessionMonitorCore/IgnoredSummary.swift`:

```swift
import Foundation

/// A worktree's gitignored files, which go to the Trash with it (HANDOFF: the preview must show them). An
/// ignored folder is one entry. Names and sizes only; nothing is opened.
public struct IgnoredSummary: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var path: String
        /// nil when `du` gave no size for it.
        public var bytes: Int64?
        public init(path: String, bytes: Int64?) { self.path = path; self.bytes = bytes }
    }
    /// The largest entries, largest first.
    public var top: [Entry]
    public var restCount: Int
    public var restBytes: Int64
    /// The listing failed: the preview says ignored files are unknown.
    public var failed: Bool

    public init(top: [Entry], restCount: Int, restBytes: Int64, failed: Bool) {
        self.top = top; self.restCount = restCount; self.restBytes = restBytes; self.failed = failed
    }

    public static func of(worktree: String, limit: Int = 10) -> IgnoredSummary {
        guard let out = Run.gitOut(["-C", worktree, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"]) else {
            return IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: true)
        }
        let paths = out.split(separator: "\0").map(String.init)
        var sizes: [String: Int64] = [:]
        var start = 0
        while start < paths.count {
            let batch = Array(paths[start..<min(start + 200, paths.count)])
            start += 200
            // `du` prints each argument as given; it does not follow links.
            let o = Run.out("/usr/bin/du", ["-sk", "--"] + batch, cwd: URL(fileURLWithPath: worktree), timeout: 300,
                            acceptFailure: true) ?? ""
            for line in o.split(separator: "\n") {
                guard let tab = line.firstIndex(of: "\t"), let kb = Int64(line[..<tab]) else { continue }
                sizes[String(line[line.index(after: tab)...])] = kb * 1024
            }
        }
        return summarize(paths.map { Entry(path: $0, bytes: sizes[$0]) }, limit: limit)
    }

    public static func summarize(_ entries: [Entry], limit: Int) -> IgnoredSummary {
        let sorted = entries.enumerated().sorted { (-($0.element.bytes ?? -1), $0.offset) < (-($1.element.bytes ?? -1), $1.offset) }
            .map(\.element)
        let rest = sorted.dropFirst(limit)
        return IgnoredSummary(top: Array(sorted.prefix(limit)), restCount: rest.count,
                              restBytes: rest.reduce(0) { $0 + ($1.bytes ?? 0) }, failed: false)
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter IgnoredSummaryTests 2>&1 | tail -15`
Expected: 3 tests pass.

- [ ] **Step 5: Full suite, commit**

```bash
git add Sources/SessionMonitorCore/IgnoredSummary.swift Tests/SessionMonitorCoreTests/IgnoredSummaryTests.swift
git commit -m "Ignored files of a worktree for the removal preview

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: Which rows can be ticked (MonitorUI)

**Files:**
- Create: `Sources/MonitorUI/RemovalSelection.swift`
- Modify: `Sources/MonitorUI/ProjectRows.swift` (gone page: `inFolders`), `Tests/MonitorUITests/ProjectRowsTests.swift` (two existing tests)
- Create: `Tests/MonitorUITests/RemovalSelectionTests.swift`

**Interfaces:**
- Consumes: `ProjectRows.live(_:)`, `ProjectRows.current(_:report:)`, `ProjectRows.goneId`; row id formats from `ProjectRows` (`"<project>|worktree:<path>"`, `"<project>|branch:<name>"`, `"<project>|session:<id>"`, `"<project>|leftover:<kind>:<path>"`, `"<project>|folder:<path>"`); `RemovalItem`, `Remover.ordered` (Tasks 1-2).
- Produces:
  - `ProjectRows.coveredByFolders(_ p: Project) -> Set<String>` (internal; the gone page now lists sessions of non-removable folders as transcript rows)
  - `public struct Removable: Equatable, Sendable { item: RemovalItem; bytes: Int64; requires: [String]; safe: Bool; paths: [String]; covered: [String: Int64] }`
  - `public enum RemovalSelection { static func removables(_ id: String, _ inv: ProjectInventory, report: Report?, resolve: (String) -> String = { $0 }) -> [String: Removable]; static func toggle(_ rowId: String, in: Set<String>, _ rem: [String: Removable]) -> Set<String>; static func toggleGroup(_ childIds: [String], in: Set<String>, _ rem: [String: Removable]) -> Set<String>; static func allSafe(_ rem: [String: Removable]) -> Set<String>; static func bytes(_ sel: Set<String>, _ rem: [String: Removable]) -> Int64; static func count(_ sel: Set<String>, _ rem: [String: Removable]) -> Int; static func items(_ sel: Set<String>, _ rem: [String: Removable]) -> [RemovalItem] }`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RemovalSelectionTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    func wt(_ path: String, repo: String, safe: Bool) -> WorktreeReport {
        WorktreeReport(path: path, repo: repo, branch: nil, headOnBranch: true, dirtyCount: safe ? 0 : 1, upstream: nil, ahead: nil,
                       ignoredCount: 0, secretLikeIgnored: [], sizeBytes: 100, ageDays: 1, liveSession: false,
                       blockers: safe ? [] : ["uncommitted_changes"])
    }

    func br(_ n: String, out: String? = nil, upstream: Bool = false, noOwn: Bool = false) -> BranchInfo {
        BranchInfo(name: n, tip: "abc\(n)", upstream: upstream ? "refs/remotes/origin/\(n)" : nil, upstreamExists: upstream,
                   merged: true, noOwnCommits: noOwn, notInDefault: nil, checkedOutAt: out, isDefaultLocal: false, lastCommitAt: nil)
    }

    /// Repo /r: safe worktree a (branch wa), blocked worktree b (branch wb), merged branches m and t (tracks),
    /// a gone-worktree folder f holding session S1 (also a transcript row), session S2.
    func custom() -> ProjectInventory {
        let a = "/r/.claude/worktrees/a", b = "/r/.claude/worktrees/b"
        let s1 = ProjectSession(id: "S1", title: nil, cwd: a, paths: ["/c/projects/f/S1.jsonl"], bytes: 10, subagentCount: nil,
                                lastActivity: 1, inWindow: true, worktree: nil, flags: [])
        var s2 = s1; s2.id = "S2"; s2.paths = ["/c/projects/g/S2.jsonl"]; s2.bytes = 7
        let f = FolderInventory(name: "f", path: "/c/projects/f",
                                sessions: [FolderSession(id: "S1", path: "/c/projects/f/S1.jsonl", cwd: "/r/.claude/worktrees/gone",
                                                         cwdState: .gone, bytes: 10, lastModified: 1)],
                                hasMemory: false, sizeBytes: 15)
        let p = Project(id: "repo:/r", kind: .repo, name: "r", path: "/r", sessions: [s1, s2],
                        worktrees: [wt(a, repo: "/r", safe: true), wt(b, repo: "/r", safe: false)],
                        branches: [br("wa", out: a), br("wb", out: b), br("m"), br("t", upstream: true), br("n", noOwn: true)],
                        folders: [f], defaultName: "main")
        return ProjectInventory(projects: [p], generatedAt: now)
    }

    @Test func sampleShopOffersOnlyWhatIsSafeAndNotInUse() {
        let inv = SampleProjects.inventory(now: now), r = SampleReports.attention(now: now)
        let rem = RemovalSelection.removables(shop, inv, report: r)
        let p = ProjectRows.current(inv.projects.first { $0.id == shop }!, report: r)
        for w in p.worktrees { #expect((rem["\(shop)|worktree:\(w.path)"] != nil) == w.safeToRemove) }
        #expect(rem["\(shop)|branch:old-export"]?.safe == true)
        #expect(rem["\(shop)|branch:develop"]?.safe == false) // tracks an existing upstream
        for b in ["main", "fresh", "vat-rates"] { #expect(rem["\(shop)|branch:\(b)"] == nil) }
        let live = Set(r.live.map(\.sessionId))
        for s in p.sessions { #expect((rem["\(shop)|session:\(s.id)"] != nil) == !live.contains(s.id)) }
        #expect(rem.keys.filter { $0.contains("|leftover:") }.count == 3)
        #expect(rem["\(shop)|folder:/Users/me/.claude/projects/-Users-me-Projects-shop--claude-worktrees-tax-fix"] != nil)
    }

    @Test func goneMemoryFolderIsNeverOffered() {
        let inv = SampleProjects.inventory(now: now)
        #expect(RemovalSelection.removables(ProjectRows.goneId, inv, report: SampleReports.attention(now: now))
            .keys.allSatisfy { !$0.contains("|folder:") })
    }

    @Test func unknownLiveListOffersNothingTiedToASession() {
        var r = SampleReports.attention(now: now)
        r.stats.sessionsDirError = "unreadable"
        let rem = RemovalSelection.removables(shop, SampleProjects.inventory(now: now), report: r)
        #expect(rem.keys.allSatisfy { !$0.contains("|session:") && !$0.contains("|leftover:") && !$0.contains("|folder:") })
        #expect(rem["\(shop)|branch:old-export"] != nil)
    }

    @Test func worktreesOwnBranchComesWithItsWorktreeOnly() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        let wa = "repo:/r|branch:wa", a = "repo:/r|worktree:/r/.claude/worktrees/a"
        #expect(rem["repo:/r|branch:wb"] == nil) // its worktree is blocked
        #expect(rem[wa]?.requires == [a])
        #expect(rem[wa]?.item == .branch(repo: "/r", name: "wa", tip: "abcwa", afterWorktree: "/r/.claude/worktrees/a"))
        let ticked = RemovalSelection.toggle(wa, in: [], rem)
        #expect(ticked == [wa, a])
        #expect(RemovalSelection.toggle(a, in: ticked, rem).isEmpty) // unticking the worktree unticks its branch
        #expect(RemovalSelection.toggle(wa, in: ticked, rem) == [a]) // the worktree may go alone
    }

    @Test func folderTicksItsTranscriptsAndCountsFilesOnce() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        let f = "repo:/r|folder:/c/projects/f", s1 = "repo:/r|session:S1"
        let sel = RemovalSelection.toggle(f, in: [], rem)
        #expect(sel == [f, s1])
        #expect(RemovalSelection.bytes(sel, rem) == 15)
        #expect(RemovalSelection.count(sel, rem) == 1)
        #expect(RemovalSelection.toggle(s1, in: sel, rem).isEmpty) // unticking a transcript unticks its folder
        #expect(RemovalSelection.items(sel, rem) == [.goneFolder(path: "/c/projects/f"), .transcript(sessionId: "S1", paths: ["/c/projects/f/S1.jsonl"])])
    }

    @Test func sessionWithOneFileInATickedFolderIsCountedOnce() {
        var inv = custom()
        inv.projects[0].sessions[0].paths.append("/c/projects/h/S1.jsonl")
        inv.projects[0].sessions[0].bytes = 10 + 4 // its file in f (10) and one elsewhere (4)
        let rem = RemovalSelection.removables("repo:/r", inv, report: nil)
        let sel = RemovalSelection.toggle("repo:/r|folder:/c/projects/f", in: [], rem)
        #expect(RemovalSelection.bytes(sel, rem) == 15 + 4)
        #expect(RemovalSelection.count(sel, rem) == 2) // the folder, and the transcript's other file
    }

    @Test func symbolicBranchHasNoCheckbox() {
        var inv = custom()
        inv.projects[0].branches.append(BranchInfo(name: "alias", tip: "abc", upstream: nil, upstreamExists: false, merged: true,
                                                   noOwnCommits: false, notInDefault: nil, checkedOutAt: nil, isDefaultLocal: false,
                                                   lastCommitAt: nil, isSymref: true))
        #expect(RemovalSelection.removables("repo:/r", inv, report: nil)["repo:/r|branch:alias"] == nil)
    }

    @Test func goneProjectsMemoryFolderTranscriptsAreRowsOfTheirOwn() {
        let inv = SampleProjects.inventory(now: now), r = SampleReports.attention(now: now)
        let id = "gone:/Users/me/Projects/old-prototype|session:s-proto"
        #expect(ProjectRows.page(ProjectRows.goneId, inv, report: r, now: now).contains { $0.id == id })
        #expect(RemovalSelection.removables(ProjectRows.goneId, inv, report: r)[id] != nil)
    }

    @Test func selectAllSafeSkipsTranscriptsFoldersAndTrackedBranches() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        #expect(RemovalSelection.allSafe(rem) == ["repo:/r|worktree:/r/.claude/worktrees/a", "repo:/r|branch:wa", "repo:/r|branch:m"])
    }

    @Test func groupTicksAllThenNone() {
        let rem = RemovalSelection.removables(shop, SampleProjects.inventory(now: now), report: SampleReports.attention(now: now))
        let kids = rem.keys.filter { $0.contains("|leftover:") }.sorted()
        let on = RemovalSelection.toggleGroup(kids + ["not-tickable"], in: [], rem)
        #expect(on == Set(kids))
        #expect(RemovalSelection.toggleGroup(kids, in: on, rem).isEmpty)
    }

    @Test func itemsRunWorktreesBeforeBranches() {
        let rem = RemovalSelection.removables("repo:/r", custom(), report: nil)
        let items = RemovalSelection.items(RemovalSelection.allSafe(rem), rem)
        #expect(items.first == .worktree(path: "/r/.claude/worktrees/a", repo: "/r"))
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemovalSelectionTests 2>&1 | tail -15`
Expected: compile error `cannot find 'RemovalSelection' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Sources/MonitorUI/RemovalSelection.swift`:

```swift
import Foundation
import SessionMonitorCore

/// A page row that can be ticked, and what removing it means.
public struct Removable: Equatable, Sendable {
    public var item: RemovalItem
    public var bytes: Int64
    /// Rows ticked along with this one: a branch's worktree, a gone folder's transcript rows. Unticking any
    /// of them unticks this one.
    public var requires: [String] = []
    /// Ticked by "Select all safe".
    public var safe: Bool
    /// What it moves, to count each file once (a transcript inside a ticked folder).
    public var paths: [String] = []
    /// A gone folder's transcripts: file path → bytes (the file and its `<id>/` folder), so a session with one
    /// file in the folder and one elsewhere is counted once.
    public var covered: [String: Int64] = [:]
}

/// Spec "Selection and preview". Row ids are `ProjectRows`' ids.
public enum RemovalSelection {
    public static func removables(_ id: String, _ inv: ProjectInventory, report: Report?,
                                  resolve: (String) -> String = { $0 }) -> [String: Removable] {
        let live = ProjectRows.live(report)
        let projects: [Project] = id == ProjectRows.goneId
            ? inv.projects.filter { $0.kind == .gone }
            : inv.projects.filter { $0.id == id }.map { ProjectRows.current($0, report: report) }
        var out: [String: Removable] = [:]
        for p in projects {
            // The transcript rows the page shows (the gone page lists only sessions no removable folder covers).
            let inFolders = ProjectRows.coveredByFolders(p)
            let shown = p.kind == .gone ? p.sessions.filter { !inFolders.contains($0.id) } : p.sessions
            let safeWts = p.worktrees.filter(\.safeToRemove)
            for w in safeWts {
                out["\(p.id)|worktree:\(w.path)"] = Removable(item: .worktree(path: w.path, repo: w.repo), bytes: w.sizeBytes ?? 0,
                                                              safe: true, paths: [w.path])
            }
            if p.kind == .repo, let repo = p.path {
                for b in p.branches where b.merged && !b.noOwnCommits && !b.isDefaultLocal && !b.isSymref {
                    var after: String?, requires: [String] = []
                    if let at = b.checkedOutAt {
                        // Checked out: only with its worktree, and only when that worktree is safe.
                        guard let w = safeWts.first(where: { resolve($0.path) == resolve(at) }) else { continue }
                        after = w.path
                        requires = ["\(p.id)|worktree:\(w.path)"]
                    }
                    out["\(p.id)|branch:\(b.name)"] = Removable(item: .branch(repo: repo, name: b.name, tip: b.tip, afterWorktree: after),
                                                                bytes: 0, requires: requires, safe: !b.upstreamExists)
                }
            }
            for s in shown where !live.inUse(s.id) {
                out["\(p.id)|session:\(s.id)"] = Removable(item: .transcript(sessionId: s.id, paths: s.paths), bytes: s.bytes,
                                                           safe: false, paths: s.paths)
            }
            for l in p.leftovers where !live.inUse(l.sessionId) {
                out["\(p.id)|leftover:\(l.kind.rawValue):\(l.path)"] = Removable(
                    item: .leftover(kind: l.kind, sessionId: l.sessionId, path: l.path), bytes: l.bytes, safe: true, paths: [l.path])
            }
            if p.kind != .noRepo {
                let shownIds = Set(shown.map(\.id))
                for f in p.folders where f.removableWhole && !f.sessions.contains(where: { live.inUse($0.id) }) {
                    out["\(p.id)|folder:\(f.path)"] = Removable(
                        item: .goneFolder(path: f.path), bytes: f.sizeBytes,
                        requires: f.sessions.filter { shownIds.contains($0.id) }.map { "\(p.id)|session:\($0.id)" },
                        safe: false, paths: [f.path],
                        covered: Dictionary(f.sessions.map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a }))
                }
            }
        }
        return out
    }

    public static func toggle(_ rowId: String, in sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        guard rem[rowId] != nil else { return sel }
        return sel.contains(rowId) ? untick([rowId], sel, rem) : tick([rowId], sel, rem)
    }

    /// A group row (leftover summary, "+ N more"): ticks all its tickable children, or unticks them all when
    /// every one is ticked.
    public static func toggleGroup(_ childIds: [String], in sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        let ids = childIds.filter { rem[$0] != nil }
        guard !ids.isEmpty else { return sel }
        return ids.allSatisfy(sel.contains) ? untick(ids, sel, rem) : tick(ids, sel, rem)
    }

    public static func allSafe(_ rem: [String: Removable]) -> Set<String> {
        tick(rem.filter(\.value.safe).map(\.key), [], rem)
    }

    static func tick(_ ids: [String], _ sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        var s = sel
        for id in ids {
            guard let r = rem[id] else { continue }
            s.insert(id)
            for q in r.requires where rem[q] != nil { s.insert(q) }
        }
        return s
    }

    static func untick(_ ids: [String], _ sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        var s = sel.subtracting(ids)
        // Whatever needs an unticked row goes too (requires are one level deep).
        for (id, r) in rem where s.contains(id) && r.requires.contains(where: { rem[$0] != nil && !s.contains($0) }) {
            s.remove(id)
        }
        return s
    }

    /// Each file once: a transcript's files inside a ticked folder are counted with the folder.
    public static func bytes(_ sel: Set<String>, _ rem: [String: Removable]) -> Int64 {
        let chosen = sel.compactMap { rem[$0] }
        let covered = chosen.reduce(into: [String: Int64]()) { $0.merge($1.covered) { a, _ in a } }
        return chosen.reduce(Int64(0)) { acc, r in
            guard case .transcript = r.item else { return acc + r.bytes }
            return acc + max(0, r.bytes - r.paths.reduce(Int64(0)) { $0 + (covered[$1] ?? 0) })
        }
    }

    /// How many items the user will see removed: a transcript whose files all go with a ticked folder is part
    /// of that folder, not one more item.
    public static func count(_ sel: Set<String>, _ rem: [String: Removable]) -> Int {
        let chosen = sel.compactMap { rem[$0] }
        let covered = Set(chosen.flatMap(\.covered.keys))
        return chosen.filter { r in
            guard case .transcript = r.item else { return true }
            return r.paths.isEmpty || !r.paths.allSatisfy(covered.contains)
        }.count
    }

    public static func items(_ sel: Set<String>, _ rem: [String: Removable]) -> [RemovalItem] {
        Remover.ordered(sel.sorted().compactMap { rem[$0]?.item })
    }
}
```

In `Sources/MonitorUI/ProjectRows.swift`, add

```swift
    /// Sessions a gone project's removable folder rows stand for. A folder that cannot go whole (memory, a
    /// session with an existing or unknown folder) does not cover its sessions: they get transcript rows, so
    /// they can still be removed one by one (spec "Auto-memory").
    static func coveredByFolders(_ p: Project) -> Set<String> {
        Set(p.folders.filter(\.removableWhole).flatMap { $0.sessions.map(\.id) })
    }
```

and in `page(_:...)`'s gone branch replace `let inFolders = Set(p.folders.flatMap { $0.sessions.map(\.id) })` with `let inFolders = coveredByFolders(p)`.

This changes two existing tests in `Tests/MonitorUITests/ProjectRowsTests.swift`, both in the same commit (both fail once `coveredByFolders` is in; checked):
- `goneRowsAreFoundAndShowEverythingOfGoneProjects` asserts `== ["s-extra"]` with the comment "s-proto is covered by its folder row". The sample gone folder holds `memory/`, so `s-proto` is now a transcript row of its own. Change that line to
`#expect(rows.filter { $0.group == .transcripts }.map(\.title).sorted() == ["s-extra", "s-proto"]) // its folder holds memory: s-proto is a row of its own`
- `rowIdsAreUniqueAcrossTheSection` builds its ids from `(inv.projects.map(\.id) + [ProjectRows.goneId])`, so it also renders each gone project's own `page("gone:…")`, a page the UI never shows (`list` collapses gone projects into the one `goneId` row; `find` looks a `gone:…` row up on the `goneId` page; `effectiveId` falls back to the first list row for any id `list` lacks). With `s-proto` now on the gone page, that unshown page repeats its row id `gone:…|session:s-proto`. Iterate the ids the section shows instead:
`let ids = ProjectRows.list(inv, report: r).map(\.id).flatMap { ProjectRows.page($0, inv, report: r, now: now) }`
(the rest of the test unchanged).

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter "RemovalSelectionTests|ProjectRowsTests|ProjectsViewTests" 2>&1 | tail -15`
Expected: 11 tests pass; `ProjectRowsTests` green with the two updated tests.

- [ ] **Step 5: Full suite, commit**

```bash
git add Sources/MonitorUI/RemovalSelection.swift Sources/MonitorUI/ProjectRows.swift Tests/MonitorUITests/RemovalSelectionTests.swift Tests/MonitorUITests/ProjectRowsTests.swift
git commit -m "Which project rows can be ticked, and what ticking one implies

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: Preview and result text (MonitorUI)

**Files:**
- Create: `Sources/MonitorUI/RemovalText.swift`
- Create: `Tests/MonitorUITests/RemovalTextTests.swift`

**Interfaces:**
- Consumes: `RemovalItem`, `RemovalResult`, `IgnoredSummary`, `PathText.tilde`, `Fmt.bytes`, `Fmt.plural`.
- Produces: `public struct PreviewEntry: Identifiable, Equatable, Sendable { id: String; title: String; steps: [String]; loses: String; ignored: IgnoredSummary? }`; `public enum RemovalText { static func name(_:) -> String; static func entry(id:_:defaultName:ignored:) -> PreviewEntry; static let footer: String; static func ignoredLines(_:) -> [String]; static func summary(_:) -> String }`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RemovalTextTests {
    @Test func worktreeEntrySaysTrashThenRecordAndWhatIsLost() {
        let e = RemovalText.entry(id: "x", .worktree(path: "/r/.claude/worktrees/a", repo: "/r"), defaultName: "main",
                                  ignored: IgnoredSummary(top: [.init(path: ".env", bytes: 4096)], restCount: 0, restBytes: 0, failed: false))
        #expect(e.title == "a")
        #expect(e.steps.count == 2 && e.steps[0].contains("to the Trash") && e.steps[1].contains("git worktree remove"))
        #expect(e.loses.contains("not a worktree"))
        #expect(RemovalText.ignoredLines(e.ignored!) == [".env · \(Fmt.bytes(4096))"])
    }

    @Test func branchEntryPinsTheTipAndWaitsForItsWorktree() {
        let e = RemovalText.entry(id: "x", .branch(repo: "/r", name: "wa", tip: "0123456789abcdef", afterWorktree: "/r/.claude/worktrees/a"),
                                  defaultName: "main", ignored: nil)
        #expect(e.steps[0] == "Only after its worktree a is removed")
        #expect(e.steps.contains { $0.contains("0123456789") && !$0.contains("0123456789a") })
        #expect(e.loses.contains("in main"))
    }

    @Test func transcriptFolderAndLeftoverEntries() {
        let t = RemovalText.entry(id: "x", .transcript(sessionId: "abcdef0123", paths: ["/c/p/abcdef0123.jsonl"]), defaultName: nil, ignored: nil)
        #expect(t.title == "session abcdef01" && t.loses.contains("claude --resume"))
        let f = RemovalText.entry(id: "x", .goneFolder(path: "/c/projects/-x"), defaultName: nil, ignored: nil)
        #expect(f.title == "-x" && f.loses.contains("every session"))
        let o = RemovalText.entry(id: "x", .leftover(kind: .taskOutput, sessionId: "abcdef0123", path: "/tmp/c/x/abcdef0123/tasks"),
                                  defaultName: nil, ignored: nil)
        #expect(o.steps == ["Move the regular files in /tmp/c/x/abcdef0123/tasks to the Trash (links stay)"])
        #expect(RemovalText.entry(id: "x", .leftover(kind: .sessionEnv, sessionId: "s", path: "/p"), defaultName: nil, ignored: nil).loses == "nothing")
    }

    @Test func ignoredLinesFoldTheRestAndSayWhenUnknown() {
        let s = IgnoredSummary(top: [.init(path: "build/", bytes: 2048)], restCount: 3, restBytes: 1024, failed: false)
        #expect(RemovalText.ignoredLines(s) == ["build/ · \(Fmt.bytes(2048))", "+3 more · \(Fmt.bytes(1024))"])
        #expect(RemovalText.ignoredLines(IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: true)) == ["Ignored files could not be listed"])
        #expect(RemovalText.ignoredLines(IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: false)) == ["No ignored files"])
    }

    @Test func summaryNamesWhatWasSkipped() {
        let rs = [RemovalResult(item: .worktree(path: "/r/.claude/worktrees/a", repo: "/r"), outcome: .removed),
                  RemovalResult(item: .goneFolder(path: "/c/p/f"), outcome: .removed),
                  RemovalResult(item: .branch(repo: "/r", name: "vat-rates", tip: "1", afterWorktree: nil), outcome: .skipped("moved since the preview"))]
        #expect(RemovalText.summary(rs) == "Removed 2, skipped 1: vat-rates moved since the preview")
        let withFolder = [RemovalResult(item: .goneFolder(path: "/c/p/f"), outcome: .removed, trashed: [TrashedPath(original: "/c/p/f", inTrash: nil)]),
                          RemovalResult(item: .transcript(sessionId: "S1", paths: ["/c/p/f/S1.jsonl"]), outcome: .removed)]
        #expect(RemovalText.summary(withFolder) == "Removed 1") // the transcript went with its folder
        let part = [RemovalResult(item: .worktree(path: "/w/a", repo: "/w"), outcome: .partial("folder moved to the Trash; git still lists the worktree"))]
        #expect(RemovalText.summary(part) == "Removed 0, partly done 1: a: folder moved to the Trash; git still lists the worktree")
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemovalTextTests 2>&1 | tail -15`
Expected: compile error `cannot find 'RemovalText' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Sources/MonitorUI/RemovalText.swift`:

```swift
import Foundation
import SessionMonitorCore

/// One item in the preview: every step, what is lost, where it goes.
public struct PreviewEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var steps: [String]
    public var loses: String
    public var ignored: IgnoredSummary?
}

public enum RemovalText {
    public static func name(_ item: RemovalItem) -> String {
        switch item {
        case let .worktree(path, _), let .goneFolder(path): (path as NSString).lastPathComponent
        case let .branch(_, name, _, _): name
        case let .transcript(id, _): "session \(id.prefix(8))"
        case let .leftover(kind, id, _): "\(kindName(kind)) of \(id.prefix(8))"
        }
    }

    static func kindName(_ k: SessionLeftover.Kind) -> String {
        switch k {
        case .fileHistory: "file history"
        case .sessionEnv: "session folder"
        case .taskOutput: "task output"
        }
    }

    public static func entry(id: String, _ item: RemovalItem, defaultName: String?, ignored: IgnoredSummary?) -> PreviewEntry {
        switch item {
        case let .worktree(path, _):
            return PreviewEntry(id: id, title: name(item),
                                steps: ["Move \(PathText.tilde(path)) to the Trash, with its ignored files",
                                        "Then `git worktree remove` drops git's record of it, only if nothing is left at the path"],
                                loses: "git's record of the worktree: putting the folder back from the Trash gives the files, not a worktree",
                                ignored: ignored)
        case let .branch(_, n, tip, after):
            var steps = ["Delete refs/heads/\(n) if it is still at \(tip.prefix(10)) and still merged",
                         "Remove its branch.\(n) settings, if any"]
            if let w = after { steps.insert("Only after its worktree \((w as NSString).lastPathComponent) is removed", at: 0) }
            return PreviewEntry(id: id, title: n, steps: steps,
                                loses: "its reflog and upstream setting; its commits are in \(defaultName ?? "the default branch")",
                                ignored: nil)
        case let .transcript(sid, paths):
            return PreviewEntry(id: id, title: name(item),
                                steps: paths.map { "Move \(PathText.tilde($0)) and its \(sid.prefix(8))/ folder to the Trash" },
                                loses: "`claude --resume` of this session, its entry in the desktop app's list, its history in this app",
                                ignored: nil)
        case let .goneFolder(path):
            return PreviewEntry(id: id, title: name(item), steps: ["Move \(PathText.tilde(path)) to the Trash"],
                                loses: "every session in it: resume, the desktop app's list, history in this app", ignored: nil)
        case let .leftover(kind, _, path):
            let loses = switch kind {
            case .fileHistory: "rewind of that session's edits"
            case .sessionEnv: "nothing"
            case .taskOutput: "the session's task output logs"
            }
            let step = kind == .taskOutput ? "Move the regular files in \(PathText.tilde(path)) to the Trash (links stay)"
                                           : "Move \(PathText.tilde(path)) to the Trash"
            return PreviewEntry(id: id, title: name(item), steps: [step], loses: loses, ignored: nil)
        }
    }

    public static let footer = "Restoring is from the Trash only. Transcripts work again only at their original path."

    public static func ignoredLines(_ s: IgnoredSummary) -> [String] {
        if s.failed { return ["Ignored files could not be listed"] }
        if s.top.isEmpty { return ["No ignored files"] }
        var lines = s.top.map { "\($0.path) · \($0.bytes.map(Fmt.bytes) ?? "?")" }
        if s.restCount > 0 { lines.append("+\(s.restCount) more · \(Fmt.bytes(s.restBytes))") }
        return lines
    }

    /// "Removed 5, skipped 1: vat-rates moved since the preview". A transcript that went to the Trash with its
    /// folder (removed, nothing of its own moved) is part of that folder, not one more item.
    public static func summary(_ results: [RemovalResult]) -> String {
        let removed = results.filter { r in
            guard r.outcome == .removed else { return false }
            if case .transcript = r.item { return !r.trashed.isEmpty }
            return true
        }
        var parts = ["Removed \(removed.count)"]
        let skipped = results.compactMap { r -> String? in
            if case .skipped(let why) = r.outcome { return "\(name(r.item)) \(why)" }
            return nil
        }
        let partial = results.compactMap { r -> String? in
            if case .partial(let why) = r.outcome { return "\(name(r.item)): \(why)" }
            return nil
        }
        if !skipped.isEmpty { parts.append("skipped \(skipped.count): " + skipped.joined(separator: "; ")) }
        if !partial.isEmpty { parts.append("partly done \(partial.count): " + partial.joined(separator: "; ")) }
        return parts.joined(separator: ", ")
    }
}
```

Paths are shown in full with `~` for home (`PathText.tilde`), not `Fmt.path`'s short "repo › worktree" form: the preview must say exactly what moves. The task-output test path is outside home, so it stays as is.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter RemovalTextTests 2>&1 | tail -15`
Expected: 5 tests pass.

- [ ] **Step 5: Full suite, commit**

```bash
git add Sources/MonitorUI/RemovalText.swift Tests/MonitorUITests/RemovalTextTests.swift
git commit -m "Removal preview and result text

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: Checkboxes, bar, preview sheet, `Store.remove`, snapshots

**Files:**
- Create: `Sources/MonitorUI/Window/RemovalSheet.swift`
- Modify: `Sources/MonitorUI/Window/ProjectsView.swift`, `Sources/MonitorUI/Window/MainWindow.swift`, `Sources/MonitorUI/Store.swift`, `Sources/MonitorUI/Actions.swift` (doc comment only), `Sources/CCSessionMonitor/main.swift`
- Create: `Tests/MonitorUITests/RemovalSheetTests.swift`

**Interfaces:**
- Consumes: Tasks 1-7.
- Produces:
  - `Store.removing: Bool` (published), `Store.removalProgress: RemovalProgress?` (published), `public struct RemovalProgress: Equatable { done: Int; total: Int }`, `Store.remove(_ items: [RemovalItem]) async -> [RemovalResult]`, `Store.ignoredSummaries(_ worktrees: [String]) async -> [String: IgnoredSummary]`.
  - `public struct RemovalRequest: Identifiable { id: UUID; items: [(row: String, item: RemovalItem)]; defaultName: String? }`, `public struct RemovalSheet: View { enum Phase: Equatable { preview, running, done([RemovalResult]) }; init(store:request:ignored:phase:onClose:) }`.
  - `MainWindow(store:actions:section:selectedId:projectId:tick:)`, `ProjectsView(..., initialTick:)`.
  - Snapshot flags: `--window projects --project <id> --tick all-safe`; `--sheet preview|results [--project <id>]`.

- [ ] **Step 1: Write the failing tests**

Create `Tests/MonitorUITests/RemovalSheetTests.swift`:

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@MainActor @Suite struct RemovalSheetTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    func request() -> RemovalRequest {
        let rem = RemovalSelection.removables(shop, SampleProjects.inventory(now: now), report: SampleReports.attention(now: now))
        let ids = RemovalSelection.allSafe(rem).sorted()
        return RemovalRequest(items: ids.map { (row: $0, item: rem[$0]!.item) }, defaultName: "main")
    }

    @Test func sheetRendersPreviewAndResults() {
        let store = Store()
        let r = request()
        let ignored = IgnoredSummary(top: [.init(path: ".build/", bytes: 400 << 20)], restCount: 2, restBytes: 8 << 10, failed: false)
        let paths = r.items.compactMap { e -> String? in if case .worktree(let p, _) = e.item { return p }; return nil }
        let preview = Snapshot.png(RemovalSheet(store: store, request: r, ignored: Dictionary(uniqueKeysWithValues: paths.map { ($0, ignored) }),
                                                onClose: { _ in }), width: 560, height: 480)
        let done = Snapshot.png(RemovalSheet(store: store, request: r, ignored: [:],
                                             phase: .done(r.items.map { RemovalResult(item: $0.item, outcome: .removed) }),
                                             onClose: { _ in }), width: 560, height: 480)
        #expect((preview?.count ?? 0) > 10_000 && (done?.count ?? 0) > 10_000)
    }

    @Test func windowRendersWithEverythingSafeTicked() {
        let store = Store()
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        let suite = "local.cc-session-monitor.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let png = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: .projects, selectedId: nil,
                                          projectId: shop, tick: "all-safe")
                                   .defaultAppStorage(UserDefaults(suiteName: suite)!), width: 1100, height: 640, chrome: true)
        #expect((png?.count ?? 0) > 10_000)
    }

    @Test func moveWaitsForEveryWorktreesIgnoredFiles() {
        let wts = ["/r/.claude/worktrees/a", "/r/.claude/worktrees/b"]
        let ok = IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: false)
        let bad = IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: true)
        func ready(_ m: [String: IgnoredSummary]) -> Bool { RemovalSheet.ready(worktrees: wts, ignored: m) }
        #expect(!ready([:]))
        #expect(!ready(["/r/.claude/worktrees/a": ok]))
        #expect(!ready(["/r/.claude/worktrees/a": ok, "/r/.claude/worktrees/b": bad]))
        #expect(ready(["/r/.claude/worktrees/a": ok, "/r/.claude/worktrees/b": ok]))
    }

    @Test func removingNothingTouchesNothingAndEndsTheRemovingState() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ccsm-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let store = Store(claudeDir: d, projectsDir: d, cacheURL: d.appendingPathComponent("cache.json"))
        let r = await store.remove([])
        #expect(r.isEmpty && !store.removing)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RemovalSheetTests 2>&1 | tail -15`
Expected: compile errors (`RemovalRequest`, `RemovalSheet`, `tick:`, `remove`).

- [ ] **Step 3: Store**

In `Sources/MonitorUI/Store.swift`, add next to the other published properties:

```swift
    /// A removal batch is running: scans wait (their results could race the steps).
    @Published public private(set) var removing = false
    @Published public private(set) var removalProgress: RemovalProgress?
```

At the top level of the file (outside the class):

```swift
public struct RemovalProgress: Equatable, Sendable {
    public var done: Int
    public var total: Int
}
```

At the start of `refreshFast()` and `refreshFull()`, add `guard !removing else { return }` as the first line.

Add these methods to `Store`:

```swift
    /// Runs the steps off the main actor, after any running scan and with no scan in between; each item is
    /// checked again against a fresh live-only scan (sessions folder + `kill(pid, 0)`). Then a full scan.
    public func remove(_ items: [RemovalItem]) async -> [RemovalResult] {
        removing = true
        removalProgress = RemovalProgress(done: 0, total: items.count)
        while fullScanning || fastRunning { try? await Task.sleep(for: .milliseconds(100)) }
        let claudeDir = claudeDir, cache = cache
        let results = await Task.detached(priority: .userInitiated) { [weak self] in
            let remover = Remover(roots: RemovalRoots(claudeDir: claudeDir), recheck: {
                var o = ScanOptions(claudeDir: claudeDir, projectsDir: nil, days: 0,
                                    now: Date().timeIntervalSince1970, includeLeftovers: false)
                o.cache = cache
                return RecheckContext(report: Scanner.run(o))
            })
            return remover.run(items, progress: { n, total in
                // A late update after the batch ended must not bring the progress back.
                Task { @MainActor in if self?.removing == true { self?.removalProgress = RemovalProgress(done: n, total: total) } }
            })
        }.value
        removing = false
        removalProgress = nil
        refreshFull()
        return results
    }

    /// Ignored files of the worktrees in a preview, listed off the main actor.
    public func ignoredSummaries(_ worktrees: [String]) async -> [String: IgnoredSummary] {
        await Task.detached(priority: .userInitiated) {
            Dictionary(worktrees.map { ($0, IgnoredSummary.of(worktree: $0)) }, uniquingKeysWith: { a, _ in a })
        }.value
    }
```

`refreshFull()` is called after `removing = false`, so its new guard lets it run. In `Sources/MonitorUI/Actions.swift`, change the protocol's doc comment to: `/// The side effects of rows and the inspector: show a file in Finder, put text on the clipboard. (Removal goes only through the preview sheet and `Store.remove`.)`

- [ ] **Step 4: The sheet**

Create `Sources/MonitorUI/Window/RemovalSheet.swift`:

```swift
import SessionMonitorCore
import SwiftUI

/// What the user asked to remove, row by row in page order.
public struct RemovalRequest: Identifiable {
    public let id = UUID()
    public var items: [(row: String, item: RemovalItem)]
    public var defaultName: String?
    /// Items as the user counts them (a folder's transcripts are part of it): `RemovalSelection.count`.
    public var count: Int
    public init(items: [(row: String, item: RemovalItem)], defaultName: String?, count: Int? = nil) {
        self.items = items; self.defaultName = defaultName; self.count = count ?? items.count
    }
}

/// The preview: every step per item, what is lost, where it goes. Its "Move to Trash" button is the only
/// control in the app that removes anything.
public struct RemovalSheet: View {
    public enum Phase: Equatable { case preview, running, done([RemovalResult]) }

    @ObservedObject var store: Store
    let request: RemovalRequest
    let onClose: ([RemovalResult]?) -> Void
    @State private var ignored: [String: IgnoredSummary]
    @State private var phase: Phase
    private let loadIgnored: Bool

    /// `ignored` and `phase` are for snapshots; the app passes neither.
    public init(store: Store, request: RemovalRequest, ignored: [String: IgnoredSummary]? = nil, phase: Phase = .preview,
                onClose: @escaping ([RemovalResult]?) -> Void) {
        self.store = store
        self.request = request
        self.onClose = onClose
        _ignored = State(initialValue: ignored ?? [:])
        _phase = State(initialValue: phase)
        loadIgnored = ignored == nil
    }

    var worktreePaths: [String] {
        request.items.compactMap { e in
            if case .worktree(let p, _) = e.item { return p }
            return nil
        }
    }

    /// Every worktree's ignored files are listed, and none failed.
    static func ready(worktrees: [String], ignored: [String: IgnoredSummary]) -> Bool {
        worktrees.allSatisfy { ignored[$0].map { !$0.failed } ?? false }
    }

    var ignoredReady: Bool { Self.ready(worktrees: worktreePaths, ignored: ignored) }

    func ignoredFor(_ item: RemovalItem) -> IgnoredSummary? {
        if case .worktree(let p, _) = item { return ignored[p] }
        return nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch phase {
            case .preview: preview
            case .running: running
            case .done(let results): done(results)
            }
        }
        .padding(16)
        .frame(width: 560, height: 480)
        .interactiveDismissDisabled(phase != .preview)
        .task {
            if loadIgnored, !worktreePaths.isEmpty { ignored = await store.ignoredSummaries(worktreePaths) }
        }
    }

    @ViewBuilder var preview: some View {
        Text("Move \(Fmt.plural(request.count, "item")) to the Trash?").font(.headline)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(request.items, id: \.row) { e in
                    let entry = RemovalText.entry(id: e.row, e.item, defaultName: request.defaultName, ignored: ignoredFor(e.item))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title).font(.body.weight(.semibold))
                        ForEach(entry.steps, id: \.self) { Text("• " + $0).font(.callout) }
                        Text("Loses: " + entry.loses).font(.callout).foregroundStyle(.orange)
                        if case .worktree = e.item {
                            let lines = entry.ignored.map(RemovalText.ignoredLines) ?? ["Listing ignored files…"]
                            ForEach(lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).padding(.leading, 12) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(RemovalText.footer).font(.caption).foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { onClose(nil) }.keyboardShortcut(.cancelAction)
            // No default-action shortcut: Return must not remove anything. Disabled until every worktree's
            // ignored files are on screen (HANDOFF), and for good when one listing failed.
            Button("Move \(Fmt.plural(request.count, "item")) to Trash", role: .destructive) { start() }
                .disabled(!ignoredReady)
        }
        if let failed = worktreePaths.first(where: { ignored[$0]?.failed == true }) {
            Text("The ignored files of \((failed as NSString).lastPathComponent) could not be listed: untick it to remove the rest.")
                .font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder var running: some View {
        Text("Moving to the Trash…").font(.headline)
        let p = store.removalProgress
        ProgressView(value: Double(p?.done ?? 0), total: Double(max(p?.total ?? 1, 1)))
        Text(store.fullScanning ? "Waiting for the scan to finish" : "Item \(min((p?.done ?? 0) + 1, p?.total ?? 1)) of \(p?.total ?? 1)")
            .foregroundStyle(.secondary)
        Spacer()
    }

    @ViewBuilder func done(_ results: [RemovalResult]) -> some View {
        Text("Done").font(.headline)
        Text(RemovalText.summary(results)).textSelection(.enabled)
        let moved = results.flatMap(\.trashed)
        if moved.isEmpty {
            Spacer()
        } else {
            Text("Moved to the Trash (use Finder's Put Back, or move them back to these paths):")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(moved, id: \.original) { Text($0.original).font(.caption.monospaced()).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        HStack {
            Spacer()
            Button("Done") { onClose(results) }.keyboardShortcut(.defaultAction)
        }
    }

    func start() {
        let items = request.items.map(\.item)
        phase = .running
        Task {
            let r = await store.remove(items)
            phase = .done(r)
        }
    }
}
```

- [ ] **Step 5: Checkboxes and the bar in `ProjectsView`**

In `Sources/MonitorUI/Window/ProjectsView.swift`:

1. Add properties to `ProjectsView`:

```swift
    /// Snapshots only: "all-safe" ticks what "Select all safe" would.
    var initialTick: String? = nil
    @State private var ticked: Set<String> = []
    @State private var request: RemovalRequest?
```

2. In `body`, compute `let current = ProjectRows.effectiveId(projectId, in: list)` once, use it for both the `List` selection getter and `page(inv, id: current)`, and attach to the `HStack`:

```swift
            .onChange(of: current) { ticked = [] } // a selection belongs to one page
            .sheet(item: $request) { r in
                RemovalSheet(store: store, request: r) { results in
                    request = nil
                    if results != nil { ticked = [] } // Cancel keeps the ticks
                }
            }
```

3. Replace `page(_:id:)` with:

```swift
    @ViewBuilder func page(_ inv: ProjectInventory, id: String?) -> some View {
        if let id, let h = ProjectRows.header(id, inv, report: store.report, resolve: store.resolvedPath) {
            let rows = ProjectRows.page(id, inv, report: store.report, now: now, resolve: store.resolvedPath)
            let rem = RemovalSelection.removables(id, inv, report: store.report, resolve: store.resolvedPath)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(h.title).font(.title3.weight(.semibold)).lineLimit(1).fixedSize()
                        Spacer(minLength: 8)
                        Text(h.summary).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    if let p = h.path {
                        Text(Fmt.path(p)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer().frame(height: 6)
                    ForEach(ProjectGroup.allCases, id: \.self) { g in
                        let gr = rows.filter { $0.group == g }
                        if !gr.isEmpty {
                            Text(g.title).font(.caption).foregroundStyle(.tertiary).padding(.top, 12).padding(.bottom, 2)
                            ForEach(gr) { r in
                                rowView(r, rem)
                                if !r.children.isEmpty, r.group != .live ? expanded.contains(r.id) : true {
                                    ForEach(r.children) { rowView($0, rem) }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .safeAreaInset(edge: .bottom) {
                if !rem.isEmpty { bar(rem, rows: rows, defaultName: inv.projects.first { $0.id == id }?.defaultName) }
            }
            .onAppear { if initialTick == "all-safe" { ticked = RemovalSelection.allSafe(rem) } }
            // A row that stops being removable (session went live, worktree got blocked) loses its tick for good.
            .onChange(of: Set(rem.keys)) { _, keys in ticked.formIntersection(keys) }
        } else {
            ContentUnavailableView("No projects found", systemImage: "book.closed")
        }
    }

    func bar(_ rem: [String: Removable], rows: [ProjectItemRow], defaultName: String?) -> some View {
        let sel = ticked.filter { rem[$0] != nil }
        return HStack(spacing: 10) {
            Text(sel.isEmpty ? "Nothing selected" : "\(RemovalSelection.count(sel, rem)) selected · \(Fmt.bytes(RemovalSelection.bytes(sel, rem)))")
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Select all safe") { ticked = RemovalSelection.allSafe(rem) }
            Button("Review and move to Trash…") {
                let order = rows.flatMap { [$0.id] + $0.children.map(\.id) } // page order
                request = RemovalRequest(items: order.filter(sel.contains).compactMap { id in rem[id].map { (row: id, item: $0.item) } },
                                         defaultName: defaultName, count: RemovalSelection.count(sel, rem))
            }
            .disabled(sel.isEmpty)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.bar)
    }

    /// A row's checkbox; a group row's ticks its tickable children. Other rows keep the space so icons line up.
    @ViewBuilder func checkbox(_ r: ProjectItemRow, _ rem: [String: Removable]) -> some View {
        let kids = r.children.map(\.id).filter { rem[$0] != nil }
        if rem[r.id] != nil {
            Toggle("", isOn: Binding(get: { ticked.contains(r.id) },
                                     set: { _ in ticked = RemovalSelection.toggle(r.id, in: ticked, rem) }))
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select \(r.title)")
        } else if !kids.isEmpty {
            Toggle("", isOn: Binding(get: { kids.allSatisfy(ticked.contains) },
                                     set: { _ in ticked = RemovalSelection.toggleGroup(kids, in: ticked, rem) }))
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Select all of \(r.title)")
        } else if !rem.isEmpty {
            Color.clear.frame(width: 14, height: 1)
        }
    }
```

4. Change `rowView(_ r: ProjectItemRow)` to `rowView(_ r: ProjectItemRow, _ rem: [String: Removable])` and make `checkbox(r, rem)` the first view inside its `HStack` (before the chevron button). Nothing else in `rowView` changes.

In `Sources/MonitorUI/Window/MainWindow.swift`: add `private let initialTick: String?`, a `tick: String? = nil` parameter at the end of `public init(...)` (`initialTick = tick`), and pass `initialTick: initialTick` in `case .projects: ProjectsView(...)`.

- [ ] **Step 6: Snapshot flags**

In `Sources/CCSessionMonitor/main.swift`:

1. Usage text: append ` [--tick all-safe] | --sheet preview|results [--project <id>]` to the `--window` part of the string.
2. In the `--window` branch, pass `tick: value("--tick")` to `MainWindow(...)`.
3. Before the final `else { return snapshotUsage() }`, add:

```swift
    } else if let sheet = value("--sheet"), sheet == "preview" || sheet == "results" {
        let report = SampleReports.attention(now: now), inv = SampleProjects.inventory(now: now)
        store.show(report, inventory: inv)
        let pid = value("--project") ?? "repo:/Users/me/Projects/shop"
        let rem = RemovalSelection.removables(pid, inv, report: report)
        // Everything safe plus one transcript, so every kind of entry shows.
        let ids = RemovalSelection.allSafe(rem).union(rem.keys.filter { $0.contains("|session:") }.sorted().prefix(1)).sorted()
        let request = RemovalRequest(items: ids.map { (row: $0, item: rem[$0]!.item) }, defaultName: "main")
        let sample = IgnoredSummary(top: [.init(path: ".build/", bytes: 412 << 20), .init(path: ".env", bytes: 4096)],
                                    restCount: 3, restBytes: 12 << 10, failed: false)
        var ignored: [String: IgnoredSummary] = [:]
        for e in request.items { if case .worktree(let p, _) = e.item { ignored[p] = sample } }
        let results = request.items.enumerated().map { n, e -> RemovalResult in
            if n == 0 { return RemovalResult(item: e.item, outcome: .skipped("moved since the preview")) }
            let path: String = switch e.item {
            case let .worktree(p, _), let .goneFolder(p), let .leftover(_, _, p): p
            case let .transcript(_, ps): ps.first ?? ""
            case let .branch(_, name, _, _): name
            }
            return RemovalResult(item: e.item, outcome: .removed, trashed: [TrashedPath(original: path, inTrash: nil)])
        }
        data = Snapshot.png(RemovalSheet(store: store, request: request, ignored: ignored,
                                         phase: sheet == "results" ? .done(results) : .preview, onClose: { _ in })
                                .background(Color(nsColor: .windowBackgroundColor)),
                            width: 560, height: 480)
```

- [ ] **Step 7: Run the tests, build without warnings, look at the snapshots**

Run: `swift test --filter RemovalSheetTests 2>&1 | tail -15` → 4 tests pass.
Run: `swift build 2>&1 | grep -E "warning:|error:"` → empty.
Then render and look at each with the Read tool:

```bash
.build/debug/CCSessionMonitor --snapshot /tmp/p2-page.png --window projects --project repo:/Users/me/Projects/shop --tick all-safe
.build/debug/CCSessionMonitor --snapshot /tmp/p2-preview.png --sheet preview
.build/debug/CCSessionMonitor --snapshot /tmp/p2-results.png --sheet results
```

Check: checkboxes only on tickable rows and aligned; the safe worktree, `old-export` and the leftover children ticked; `develop`, transcripts and the gone-worktree folder present but unticked; the bar reads "N selected · size" with both buttons; the preview shows each item's steps, "Loses:" line and, for the worktree, the ignored lines; the results show the summary and the moved paths. Also render dark mode if the snapshot tool supports it the way phase 1 did, and the page at `--width 820` to check that checkboxes do not squeeze titles.

- [ ] **Step 8: Full suite, commit**

```bash
git add Sources/MonitorUI Sources/CCSessionMonitor/main.swift Tests/MonitorUITests/RemovalSheetTests.swift
git commit -m "Projects: tick rows, preview sheet, move to Trash

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 9: Docs, install, live check

**Files:**
- Modify: `README.md` (lines found by `grep -n "Read-only\|never writes\|deletes nothing\|cleanup action\|It is read-only" README.md`)

**Interfaces:** none.

- [ ] **Step 1: README**

Rewrite exactly these statements (spec "Docs"):
1. Line 3, "Read-only scanner for Claude Code sessions" → "Scanner for Claude Code sessions"; add at the end of that paragraph: "It changes nothing on its own: the Projects view can move items you tick to the Trash, after a preview."
2. The cache paragraph's closing "Read-only." → "The scan itself is read-only."
3. The git row of "What it reads": "Leftover worktrees. Runs with `GIT_OPTIONAL_LOCKS=0`. Writes only when you confirm a removal in the Projects view: `git worktree remove` (after the folder is in the Trash), `git update-ref -d` and `git config --remove-section`, all with the repo's hooks off."
4. "It never kills anything, deletes nothing but its own leftover temporary cache files, and never stores transcript content." → "It never kills anything and never stores transcript content. Apart from its own cache files, it changes files only when you confirm a removal in the Projects view's preview, and then it moves them to the Trash; nothing is deleted outright."
5. The Projects paragraph's "It is read-only: the details pane offers only Reveal in Finder and Copy, and nothing is removed." → "Rows that are safe to remove have a checkbox (nothing starts ticked); "Select all safe" ticks safe worktrees, merged branches that do not track an existing upstream, and leftovers, never transcripts or folders. "Review and move to Trash…" opens a preview with every step and what each item loses (a worktree's ignored files are listed). Each item is checked again right before its step and skipped if anything changed. Worktrees, transcripts, gone folders and leftovers go to the Trash (restore from there; a worktree comes back as a plain folder, transcripts work only at their original path); a merged branch is deleted with `git update-ref -d` pinned to the tip the preview showed, and its `branch.<name>` settings are removed."
6. "Not yet": "..., `claude agents --json`, and any cleanup action." → "..., `claude agents --json`, stopping tasks, and any automatic or scheduled removal."
7. The snapshot usage line: add `--tick all-safe` and `--sheet preview|results`.

Run `grep -n "Read-only\|never writes\|deletes nothing\|cleanup action\|nothing is removed" README.md` afterwards; only the new wording may remain. Commit:

```bash
git add README.md
git commit -m "README: removal from the Projects view

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

- [ ] **Step 2: Full suite on the final HEAD**

`swift test 2>&1 | grep -E "Test run with|error:"` → both runs pass with counts above baseline; `swift build -c release 2>&1 | grep -E "warning:|error:"` → empty.

- [ ] **Step 3: Install and live check (controller, after the whole-branch review)**

`scripts/make-app.sh`, then install as in phase 1 (explicit PID kill after `pgrep -x CCSessionMonitor` + `ps -o args=`; `rm -rf ~/Applications/CCSessionMonitor.app && cp -R dist/CCSessionMonitor.app ~/Applications/ && open ~/Applications/CCSessionMonitor.app`; verify `shasum` and `CFBundleVersion`). Drive the window through accessibility (memory note "On-screen check of the menu bar app"), never by coordinates.

Live end to end on scratch data only, never on the user's real items:
1. Create `~/Projects/zz-ccsm-removal-check` (git repo, one commit), a worktree `.claude/worktrees/w` on branch `wb` with one own commit fast-forwarded into `main`, and a merged branch `done` with its own commit. Backdate the worktree's admin files by two hours (`touch -t` on `.git/worktrees/w/{index,HEAD,logs/HEAD}`) so `recently_active` does not block. Press refresh (full scan).
2. Open Projects → `zz-ccsm-removal-check`: the worktree, `wb` and `done` have checkboxes. Tick `wb` (the worktree ticks too) and `done`, open the preview, screenshot it, then Cancel: nothing changed (`git -C … worktree list`, `git branch`), and the three ticks are still there.
3. Open the preview again, wait until the worktree's ignored files are listed (the button is disabled until then), and click "Move 3 items to Trash". Check: the summary says "Removed 3"; `git worktree list` no longer has `w`; `wb` and `done` are gone; the worktree folder is in `~/.Trash` (find it by name; do not empty the Trash).
4. Clean up the scratch repo with `rm -rf ~/Projects/zz-ccsm-removal-check` (scratch made in this task) and leave the trashed `w` folder for the user to empty, saying so in the report.
5. On a real project page, open the preview with "Select all safe" and Cancel; record how many items and bytes it offered. Do not remove anything real.
