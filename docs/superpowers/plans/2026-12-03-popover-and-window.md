# Popover and Window Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the single menu bar panel with an attention-only popover and a sidebar window (tables + detail pane), per `docs/superpowers/specs/2026-12-03-popover-and-window-design.md`.

**Architecture:** All decisions live in pure, unit-tested model code in `MonitorUI` (status line, attention list, row models, sorting, filtering, chips, summaries, facts, actions, routes). SwiftUI views only lay those out. Sample reports live in `SessionMonitorCore` (which owns the report types and their memberwise inits) and feed tests and snapshots. Snapshots render through an offscreen `NSWindow` because `ImageRenderer` cannot draw `Table`/`List`.

**Tech Stack:** Swift 6.0 tools, SwiftUI + AppKit, macOS 15, Swift Testing (`import Testing`), `swift build` / `swift test`, `scripts/make-app.sh`.

## Global Constraints

- Deployment target: `.macOS(.v15)` (`Package.swift`) and `LSMinimumSystemVersion` 15.0 (`scripts/make-app.sh`).
- Read-only: the only actions are reveal in Finder and copy to the clipboard. Nothing deletes, kills or writes outside UserDefaults.
- Report JSON stays `schemaVersion` 1; new fields are optional and additive.
- Popover width 320 pt; at most 5 item rows; optional kinds default `hidden`; UserDefaults keys `popover.flagged`, `popover.safe`, `window.section`.
- Window scene id `main`, not shown at launch (`.defaultLaunchBehavior(.suppressed)`); app keeps the accessory activation policy.
- Missing values sort last in both directions.
- Copy: sentence case, no "successfully", no "please", no exclamation marks.
- Every task: failing test first (show RED), then GREEN, then `swift test` full suite; confirm the test counts went up.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- `.claude-scope` (gitignored, delete at the end):
  ```
  # Popover and window redesign per docs/superpowers/specs/2026-12-03-popover-and-window-design.md
  Package.swift
  scripts/make-app.sh
  Sources
  Tests
  README.md
  NOTES.md
  docs/superpowers
  ```

## Phases

The plan has 11 tasks. Per the user's rule for long plans, run it in two sessions with a handoff:

- **Phase A (Tasks 1–6): model.** No UI changes; the old panel keeps working. Ends with a handoff note in `NOTES.md` under `## Handoff` (last task done, HEAD sha, test counts).
- **Phase B (Tasks 7–11): views, app wiring, review, install.**

## File Structure

| File | Responsibility |
| ---- | -------------- |
| `Package.swift` | platform bump |
| `scripts/make-app.sh` | `LSMinimumSystemVersion` bump |
| `Sources/SessionMonitorCore/Scanner.swift` | `transcriptPath` on `LiveSessionReport` and `SessionHealth` |
| `Sources/SessionMonitorCore/SampleReports.swift` (new) | public sample reports for tests and snapshots |
| `Sources/MonitorUI/Model.swift` | existing `Badge`, `Merge`, `Fmt` + `Fmt.plural`, `Fmt.tokens`, `Fmt.elapsed` |
| `Sources/MonitorUI/Navigation.swift` (new) | `SidebarSection`, `Route` |
| `Sources/MonitorUI/Attention.swift` (new) | `StatusLine`, `AttentionMode`, `AttentionPrefs`, `AttentionItem`, `AttentionList`, `Attention.list` |
| `Sources/MonitorUI/Sorting.swift` (new) | `SortValue`, `SortableRow`, `ColumnComparator`, `FilterableRow`, `Chip` |
| `Sources/MonitorUI/Rows.swift` (new) | `SessionRow`, `TaskRow`, `HealthRow`, `WorktreeRow`, `FolderRow`, `Rows`, `Fact`, `RowAction`, `Resume` |
| `Sources/MonitorUI/Summaries.swift` (new) | `Summaries.text`, `Summaries.badge`, chip lists |
| `Sources/MonitorUI/Actions.swift` (new) | `Actions` protocol, `SystemActions` |
| `Sources/MonitorUI/Store.swift` | `route`, `routeID`, `open(_:)` |
| `Sources/MonitorUI/Snapshot.swift` (new) | offscreen PNG rendering |
| `Sources/MonitorUI/Components.swift` (new) | `MenuBarLabel` (moved), `StatusDot`, `Pill`, `FactList` |
| `Sources/MonitorUI/Popover/PopoverView.swift` (new) | popover |
| `Sources/MonitorUI/Window/MainWindow.swift` (new) | split view, sidebar, toolbar, routing |
| `Sources/MonitorUI/Window/Tables.swift` (new) | the five tables + chips + empty states |
| `Sources/MonitorUI/Window/DetailView.swift` (new) | detail pane |
| `Sources/MonitorUI/Views.swift` | deleted in Task 10 |
| `Sources/CCSessionMonitor/main.swift` | scenes, snapshot flags |
| `Tests/SessionMonitorCoreTests/ReportPathTests.swift` (new) | transcriptPath, JSON keys |
| `Tests/MonitorUITests/AttentionTests.swift` (new) | status line, attention list |
| `Tests/MonitorUITests/RowsTests.swift` (new) | rows, sorting, filters, chips, facts, actions, resume |
| `Tests/MonitorUITests/NavigationTests.swift` (new) | summaries, store routes, actions fake |

Existing test helpers in `Tests/MonitorUITests/MonitorUITests.swift` (`report(...)`, `need(...)`, `task(...)`, `health(...)`, `liveRow(...)`) are reused; `report(at:)` sets `generatedAt` to `ISOTime.format(at)` (default 1000).

---

## Phase A — model

### Task 1: Platform bump, transcript paths, sample reports

**Files:**
- Modify: `Package.swift`, `scripts/make-app.sh:27`
- Modify: `Sources/SessionMonitorCore/Scanner.swift` (structs at lines 24-56; builders around lines 196-225)
- Create: `Sources/SessionMonitorCore/SampleReports.swift`
- Test: `Tests/SessionMonitorCoreTests/ReportPathTests.swift`

**Interfaces:**
- Produces: `LiveSessionReport.transcriptPath: String?`, `SessionHealth.transcriptPath: String?` (default `nil`, last stored property); `SampleReports.attention(now: Double) -> Report`, `SampleReports.clear(now: Double) -> Report`.

- [ ] **Step 1: Bump the platform**

`Package.swift`: replace `platforms: [.macOS(.v14)],` with `platforms: [.macOS(.v15)],`.
`scripts/make-app.sh`: replace `<key>LSMinimumSystemVersion</key><string>14.0</string>` with `<key>LSMinimumSystemVersion</key><string>15.0</string>`.

Run: `swift build 2>&1 | grep -E "error|warning: " ; echo done`
Expected: `done` with no errors (new deprecation warnings, if any, go to NOTES.md).

- [ ] **Step 2: Write the failing test**

Create `Tests/SessionMonitorCoreTests/ReportPathTests.swift`:

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct ReportPathTests {
    @Test func liveAndHealthEntriesCarryTheTranscriptPath() throws {
        let d = try TempDir()
        let now = base + 3 * 3600
        let pid = getpid()
        try d.write("claude/sessions/\(pid).json", """
        {"pid":\(pid),"sessionId":"S1","cwd":"/tmp/repo","status":"idle","statusUpdatedAt":\(Int((now - 600) * 1000))}
        """)
        let out = try d.write("out/b2.out", "line\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: now - 3000)],
                                              ofItemAtPath: out.path)
        let f = try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [
            userPrompt(0),
            assistant(4, id: "m2", content: [bashToolUse("tu2", command: "ssh staging e2e")]),
            bgResult(5, toolUseId: "tu2", taskId: "b2", outputPath: out.path),
        ])
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: now,
                                        includeLeftovers: false))
        #expect(r.live.first?.transcriptPath == f.path)
        #expect(r.health.first?.transcriptPath == f.path) // flagged by its stuck task

        let obj = try #require(try JSONSerialization.jsonObject(with: ReportEncoder.json(r)) as? [String: Any])
        let live = try #require((obj["live"] as? [[String: Any]])?.first)
        for key in ["pid", "sessionId", "cwd", "status", "statusAgeSeconds", "transcriptFound",
                    "openBackgroundTasks", "flags", "transcriptPath"] {
            #expect(live[key] != nil, "missing \(key)")
        }
        #expect(obj["schemaVersion"] as? Int == 1)
    }

    @Test func sampleReportsHaveEveryKindOfRow() {
        let a = SampleReports.attention(now: 10_000)
        #expect(a.needsYou.contains { $0.status == "waiting" })
        #expect(a.backgroundTasks.contains { $0.state == .stuck })
        #expect(a.health.contains { $0.live } && a.health.contains { !$0.live })
        #expect(a.leftovers?.worktrees.contains { $0.safeToRemove } == true)
        #expect(a.leftovers?.transcriptFolders.contains { $0.cwdState == .undetermined } == true)
        let c = SampleReports.clear(now: 10_000)
        #expect(!c.needsYou.contains { $0.status == "waiting" })
        #expect(!c.backgroundTasks.contains { $0.state == .stuck })
        #expect(!c.live.isEmpty)
    }
}
```

- [ ] **Step 3: Run it to see it fail**

Run: `swift test --filter ReportPathTests 2>&1 | grep -E "error:|✘|Test run with" | head`
Expected: compile errors `value of type 'LiveSessionReport' has no member 'transcriptPath'` and `cannot find 'SampleReports' in scope`.

- [ ] **Step 4: Add the fields**

In `Sources/SessionMonitorCore/Scanner.swift`, add as the last stored property of `LiveSessionReport` (after `flags`):

```swift
    /// Main transcript file, when one was found.
    public var transcriptPath: String? = nil
```

and as the last stored property of `SessionHealth` (after `flags`):

```swift
    public var transcriptPath: String? = nil
```

In the `SessionHealth(...)` call inside `health.append(...)`, add the argument after `flags: f`:

```swift
                                        subagentCount: s.subagentCount, flags: f, transcriptPath: s.path))
```

In the `LiveSessionReport(...)` call inside `liveReports`, add after `flags: flagsById[ls.sessionId] ?? []`:

```swift
                                     flags: flagsById[ls.sessionId] ?? [], transcriptPath: s?.path)
```

- [ ] **Step 5: Add the sample reports**

Create `Sources/SessionMonitorCore/SampleReports.swift`:

```swift
import Foundation

/// Fixed reports for tests and snapshots. Names and paths are made up; no real data.
public enum SampleReports {
    /// One session waiting, one stuck task, flagged live and past sessions, leftovers.
    public static func attention(now: Double) -> Report { make(now: now, quiet: false) }
    /// Same machine, nothing needing action (no waiting session, no stuck task).
    public static func clear(now: Double) -> Report { make(now: now, quiet: true) }

    static func make(now: Double, quiet: Bool) -> Report {
        func live(_ pid: Int32, _ id: String, _ name: String, _ cwd: String, _ status: String, age: Double,
                  waitingFor: String? = nil, context: Int, flags: [HealthFlag] = [], tasks: Int = 0) -> LiveSessionReport {
            LiveSessionReport(pid: pid, sessionId: id, name: name, cwd: cwd, entrypoint: "cli", status: status,
                              waitingFor: waitingFor, statusAgeSeconds: age, startedAt: now - 20_000, version: "2.1.334",
                              transcriptFound: true, lastActivity: now - age, activeSeconds: 9_000,
                              maxContextTokens: context, compactions: flags.isEmpty ? 0 : 3,
                              openBackgroundTasks: tasks, flags: flags,
                              transcriptPath: "/Users/me/.claude/projects/\(id).jsonl")
        }
        let bloat = HealthFlag(kind: "context_bloat", detail: "max context 966K")
        let churn = HealthFlag(kind: "compaction_churn", detail: "23 compactions")
        let recache = HealthFlag(kind: "cache_rebuild", detail: "1 requests re-cached > 200K, max 208K")
        let stuckFlag = HealthFlag(kind: "stuck_task", detail: "1 stuck background task")
        var lives = [
            live(101, "s-atlas", "Atlas", "/Users/me/Projects/atlas", "busy", age: 30, context: 966_000,
                 flags: [bloat, churn] + (quiet ? [] : [stuckFlag]), tasks: 2),
            live(102, "s-audit", "Recent sessions audit", "/Users/me/Projects/shop/.claude/worktrees/search-filters",
                 "idle", age: 74_000, context: 208_000, flags: [recache]),
            live(103, "s-docs", "Numbers formatting", "/Users/me/Projects/shop/.claude/worktrees/numbers",
                 "idle", age: 17_000, context: 120_000),
        ]
        lives.append(quiet
            ? live(104, "s-box", "Checkout flow", "/Users/me/Projects/shop", "idle", age: 300, context: 90_000)
            : live(104, "s-box", "Checkout flow", "/Users/me/Projects/shop", "waiting", age: 240,
                   waitingFor: "permission prompt", context: 90_000))
        let needs = lives.filter { $0.status != "busy" }.map {
            NeedsYouItem(pid: $0.pid, sessionId: $0.sessionId, name: $0.name, cwd: $0.cwd,
                         reason: $0.waitingFor ?? ($0.status ?? "idle"), status: $0.status ?? "idle",
                         waitSeconds: $0.statusAgeSeconds)
        }.sorted { ($0.status == "waiting" ? 0 : 1, -($0.waitSeconds ?? 0)) < ($1.status == "waiting" ? 0 : 1, -($1.waitSeconds ?? 0)) }
        var tasks = [
            TaskReport(id: "b7", sessionId: "s-atlas", sessionName: "Atlas", cwd: "/Users/me/Projects/atlas", tool: "Bash",
                       label: "npm run dev", startedAt: now - 900, ageSeconds: 900, state: .running,
                       outputPath: "/tmp/tasks/b7.output", outputBytes: 4_096, outputIdleSeconds: 5),
        ]
        if !quiet {
            tasks.insert(TaskReport(id: "b2", sessionId: "s-atlas", sessionName: "Atlas", cwd: "/Users/me/Projects/atlas",
                                    tool: "Bash", label: "make e2e", startedAt: now - 4_300, ageSeconds: 4_300,
                                    state: .stuck, outputPath: "/tmp/tasks/b2.output", outputBytes: 81_920,
                                    outputIdleSeconds: 2_520), at: 0)
        }
        func past(_ id: String, _ cwd: String, ago: Double, _ flags: [HealthFlag]) -> SessionHealth {
            SessionHealth(sessionId: id, cwd: cwd, live: false, lastActivity: now - ago, activeSeconds: 40_000,
                          tokens: TokenTotals(input: 1_000, cacheRead: 90_000_000, cacheCreation: 4_000_000, output: 300_000),
                          maxContextTokens: 646_000, compactions: 3, subagentCount: 18, flags: flags,
                          transcriptPath: "/Users/me/.claude/projects/\(id).jsonl")
        }
        var health = lives.filter { !$0.flags.isEmpty }.map {
            SessionHealth(sessionId: $0.sessionId, cwd: $0.cwd, live: true, lastActivity: $0.lastActivity,
                          activeSeconds: $0.activeSeconds ?? 0, tokens: TokenTotals(input: 500, cacheRead: 40_000_000, output: 200_000),
                          maxContextTokens: $0.maxContextTokens ?? 0, compactions: $0.compactions ?? 0,
                          subagentCount: 4, flags: $0.flags, transcriptPath: $0.transcriptPath)
        }
        health += [
            past("s-mobile", "/Users/me/Projects/mobile/.claude/worktrees/onboarding", ago: 107_000, [churn]),
            past("s-perf", "/Users/me/Projects/shop/.claude/worktrees/perf", ago: 170_000,
                 [HealthFlag(kind: "long_session", detail: "20.0 h active"), churn]),
            past("s-demo", "/Users/me/Projects/blog/.claude/worktrees/demo-login", ago: 190_000,
                 [HealthFlag(kind: "subagent_heavy", detail: "118 subagents, 140M tokens")]),
        ]
        func wt(_ repo: String, _ name: String, size: Int64, age: Int, blockers: [String] = [],
                secrets: [String] = [], ahead: Int? = 0, dirty: Int = 0, live: Bool = false) -> WorktreeReport {
            WorktreeReport(path: "/Users/me/Projects/\(repo)/.claude/worktrees/\(name)", repo: repo, branch: "claude/\(name)",
                           headOnBranch: true, dirtyCount: dirty, upstream: "origin/claude/\(name)", ahead: ahead,
                           ignoredCount: secrets.count + 2, secretLikeIgnored: secrets, sizeBytes: size, ageDays: age,
                           liveSession: live, blockers: blockers)
        }
        let worktrees = [
            wt("admin", "gentle-hopper", size: 541_000_000, age: 39),
            wt("mail", "pricing-page", size: 219_000_000, age: 50),
            wt("shop", "numbers", size: 498_000_000, age: 2, blockers: ["live_session"], live: true),
            wt("mail", "eager-noether", size: 261_000_000, age: 49, blockers: ["unpushed_commits"], ahead: 3),
            wt("blog", "demo-login", size: 222_000_000, age: 31, blockers: ["secret_like_ignored_files"],
               secrets: [".env"]),
        ]
        func folder(_ name: String, cwd: String?, _ state: CwdState, size: Int64, sessions: Int) -> TranscriptFolder {
            TranscriptFolder(name: name, path: "/Users/me/.claude/projects/\(name)", cwd: cwd, cwdState: state,
                             isWorktree: cwd?.contains("/.claude/worktrees/") ?? false, sessionCount: sessions,
                             sizeBytes: size, lastModified: now - 3_000_000)
        }
        let folders = [
            folder("-Users-me-Projects-old-api", cwd: "/Users/me/Projects/old-api", .gone, size: 1_200_000_000, sessions: 31),
            folder("-Users-me-Projects-shop--claude-worktrees-gone", cwd: "/Users/me/Projects/shop/.claude/worktrees/gone",
                   .gone, size: 300_000_000, sessions: 4),
            folder("-Users-me-tmp-x", cwd: nil, .undetermined, size: 2_000_000, sessions: 1),
        ]
        let leftovers = Leftovers(worktrees: worktrees, worktreeBytes: worktrees.reduce(0) { $0 + $1.sizeBytes },
                                  safeWorktreeBytes: worktrees.filter(\.safeToRemove).reduce(0) { $0 + $1.sizeBytes },
                                  transcriptFolders: folders,
                                  goneFolderBytes: folders.filter { $0.cwdState == .gone }.reduce(0) { $0 + $1.sizeBytes })
        return Report(generatedAt: ISOTime.format(now), claudeDir: "/Users/me/.claude", windowDays: 14,
                      thresholds: Thresholds(), live: lives, staleSessionFiles: [], needsYou: needs,
                      backgroundTasks: tasks, health: health, leftovers: leftovers,
                      stats: ScanStats(transcriptsScanned: 733, bytesScanned: 5_554_948_575, bytesRead: 0, scanErrors: 0,
                                       openTasksInEndedSessions: 1, durationMs: 57))
    }
}
```

- [ ] **Step 6: Run the tests**

Run: `swift test --filter ReportPathTests 2>&1 | grep -E "error:|✘|Test run with"`
Expected: `✔ Test run with 2 tests in 1 suite passed`.

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"`
Expected: core 39 tests, UI 12 tests, all passed.

- [ ] **Step 7: Commit**

```bash
git add Package.swift scripts/make-app.sh Sources/SessionMonitorCore Tests/SessionMonitorCoreTests/ReportPathTests.swift
git commit -m "Add transcript paths to the report and sample reports; require macOS 15

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: Navigation types, formatting helpers, status line

**Files:**
- Create: `Sources/MonitorUI/Navigation.swift`, `Sources/MonitorUI/Attention.swift`
- Modify: `Sources/MonitorUI/Model.swift` (`Fmt`)
- Test: `Tests/MonitorUITests/AttentionTests.swift`

**Interfaces:**
- Produces:
  - `public enum SidebarSection: String, CaseIterable, Sendable { case sessions, tasks, health, worktrees, folders }` with `title: String`, `group: String`, `systemImage: String`.
  - `public struct Route: Equatable, Sendable { section: SidebarSection; selectedId: String?; chip: String? }` with `init(_ section:, selectedId: String? = nil, chip: String? = nil)`.
  - `Fmt.plural(_ n: Int, _ word: String) -> String`, `Fmt.tokens(_ n: Int) -> String`, `Fmt.elapsed(_ r: Report, now: Double) -> Double`.
  - `public struct StatusLine: Equatable { level: Level; title: String; subtitle: String? }`, `Level = loading | clear | waiting | stuck`, `init(_ r: Report?)`.

- [ ] **Step 1: Write the failing test**

Create `Tests/MonitorUITests/AttentionTests.swift`:

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct StatusLineTests {
    @Test func loading() {
        #expect(StatusLine(nil) == StatusLine(level: .loading, title: "Scanning transcripts…", subtitle: nil))
    }

    @Test func clearWithZeroOneAndSeveralLiveSessions() {
        #expect(StatusLine(report()).subtitle == "No live sessions")
        let one = StatusLine(report(live: [liveRow("a")]))
        #expect(one.level == .clear)
        #expect(one.title == "All clear")
        #expect(one.subtitle == "1 live session, nothing needs you")
        #expect(StatusLine(report(live: [liveRow("a"), liveRow("b")])).subtitle == "2 live sessions, nothing needs you")
    }

    @Test func waitingStuckAndBoth() {
        let w = StatusLine(report(live: [liveRow("a")], needs: [need("a", "waiting"), need("b", "idle")]))
        #expect(w == StatusLine(level: .waiting, title: "1 waiting", subtitle: "1 live session"))
        let s = StatusLine(report(tasks: [task("t1", .stuck), task("t2", .stuck), task("t3", .running)]))
        #expect(s.level == .stuck)
        #expect(s.title == "2 stuck")
        let b = StatusLine(report(needs: [need("a", "waiting")], tasks: [task("t1", .stuck)]))
        #expect(b.level == .stuck)
        #expect(b.title == "1 waiting · 1 stuck")
    }

    @Test func flaggedSessionsAndSafeWorktreesNeverChangeIt() {
        let r = SampleReports.clear(now: 10_000)
        #expect(StatusLine(r).level == .clear)
    }
}

@Suite struct FmtTests {
    @Test func pluralTokensAndElapsed() {
        #expect(Fmt.plural(1, "live session") == "1 live session")
        #expect(Fmt.plural(0, "worktree") == "0 worktrees")
        #expect(Fmt.tokens(999) == "999")
        #expect(Fmt.tokens(966_000) == "966K")
        #expect(Fmt.tokens(1_250_000) == "1.3M")
        #expect(Fmt.elapsed(report(at: 1000), now: 1090) == 90)
        #expect(Fmt.elapsed(report(at: 1000), now: 900) == 0)
    }
}

@Suite struct SidebarSectionTests {
    @Test func titlesAndGroups() {
        #expect(SidebarSection.allCases.map(\.title) == ["Sessions", "Background tasks", "Health", "Worktrees",
                                                         "Transcript folders"])
        #expect(SidebarSection.allCases.map(\.group) == ["Now", "Now", "History", "Cleanup", "Cleanup"])
        #expect(Route(.worktrees, chip: "safe") == Route(section: .worktrees, selectedId: nil, chip: "safe"))
    }
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter 'StatusLineTests|FmtTests|SidebarSectionTests' 2>&1 | grep -E "error:|Test run with" | head -5`
Expected: compile errors, `cannot find 'StatusLine' in scope`.

- [ ] **Step 3: Implement**

Create `Sources/MonitorUI/Navigation.swift`:

```swift
import Foundation

/// The window's sidebar sections. Not called `Section`, which would clash with `SwiftUI.Section`.
public enum SidebarSection: String, CaseIterable, Sendable {
    case sessions, tasks, health, worktrees, folders

    public var title: String {
        switch self {
        case .sessions: "Sessions"
        case .tasks: "Background tasks"
        case .health: "Health"
        case .worktrees: "Worktrees"
        case .folders: "Transcript folders"
        }
    }

    public var group: String {
        switch self {
        case .sessions, .tasks: "Now"
        case .health: "History"
        case .worktrees, .folders: "Cleanup"
        }
    }

    public var systemImage: String {
        switch self {
        case .sessions: "bubble.left.and.bubble.right"
        case .tasks: "terminal"
        case .health: "heart.text.square"
        case .worktrees: "arrow.triangle.branch"
        case .folders: "folder.badge.minus"
        }
    }
}

/// Where the window should go: a section, optionally a row and a chip.
public struct Route: Equatable, Sendable {
    public var section: SidebarSection
    public var selectedId: String?
    public var chip: String?

    public init(_ section: SidebarSection, selectedId: String? = nil, chip: String? = nil) {
        self.section = section; self.selectedId = selectedId; self.chip = chip
    }

    public init(section: SidebarSection, selectedId: String?, chip: String?) {
        self.init(section, selectedId: selectedId, chip: chip)
    }
}
```

In `Sources/MonitorUI/Model.swift`, add inside `public enum Fmt { ... }` (after `bytes`):

```swift
    public static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    /// 999, 966K, 1.3M
    public static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(n / 1_000)K" }
        return "\(n)"
    }

    /// Seconds since the report was generated (never negative). Ages in the report are as of
    /// `generatedAt`; adding this keeps them moving between scans.
    public static func elapsed(_ r: Report, now: Double) -> Double {
        max(0, now - (ISOTime.parse(r.generatedAt) ?? now))
    }
```

Create `Sources/MonitorUI/Attention.swift`:

```swift
import Foundation
import SessionMonitorCore

/// The popover's first line. Counts only sessions waiting on you and stuck tasks (the same
/// two numbers as the menu bar badge); optional rows never change it.
public struct StatusLine: Equatable {
    public enum Level: Equatable { case loading, clear, waiting, stuck }
    public var level: Level
    public var title: String
    public var subtitle: String?

    public init(level: Level, title: String, subtitle: String?) {
        self.level = level; self.title = title; self.subtitle = subtitle
    }

    public init(_ r: Report?) {
        guard let r else {
            self.init(level: .loading, title: "Scanning transcripts…", subtitle: nil)
            return
        }
        let waiting = r.needsYou.filter { $0.status == "waiting" }.count
        let stuck = r.backgroundTasks.filter { $0.state == .stuck }.count
        let live = r.live.count
        let lives = Fmt.plural(live, "live session")
        if waiting == 0 && stuck == 0 {
            self.init(level: .clear, title: "All clear",
                      subtitle: live == 0 ? "No live sessions" : "\(lives), nothing needs you")
            return
        }
        let parts = [waiting > 0 ? "\(waiting) waiting" : nil, stuck > 0 ? "\(stuck) stuck" : nil].compactMap { $0 }
        self.init(level: stuck > 0 ? .stuck : .waiting, title: parts.joined(separator: " · "), subtitle: lives)
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter 'StatusLineTests|FmtTests|SidebarSectionTests' 2>&1 | grep -E "error:|✘|Test run with"`
Expected: `✔ Test run with 6 tests in 3 suites passed`.

- [ ] **Step 5: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — expected all passed (core 39, UI 18).

```bash
git add Sources/MonitorUI Tests/MonitorUITests/AttentionTests.swift
git commit -m "Add sidebar sections, routes and the popover status line

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: Attention list (popover rows, optional kinds, limit, hint)

**Files:**
- Modify: `Sources/MonitorUI/Attention.swift`
- Test: `Tests/MonitorUITests/AttentionTests.swift` (append)

**Interfaces:**
- Consumes: `Route`, `SidebarSection`, `Fmt` (Task 2).
- Produces:
  - `public enum AttentionMode: String, CaseIterable, Sendable { case row, hint, hidden }` with `title: String` ("Row", "Hint line", "Hidden").
  - `public struct AttentionPrefs: Equatable, Sendable { var flagged: AttentionMode = .hidden; var safe: AttentionMode = .hidden }`.
  - `public struct AttentionItem: Identifiable, Equatable { enum Kind { waiting, stuck, flagged, safe, more }; id, kind, title, subtitle: String?, trailing: String?, monospaced: Bool, route: Route; var isOptional: Bool }`.
  - `public struct AttentionList: Equatable { rows: [AttentionItem]; hint: AttentionHint? }`, `public struct AttentionHint: Equatable { text: String; route: Route }`.
  - `public enum Attention { static func list(_ r: Report?, prefs: AttentionPrefs, now: Double, limit: Int = 5) -> AttentionList }`.
  - Routes use the row id formats `"\(pid)"` (sessions) and `"\(sessionId)/\(taskId)"` (tasks) (Task 4's `SessionRow.makeId(pid:)` and `TaskRow.makeId(sessionId:taskId:)` return exactly these).

- [ ] **Step 1: Write the failing test**

Append to `Tests/MonitorUITests/AttentionTests.swift`:

```swift
func flaggedHealth(_ id: String, live: Bool, kinds: [String]) -> SessionHealth {
    var h = health(id, live: live, last: 5)
    h.flags = kinds.map { HealthFlag(kind: $0, detail: "\($0) detail") }
    return h
}

func worktree(_ name: String, safe: Bool, size: Int64 = 100) -> WorktreeReport {
    WorktreeReport(path: "/p/\(name)", repo: "repo", branch: "b", headOnBranch: true, dirtyCount: 0, upstream: "o/b",
                   ahead: 0, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: size, ageDays: 3, liveSession: false,
                   blockers: safe ? [] : ["unpushed_commits"])
}

func leftovers(_ w: [WorktreeReport], folders: [TranscriptFolder] = []) -> Leftovers {
    Leftovers(worktrees: w, worktreeBytes: w.reduce(0) { $0 + $1.sizeBytes },
              safeWorktreeBytes: w.filter(\.safeToRemove).reduce(0) { $0 + $1.sizeBytes },
              transcriptFolders: folders,
              goneFolderBytes: folders.filter { $0.cwdState == .gone }.reduce(0) { $0 + $1.sizeBytes })
}

@Suite struct AttentionListTests {
    var all: Report {
        var live = liveRow("L")
        live.pid = 42
        return report(live: [live], needs: [need("a", "waiting", wait: 240), need("b", "idle")],
                      tasks: [task("t1", .stuck), task("t2", .running), task("t3", .unknown)],
                      health: [flaggedHealth("L", live: true, kinds: ["context_bloat", "compaction_churn", "long_session"]),
                               flaggedHealth("P", live: false, kinds: ["long_session"]),
                               flaggedHealth("S", live: true, kinds: ["stuck_task"])],
                      leftovers: leftovers([worktree("w1", safe: true, size: 2_000), worktree("w2", safe: false)]))
    }

    @Test func defaultsShowOnlyWaitingAndStuck() {
        let l = Attention.list(all, prefs: AttentionPrefs(), now: 1000)
        #expect(l.rows.map(\.kind) == [.waiting, .stuck])
        #expect(l.hint == nil)
        let w = l.rows[0]
        #expect(w.title == "a")
        #expect(w.subtitle == "input needed · /r")
        #expect(w.trailing == "4m")
        #expect(w.route == Route(.sessions, selectedId: "1"))
        let s = l.rows[1]
        #expect(s.title == "make")
        #expect(s.monospaced)
        #expect(s.subtitle == "no output file · n")
        #expect(s.route == Route(.tasks, selectedId: "s/t1"))
    }

    @Test func optionalKindsAsRows() {
        let l = Attention.list(all, prefs: AttentionPrefs(flagged: .row, safe: .row), now: 1000)
        #expect(l.rows.map(\.kind) == [.waiting, .stuck, .flagged, .safe])
        let f = l.rows[2]
        #expect(f.title == "/r")
        #expect(f.subtitle == "context_bloat detail · compaction_churn detail")
        #expect(f.trailing == "live")
        #expect(f.route == Route(.sessions, selectedId: "42"))
        #expect(f.isOptional)
        let safe = l.rows[3]
        #expect(safe.title == "1 worktree safe to remove")
        #expect(safe.route == Route(.worktrees, chip: "safe"))
    }

    @Test func optionalKindsAsHint() {
        let l = Attention.list(all, prefs: AttentionPrefs(flagged: .hint, safe: .hint), now: 1000)
        #expect(l.rows.map(\.kind) == [.waiting, .stuck])
        #expect(l.hint == AttentionHint(text: "1 live session flagged · \(Fmt.bytes(2_000)) safe to remove",
                                        route: Route(.sessions)))
        let onlySafe = Attention.list(all, prefs: AttentionPrefs(flagged: .hidden, safe: .hint), now: 1000)
        #expect(onlySafe.hint?.route == Route(.worktrees, chip: "safe"))
    }

    @Test func zeroKindsAndUnscannedLeftoversAreOmitted() {
        var r = report(live: [liveRow("x")])
        #expect(Attention.list(r, prefs: AttentionPrefs(flagged: .row, safe: .row), now: 1000).rows.isEmpty)
        r.leftovers = leftovers([worktree("w2", safe: false)])
        let l = Attention.list(r, prefs: AttentionPrefs(flagged: .hint, safe: .hint), now: 1000)
        #expect(l.rows.isEmpty)
        #expect(l.hint == nil)
        #expect(Attention.list(nil, prefs: AttentionPrefs(), now: 0) == AttentionList(rows: [], hint: nil))
    }

    @Test func limitShowsFourAndAMoreRow() {
        let needs = (1...6).map { need("w\($0)", "waiting", wait: Double(100 * $0)) }
        let l = Attention.list(report(needs: needs), prefs: AttentionPrefs(), now: 1000)
        #expect(l.rows.count == 5)
        #expect(l.rows.last?.kind == .more)
        #expect(l.rows.last?.title == "2 more in the window")
        #expect(l.rows.last?.route == Route(.sessions))
        let five = Attention.list(report(needs: Array(needs.prefix(5))), prefs: AttentionPrefs(), now: 1000)
        #expect(five.rows.map(\.kind) == Array(repeating: .waiting, count: 5))
    }

    @Test func agesMoveWithTimeSinceTheScan() {
        let l = Attention.list(report(needs: [need("a", "waiting", wait: 60)], at: 1000), prefs: AttentionPrefs(), now: 1120)
        #expect(l.rows.first?.trailing == "3m")
    }
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter AttentionListTests 2>&1 | grep -E "error:|Test run with" | head -5`
Expected: compile error `cannot find 'Attention' in scope`.

- [ ] **Step 3: Implement**

Append to `Sources/MonitorUI/Attention.swift`:

```swift
/// How an optional popover kind is shown.
public enum AttentionMode: String, CaseIterable, Sendable {
    case row, hint, hidden
    public var title: String {
        switch self {
        case .row: "Row"
        case .hint: "Hint line"
        case .hidden: "Hidden"
        }
    }
}

public struct AttentionPrefs: Equatable, Sendable {
    public var flagged: AttentionMode
    public var safe: AttentionMode
    public init(flagged: AttentionMode = .hidden, safe: AttentionMode = .hidden) {
        self.flagged = flagged; self.safe = safe
    }
}

public struct AttentionItem: Identifiable, Equatable {
    public enum Kind: Equatable { case waiting, stuck, flagged, safe, more }
    public var id: String
    public var kind: Kind
    public var title: String
    public var subtitle: String?
    public var trailing: String?
    public var monospaced = false
    public var route: Route
    /// Rows of the optional kinds sit under a "For later" label.
    public var isOptional: Bool { kind == .flagged || kind == .safe }
}

public struct AttentionHint: Equatable {
    public var text: String
    public var route: Route
}

public struct AttentionList: Equatable {
    public var rows: [AttentionItem]
    public var hint: AttentionHint?
}

public enum Attention {
    public static func list(_ r: Report?, prefs: AttentionPrefs, now: Double, limit: Int = 5) -> AttentionList {
        guard let r else { return AttentionList(rows: [], hint: nil) }
        let dt = Fmt.elapsed(r, now: now)
        var items: [AttentionItem] = []

        for n in r.needsYou where n.status == "waiting" {
            items.append(AttentionItem(
                id: "w:\(n.sessionId)", kind: .waiting, title: n.name ?? n.sessionId,
                subtitle: [n.reason, Fmt.path(n.cwd)].joined(separator: " · "),
                trailing: Fmt.duration(n.waitSeconds.map { $0 + dt }),
                route: Route(.sessions, selectedId: "\(n.pid)")))
        }
        for t in r.backgroundTasks where t.state == .stuck {
            let idle = t.outputIdleSeconds.map { "output idle \(Fmt.duration($0 + dt))" } ?? "no output file"
            items.append(AttentionItem(
                id: "t:\(t.sessionId)/\(t.id)", kind: .stuck, title: t.label.isEmpty ? t.tool : t.label,
                subtitle: "\(idle) · \(t.sessionName ?? Fmt.path(t.cwd))",
                trailing: Fmt.duration(t.ageSeconds.map { $0 + dt }), monospaced: true,
                route: Route(.tasks, selectedId: "\(t.sessionId)/\(t.id)")))
        }

        let pidById = Dictionary(r.live.map { ($0.sessionId, $0.pid) }, uniquingKeysWith: { a, _ in a })
        let flagged = r.health.filter { h in h.live && h.flags.contains { $0.kind != "stuck_task" } }
        let flaggedItems = flagged.map { h -> AttentionItem in
            let route = pidById[h.sessionId].map { Route(.sessions, selectedId: "\($0)") }
                ?? Route(.health, selectedId: h.sessionId)
            return AttentionItem(
                id: "f:\(h.sessionId)", kind: .flagged, title: Fmt.path(h.cwd),
                subtitle: h.flags.filter { $0.kind != "stuck_task" }.prefix(2).map(\.detail).joined(separator: " · "),
                trailing: "live", route: route)
        }
        let safe = r.leftovers?.worktrees.filter(\.safeToRemove) ?? []
        let safeBytes = r.leftovers?.safeWorktreeBytes ?? 0
        let safeItem = safe.isEmpty ? nil : AttentionItem(
            id: "safe", kind: .safe, title: "\(Fmt.plural(safe.count, "worktree")) safe to remove",
            trailing: Fmt.bytes(safeBytes), route: Route(.worktrees, chip: "safe"))

        if prefs.flagged == .row { items += flaggedItems }
        if prefs.safe == .row, let safeItem { items.append(safeItem) }

        var hintParts: [(String, Route)] = []
        if prefs.flagged == .hint, !flagged.isEmpty {
            hintParts.append(("\(Fmt.plural(flagged.count, "live session")) flagged", Route(.sessions)))
        }
        if prefs.safe == .hint, safeItem != nil {
            hintParts.append(("\(Fmt.bytes(safeBytes)) safe to remove", Route(.worktrees, chip: "safe")))
        }
        let hint = hintParts.first.map { AttentionHint(text: hintParts.map(\.0).joined(separator: " · "), route: $0.1) }

        if items.count > limit {
            let shown = Array(items.prefix(limit - 1))
            let firstHidden = items[limit - 1]
            let more = AttentionItem(id: "more", kind: .more, title: "\(items.count - shown.count) more in the window",
                                     route: Route(firstHidden.route.section))
            items = shown + [more]
        }
        return AttentionList(rows: items, hint: hint)
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `swift test --filter AttentionListTests 2>&1 | grep -E "error:|✘|Test run with"`
Expected: `✔ Test run with 6 tests in 1 suite passed`.

- [ ] **Step 5: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed (UI 24).

```bash
git add Sources/MonitorUI/Attention.swift Tests/MonitorUITests/AttentionTests.swift
git commit -m "Build the popover attention list with configurable optional kinds

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Sorting, filtering, and session and task rows

**Files:**
- Create: `Sources/MonitorUI/Sorting.swift`, `Sources/MonitorUI/Rows.swift`
- Test: `Tests/MonitorUITests/RowsTests.swift`

**Interfaces:**
- Consumes: `Fmt` (Task 2).
- Produces:
  - `public enum SortValue: Comparable, Sendable { case number(Double), text(String) }`.
  - `public protocol SortableRow { associatedtype Column: Hashable & Sendable; func sortValue(_ c: Column) -> SortValue? }`.
  - `public struct ColumnComparator<Row: SortableRow>: SortComparator` with `init(_ column: Row.Column, order: SortOrder = .forward)`; nil values always last.
  - `public protocol FilterableRow { var searchText: [String] { get } }` + `func matches(_ filter: String) -> Bool`.
  - `public struct Fact: Equatable, Identifiable { label: String; value: String; id = label }`.
  - `public enum RowAction: Equatable, Identifiable { case reveal(String, path: String), copy(String, text: String) }` with `title: String`, `id: String`.
  - `public struct SessionRow: Identifiable, Equatable, SortableRow, FilterableRow` (`Column = session | status | statusAge | context | flags`), `static func makeId(pid: Int32) -> String`, `static let defaultOrder: [ColumnComparator<SessionRow>]`, `facts: [Fact]`, `actions: [RowAction]`, display strings `forText`, `contextText`, `flagsText`.
  - `public struct TaskRow` likewise (`Column = command | session | state | age | outputIdle`), `static func makeId(sessionId:taskId:) -> String`.
  - `public enum Rows { static func sessions(_ r: Report, now: Double) -> [SessionRow]; static func tasks(_ r: Report, now: Double) -> [TaskRow] }`.

- [ ] **Step 1: Write the failing test**

Create `Tests/MonitorUITests/RowsTests.swift`:

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

func session(_ pid: Int32, _ status: String, age: Double?, context: Int? = nil, name: String? = nil,
             flags: [String] = []) -> LiveSessionReport {
    var s = liveRow("s\(pid)")
    s.pid = pid
    s.name = name ?? "s\(pid)"
    s.status = status
    s.statusAgeSeconds = age
    s.maxContextTokens = context
    s.flags = flags.map { HealthFlag(kind: $0, detail: "\($0) detail") }
    return s
}

@Suite struct SessionRowsTests {
    @Test func defaultOrderIsWaitingBusyIdleThenLongestFirst() {
        let r = report(live: [session(1, "idle", age: 50), session(2, "busy", age: 10), session(3, "waiting", age: 5),
                              session(4, "idle", age: 500), session(5, "waiting", age: 90)])
        let rows = Rows.sessions(r, now: 1000).sorted(using: SessionRow.defaultOrder)
        #expect(rows.map(\.pid) == [5, 3, 2, 4, 1])
        #expect(rows.first?.id == SessionRow.makeId(pid: 5))
    }

    @Test func missingValuesSortLastInBothDirections() {
        let rows = Rows.sessions(report(live: [session(1, "idle", age: nil, context: 10),
                                               session(2, "idle", age: 5, context: nil),
                                               session(3, "idle", age: 9, context: 20)]), now: 1000)
        let up = rows.sorted(using: [ColumnComparator<SessionRow>(.context)])
        let down = rows.sorted(using: [ColumnComparator<SessionRow>(.context, order: .reverse)])
        #expect(up.map(\.pid) == [1, 3, 2])
        #expect(down.map(\.pid) == [3, 1, 2])
    }

    @Test func displayStringsFilterAndFacts() {
        let s = session(7, "waiting", age: 240, context: 966_000, name: "Box", flags: ["context_bloat"])
        let row = Rows.sessions(report(live: [s]), now: 1060)[0]
        #expect(row.forText == "5m")
        #expect(row.contextText == "966K")
        #expect(row.flagsText == "1")
        #expect(row.matches("966k"))
        #expect(row.matches("box"))
        #expect(!row.matches("nothing"))
        #expect(row.matches(""))
        #expect(row.facts.map(\.label) == ["Status", "Status age", "Max context", "Open tasks", "Flags"])
        #expect(row.actions == [.copy("Copy session id", text: "s7")]) // liveRow has no transcript path
    }

    @Test func revealTranscriptWhenThePathIsKnown() {
        var s = session(8, "idle", age: 1)
        s.transcriptPath = "/t/s8.jsonl"
        let row = Rows.sessions(report(live: [s]), now: 1000)[0]
        #expect(row.actions == [.reveal("Reveal transcript", path: "/t/s8.jsonl"), .copy("Copy session id", text: "s8")])
    }
}

@Suite struct TaskRowsTests {
    @Test func idsAreUniqueAcrossSessionsAndOrderIsStuckRunningUnknown() {
        var a = task("b1", .running); a.sessionId = "A"; a.ageSeconds = 10
        var b = task("b1", .stuck); b.sessionId = "B"; b.ageSeconds = 5
        var c = task("b2", .unknown); c.sessionId = "A"; c.ageSeconds = 50
        var d = task("b3", .running); d.sessionId = "A"; d.ageSeconds = 99
        let rows = Rows.tasks(report(tasks: [a, b, c, d]), now: 1000).sorted(using: TaskRow.defaultOrder)
        #expect(rows.map(\.id) == ["B/b1", "A/b3", "A/b1", "A/b2"])
        #expect(Set(rows.map(\.id)).count == 4)
        #expect(TaskRow.makeId(sessionId: "B", taskId: "b1") == "B/b1")
    }

    @Test func commandFallsBackToToolAndOutputActions() {
        var t = task("b1", .stuck)
        t.label = ""
        t.tool = "Agent"
        t.outputPath = "/tmp/o"
        t.outputIdleSeconds = 120
        let row = Rows.tasks(report(tasks: [t]), now: 1000)[0]
        #expect(row.command == "Agent")
        #expect(row.outputIdleText == "2m")
        #expect(row.actions == [.reveal("Reveal output file", path: "/tmp/o"), .copy("Copy task id", text: "b1")])
        #expect(row.facts.first == Fact(label: "Command", value: "Agent"))
    }
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter 'SessionRowsTests|TaskRowsTests' 2>&1 | grep -E "error:|Test run with" | head -5`
Expected: compile error `cannot find 'Rows' in scope`.

- [ ] **Step 3: Implement sorting and filtering**

Create `Sources/MonitorUI/Sorting.swift`:

```swift
import Foundation

public enum SortValue: Comparable, Sendable {
    case number(Double)
    case text(String)
}

/// A table row that can say what to sort by for each of its columns (nil = missing).
public protocol SortableRow {
    associatedtype Column: Hashable & Sendable
    func sortValue(_ column: Column) -> SortValue?
}

/// Sorts by one column. Missing values go last whichever way the column is sorted.
public struct ColumnComparator<Row: SortableRow>: SortComparator {
    public var column: Row.Column
    public var order: SortOrder

    public init(_ column: Row.Column, order: SortOrder = .forward) {
        self.column = column; self.order = order
    }

    public func compare(_ a: Row, _ b: Row) -> ComparisonResult {
        switch (a.sortValue(column), b.sortValue(column)) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (x?, y?):
            if x == y { return .orderedSame }
            let forward: ComparisonResult = x < y ? .orderedAscending : .orderedDescending
            if order == .forward { return forward }
            return forward == .orderedAscending ? .orderedDescending : .orderedAscending
        }
    }
}

/// A row whose displayed strings can be filtered.
public protocol FilterableRow {
    var searchText: [String] { get }
}

extension FilterableRow {
    /// Case-insensitive substring match against the row's displayed strings; "" matches all.
    public func matches(_ filter: String) -> Bool {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty || searchText.contains { $0.localizedCaseInsensitiveContains(f) }
    }
}
```

- [ ] **Step 4: Implement session and task rows**

Create `Sources/MonitorUI/Rows.swift`:

```swift
import Foundation
import SessionMonitorCore

public struct Fact: Equatable, Identifiable, Sendable {
    public var label: String
    public var value: String
    public var id: String { label }
    public init(label: String, value: String) { self.label = label; self.value = value }
}

/// What the detail pane offers. Read-only: reveal in Finder or copy to the clipboard.
public enum RowAction: Equatable, Identifiable, Sendable {
    case reveal(String, path: String)
    case copy(String, text: String)

    public var title: String {
        switch self {
        case let .reveal(t, _), let .copy(t, _): t
        }
    }
    public var id: String { title }
}

/// Facts with absent values left out.
func facts(_ pairs: [(String, String?)]) -> [Fact] {
    pairs.compactMap { p in p.1.map { Fact(label: p.0, value: $0) } }
}

func date(_ t: Double?) -> String? {
    t.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened) }
}

public struct SessionRow: Identifiable, Equatable, SortableRow, FilterableRow {
    public enum Column: Hashable, Sendable { case session, status, statusAge, context, flags }

    public static func makeId(pid: Int32) -> String { "\(pid)" }
    public static let defaultOrder = [ColumnComparator<SessionRow>(.status),
                                      ColumnComparator<SessionRow>(.statusAge, order: .reverse)]

    public var id: String
    public var pid: Int32
    public var sessionId: String
    public var title: String
    public var folder: String
    public var status: String
    public var waitingFor: String?
    public var statusAge: Double?
    public var startedAt: Double?
    public var activeSeconds: Double?
    public var maxContext: Int?
    public var compactions: Int?
    public var openTasks: Int
    public var flags: [HealthFlag]
    public var transcriptPath: String?

    var statusRank: Double {
        switch status {
        case "waiting": 0
        case "busy": 1
        case "idle": 2
        default: 3
        }
    }

    public var forText: String { Fmt.duration(statusAge) }
    public var contextText: String { maxContext.map(Fmt.tokens) ?? "–" }
    public var flagsText: String { flags.isEmpty ? "" : "\(flags.count)" }

    public func sortValue(_ c: Column) -> SortValue? {
        switch c {
        case .session: .text(title.lowercased())
        case .status: .number(statusRank)
        case .statusAge: statusAge.map { .number($0) }
        case .context: maxContext.map { .number(Double($0)) }
        case .flags: .number(Double(flags.count))
        }
    }

    public var searchText: [String] { [title, folder, status, forText, contextText, flagsText] }

    public var facts: [Fact] {
        MonitorUI.facts([
            ("Status", status), ("Waiting for", waitingFor), ("Status age", statusAge.map { Fmt.duration($0) }),
            ("Started", date(startedAt)), ("Active time", activeSeconds.map { Fmt.duration($0) }),
            ("Max context", maxContext.map(Fmt.tokens)), ("Compactions", compactions.map { "\($0)" }),
            ("Open tasks", "\(openTasks)"),
            ("Flags", flags.isEmpty ? nil : flags.map(\.detail).joined(separator: "\n")),
        ])
    }

    public var actions: [RowAction] {
        (transcriptPath.map { [RowAction.reveal("Reveal transcript", path: $0)] } ?? [])
            + [.copy("Copy session id", text: sessionId)]
    }
}

public struct TaskRow: Identifiable, Equatable, SortableRow, FilterableRow {
    public enum Column: Hashable, Sendable { case command, session, state, age, outputIdle }

    public static func makeId(sessionId: String, taskId: String) -> String { "\(sessionId)/\(taskId)" }
    public static let defaultOrder = [ColumnComparator<TaskRow>(.state),
                                      ColumnComparator<TaskRow>(.age, order: .reverse)]

    public var id: String
    public var taskId: String
    public var command: String
    public var tool: String
    public var session: String
    public var state: TaskState
    public var startedAt: Double?
    public var age: Double?
    public var outputPath: String?
    public var outputBytes: Int64?
    public var outputIdle: Double?

    var stateRank: Double {
        switch state {
        case .stuck: 0
        case .running: 1
        case .unknown: 2
        case .sessionEnded: 3
        }
    }

    public var ageText: String { Fmt.duration(age) }
    public var outputIdleText: String { outputIdle.map { Fmt.duration($0) } ?? "–" }

    public func sortValue(_ c: Column) -> SortValue? {
        switch c {
        case .command: .text(command.lowercased())
        case .session: .text(session.lowercased())
        case .state: .number(stateRank)
        case .age: age.map { .number($0) }
        case .outputIdle: outputIdle.map { .number($0) }
        }
    }

    public var searchText: [String] { [command, session, state.rawValue, ageText, outputIdleText] }

    public var facts: [Fact] {
        MonitorUI.facts([
            ("Command", command), ("Tool", tool), ("Session", session), ("Started", date(startedAt)),
            ("State", state.rawValue), ("Output size", outputBytes.map { Fmt.bytes($0) }),
            ("Output idle", outputIdle.map { Fmt.duration($0) }),
        ])
    }

    public var actions: [RowAction] {
        (outputPath.map { [RowAction.reveal("Reveal output file", path: $0)] } ?? [])
            + [.copy("Copy task id", text: taskId)]
    }
}

public enum Rows {
    public static func sessions(_ r: Report, now: Double) -> [SessionRow] {
        let dt = Fmt.elapsed(r, now: now)
        return r.live.map { s in
            SessionRow(id: SessionRow.makeId(pid: s.pid), pid: s.pid, sessionId: s.sessionId,
                       title: s.name ?? s.sessionId, folder: Fmt.path(s.cwd), status: s.status ?? "?",
                       waitingFor: s.waitingFor, statusAge: s.statusAgeSeconds.map { $0 + dt },
                       startedAt: s.startedAt, activeSeconds: s.activeSeconds, maxContext: s.maxContextTokens,
                       compactions: s.compactions, openTasks: s.openBackgroundTasks, flags: s.flags,
                       transcriptPath: s.transcriptPath)
        }
    }

    public static func tasks(_ r: Report, now: Double) -> [TaskRow] {
        let dt = Fmt.elapsed(r, now: now)
        return r.backgroundTasks.map { t in
            TaskRow(id: TaskRow.makeId(sessionId: t.sessionId, taskId: t.id), taskId: t.id,
                    command: t.label.isEmpty ? t.tool : t.label, tool: t.tool,
                    session: t.sessionName ?? Fmt.path(t.cwd), state: t.state, startedAt: t.startedAt,
                    age: t.ageSeconds.map { $0 + dt }, outputPath: t.outputPath, outputBytes: t.outputBytes,
                    outputIdle: t.outputIdleSeconds.map { $0 + dt })
        }
    }
}
```

`facts` computed properties call the free function as `MonitorUI.facts([...])`: the property name shadows it, so it needs the module qualifier.


- [ ] **Step 5: Run the tests**

Run: `swift test --filter 'SessionRowsTests|TaskRowsTests' 2>&1 | grep -E "error:|✘|Test run with"`
Expected: `✔ Test run with 6 tests in 2 suites passed`.
If `rows.facts.map(\.label)` differs, check `liveRow` defaults: `statusAge` 240+60, `maxContext` set, `startedAt`/`activeSeconds`/`compactions` nil, so labels are Status, Status age, Max context, Open tasks, Flags (no "Waiting for" because `waitingFor` is nil).

- [ ] **Step 6: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed (UI 30).

```bash
git add Sources/MonitorUI/Sorting.swift Sources/MonitorUI/Rows.swift Tests/MonitorUITests/RowsTests.swift
git commit -m "Add sortable, filterable session and task rows

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: Health, worktree and folder rows, chips, resume command

**Files:**
- Modify: `Sources/MonitorUI/Rows.swift`, `Sources/MonitorUI/Sorting.swift`
- Test: `Tests/MonitorUITests/RowsTests.swift` (append)

**Interfaces:**
- Consumes: Task 4 types.
- Produces:
  - `public struct Chip: Identifiable, Equatable { id: String; title: String; count: Int }`; `public protocol ChipRow { func inChip(_ id: String) -> Bool }` (`"all"` always true, implemented in an extension wrapper `func shown(in chip: String) -> Bool`).
  - `public enum Resume { static func command(sessionId: String, cwd: String?) -> String? }`.
  - `HealthRow` (`Column = folder | live | lastActivity | flags`), `WorktreeRow` (`Column = worktree | status | size | modified`), `FolderRow` (`Column = folder | state | size | modified`), each `Identifiable, Equatable, SortableRow, FilterableRow, ChipRow` with `defaultOrder`, `facts`, `actions`.
  - `Rows.health(_:now:)`, `Rows.worktrees(_:)`, `Rows.folders(_:)`; `Chips.health(_ rows: [HealthRow]) -> [Chip]`, `Chips.worktrees(_:)`, `Chips.folders(_:)`.

- [ ] **Step 1: Write the failing test**

Append to `Tests/MonitorUITests/RowsTests.swift`:

```swift
func folderEntry(_ name: String, _ state: CwdState, size: Int64, cwd: String? = nil) -> TranscriptFolder {
    TranscriptFolder(name: name, path: "/c/projects/\(name)", cwd: cwd, cwdState: state, isWorktree: false,
                     sessionCount: 2, sizeBytes: size, lastModified: 500)
}

@Suite struct ResumeTests {
    @Test func quotesTheFolderAndNeedsOne() {
        #expect(Resume.command(sessionId: "abc", cwd: "/Users/me/my 'proj'")
                == #"cd '/Users/me/my '\''proj'\''' && claude --resume abc"#)
        #expect(Resume.command(sessionId: "abc", cwd: nil) == nil)
        #expect(Resume.command(sessionId: "abc", cwd: "") == nil)
    }
}

@Suite struct HealthRowsTests {
    @Test func liveFirstThenRecentResumeOnlyForPastSessions() {
        var past = health("P", live: false, last: 50)
        past.transcriptPath = "/t/P.jsonl"
        let rows = Rows.health(report(health: [health("A", live: false, last: 90), past, health("L", live: true, last: 10)]),
                               now: 1000).sorted(using: HealthRow.defaultOrder)
        #expect(rows.map(\.id) == ["L", "A", "P"])
        let p = rows.first { $0.id == "P" }!
        #expect(p.actions == [.reveal("Reveal transcript", path: "/t/P.jsonl"), .copy("Copy session id", text: "P"),
                              .copy("Copy resume command", text: "cd '/r' && claude --resume P")])
        let l = rows.first { $0.id == "L" }!
        #expect(!l.actions.contains { $0.title == "Copy resume command" })
    }

    @Test func duplicateSessionIdsKeepTheFirst() {
        let rows = Rows.health(report(health: [health("A", live: true, last: 9), health("A", live: false, last: 1)]), now: 1000)
        #expect(rows.count == 1)
        #expect(rows[0].live)
    }

    @Test func chipsPerFlagKind() {
        var h = health("A", live: false, last: 1)
        h.flags = [HealthFlag(kind: "context_bloat", detail: "x"), HealthFlag(kind: "long_session", detail: "y")]
        let rows = Rows.health(report(health: [h, health("B", live: false, last: 2)]), now: 1000)
        #expect(Chips.health(rows) == [Chip(id: "all", title: "All", count: 2),
                                       Chip(id: "context_bloat", title: "Context bloat", count: 1),
                                       Chip(id: "long_session", title: "Long session", count: 2)])
        #expect(rows.filter { $0.shown(in: "context_bloat") }.map(\.id) == ["A"])
    }
}

@Suite struct WorktreeRowsTests {
    @Test func largestFirstStatusChipsAndFacts() {
        var broken = worktree("w3", safe: false, size: 50)
        broken.blockers = ["git_error"]
        let rows = Rows.worktrees(report(leftovers: leftovers([worktree("w1", safe: true, size: 10),
                                                              worktree("w2", safe: false, size: 900), broken])))
            .sorted(using: WorktreeRow.defaultOrder)
        #expect(rows.map(\.id) == ["/p/w2", "/p/w3", "/p/w1"])
        #expect(rows.map(\.status) == ["unpushed commits", "git error", "safe"])
        #expect(Chips.worktrees(rows) == [Chip(id: "all", title: "All", count: 3), Chip(id: "safe", title: "Safe", count: 1),
                                          Chip(id: "blocked", title: "Blocked", count: 2)])
        #expect(rows.filter { $0.shown(in: "safe") }.map(\.id) == ["/p/w1"])
        let gitError = rows[1]
        #expect(!gitError.facts.contains { $0.label == "Uncommitted" || $0.label == "Branch" })
        #expect(gitError.facts.contains(Fact(label: "Git", value: "git error")))
        #expect(rows[0].actions == [.reveal("Reveal in Finder", path: "/p/w2"), .copy("Copy path", text: "/p/w2")])
        #expect(rows[0].matches("unpushed"))
        #expect(Rows.worktrees(report()).isEmpty)
    }
}

@Suite struct FolderRowsTests {
    @Test func stateColumnChipsAndTitles() {
        let rows = Rows.folders(report(leftovers: leftovers([], folders: [
            folderEntry("-a", .gone, size: 5, cwd: "/Users/me/a"), folderEntry("-b", .undetermined, size: 9),
        ]))).sorted(using: FolderRow.defaultOrder)
        #expect(rows.map(\.title) == ["-b", "/Users/me/a"]) // cwd, else the folder name
        #expect(rows.map(\.state) == ["undetermined", "gone"])
        #expect(Chips.folders(rows) == [Chip(id: "all", title: "All", count: 2), Chip(id: "gone", title: "Gone", count: 1),
                                        Chip(id: "undetermined", title: "Undetermined", count: 1)])
        let onlyGone = Rows.folders(report(leftovers: leftovers([], folders: [folderEntry("-a", .gone, size: 5)])))
        #expect(Chips.folders(onlyGone).map(\.id) == ["all", "gone"])
        #expect(rows[1].actions == [.reveal("Reveal in Finder", path: "/c/projects/-a")])
    }
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter 'ResumeTests|HealthRowsTests|WorktreeRowsTests|FolderRowsTests' 2>&1 | grep -E "error:|Test run with" | head -5`
Expected: compile error `cannot find 'Resume' in scope`.

- [ ] **Step 3: Implement chips**

Append to `Sources/MonitorUI/Sorting.swift`:

```swift
public struct Chip: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var count: Int
    public init(id: String, title: String, count: Int) { self.id = id; self.title = title; self.count = count }
}

/// A row that belongs to some chips. "all" holds every row.
public protocol ChipRow {
    func inChip(_ id: String) -> Bool
}

extension ChipRow {
    public func shown(in chip: String) -> Bool { chip == "all" || inChip(chip) }
}
```

- [ ] **Step 4: Implement the rows**

Append to `Sources/MonitorUI/Rows.swift`:

```swift
public enum Resume {
    /// `cd '<cwd>' && claude --resume <id>`, with the folder single-quoted. nil without a folder.
    public static func command(sessionId: String, cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let quoted = "'" + cwd.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return "cd \(quoted) && claude --resume \(sessionId)"
    }
}

/// "context_bloat" → "Context bloat"
func kindTitle(_ kind: String) -> String {
    let words = kind.replacingOccurrences(of: "_", with: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
}

public struct HealthRow: Identifiable, Equatable, SortableRow, FilterableRow, ChipRow {
    public enum Column: Hashable, Sendable { case folder, live, lastActivity, flags }
    public static let defaultOrder = [ColumnComparator<HealthRow>(.live),
                                      ColumnComparator<HealthRow>(.lastActivity, order: .reverse)]

    public var id: String
    public var cwd: String?
    public var folder: String
    public var live: Bool
    public var lastActivity: Double?
    public var activeSeconds: Double
    public var tokens: TokenTotals
    public var subagents: Int
    public var flags: [HealthFlag]
    public var transcriptPath: String?
    var now: Double

    public var lastActivityText: String { lastActivity.map { Fmt.duration(now - $0) + " ago" } ?? "–" }
    public var flagsText: String { flags.map(\.detail).joined(separator: " · ") }

    public func sortValue(_ c: Column) -> SortValue? {
        switch c {
        case .folder: .text(folder.lowercased())
        case .live: .number(live ? 0 : 1)
        case .lastActivity: lastActivity.map { .number($0) }
        case .flags: .number(Double(flags.count))
        }
    }

    public var searchText: [String] { [folder, live ? "live" : "", lastActivityText, flagsText] }
    public func inChip(_ id: String) -> Bool { flags.contains { $0.kind == id } }

    public var facts: [Fact] {
        MonitorUI.facts([
            ("Folder", cwd), ("Live", live ? "yes" : "no"), ("Last activity", date(lastActivity)),
            ("Active time", Fmt.duration(activeSeconds)), ("Tokens", Fmt.tokens(tokens.total)),
            ("Subagents", subagents > 0 ? "\(subagents)" : nil),
            ("Flags", flags.map(\.detail).joined(separator: "\n")),
        ])
    }

    public var actions: [RowAction] {
        var a = transcriptPath.map { [RowAction.reveal("Reveal transcript", path: $0)] } ?? []
        a.append(.copy("Copy session id", text: id))
        if !live, let cmd = Resume.command(sessionId: id, cwd: cwd) { a.append(.copy("Copy resume command", text: cmd)) }
        return a
    }
}

public struct WorktreeRow: Identifiable, Equatable, SortableRow, FilterableRow, ChipRow {
    public enum Column: Hashable, Sendable { case worktree, status, size, modified }
    public static let defaultOrder = [ColumnComparator<WorktreeRow>(.size, order: .reverse)]

    public var id: String
    public var title: String
    public var repo: String
    public var branch: String?
    public var blockers: [String]
    public var dirty: Int
    public var ahead: Int?
    public var secretLike: [String]
    public var liveSession: Bool
    public var size: Int64
    public var ageDays: Int

    public var isSafe: Bool { blockers.isEmpty }
    /// First blocker in words, or "safe".
    public var status: String { blockers.first.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "safe" }
    public var sizeText: String { Fmt.bytes(size) }
    public var modifiedText: String { "\(ageDays)d" }

    public func sortValue(_ c: Column) -> SortValue? {
        switch c {
        case .worktree: .text(title.lowercased())
        case .status: .number(isSafe ? 0 : 1)
        case .size: .number(Double(size))
        case .modified: .number(Double(ageDays))
        }
    }

    public var searchText: [String] { [title, status, sizeText, modifiedText] }

    public func inChip(_ id: String) -> Bool {
        switch id {
        case "safe": isSafe
        case "blocked": !isSafe
        default: false
        }
    }

    public var facts: [Fact] {
        let gitError = blockers.contains("git_error")
        return MonitorUI.facts([
            ("Repo", repo),
            ("Git", gitError ? "git error" : nil),
            ("Branch", gitError ? nil : (branch ?? "detached")),
            ("Blockers", blockers.isEmpty ? "none" : blockers.map { $0.replacingOccurrences(of: "_", with: " ") }
                .joined(separator: "\n")),
            ("Uncommitted", gitError ? nil : "\(dirty)"),
            ("Unpushed", gitError ? nil : ahead.map { "\($0)" }),
            ("Secret-like ignored files", secretLike.isEmpty ? nil : secretLike.joined(separator: "\n")),
            ("Live session", liveSession ? "yes" : nil),
            ("Modified", "\(Fmt.plural(ageDays, "day")) ago"),
        ])
    }

    public var actions: [RowAction] { [.reveal("Reveal in Finder", path: id), .copy("Copy path", text: id)] }
}

public struct FolderRow: Identifiable, Equatable, SortableRow, FilterableRow, ChipRow {
    public enum Column: Hashable, Sendable { case folder, state, size, modified }
    public static let defaultOrder = [ColumnComparator<FolderRow>(.size, order: .reverse)]

    public var id: String
    public var title: String
    public var state: String
    public var sessions: Int
    public var size: Int64
    public var lastModified: Double?

    public var sizeText: String { Fmt.bytes(size) }
    public var modifiedText: String {
        lastModified.map { Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .omitted) } ?? "–"
    }

    public func sortValue(_ c: Column) -> SortValue? {
        switch c {
        case .folder: .text(title.lowercased())
        case .state: .number(state == "gone" ? 0 : 1)
        case .size: .number(Double(size))
        case .modified: lastModified.map { .number($0) }
        }
    }

    public var searchText: [String] { [title, state, sizeText, modifiedText] }
    public func inChip(_ id: String) -> Bool { state == id }

    public var facts: [Fact] {
        MonitorUI.facts([("Folder", title), ("State", state), ("Sessions", "\(sessions)"), ("Size", sizeText),
                         ("Last modified", date(lastModified))])
    }

    public var actions: [RowAction] { [.reveal("Reveal in Finder", path: id)] }
}

extension Rows {
    public static func health(_ r: Report, now: Double) -> [HealthRow] {
        var seen = Set<String>()
        return r.health.compactMap { h in
            guard seen.insert(h.sessionId).inserted else { return nil }
            return HealthRow(id: h.sessionId, cwd: h.cwd, folder: Fmt.path(h.cwd), live: h.live,
                             lastActivity: h.lastActivity, activeSeconds: h.activeSeconds, tokens: h.tokens,
                             subagents: h.subagentCount, flags: h.flags, transcriptPath: h.transcriptPath, now: now)
        }
    }

    public static func worktrees(_ r: Report) -> [WorktreeRow] {
        (r.leftovers?.worktrees ?? []).map { w in
            WorktreeRow(id: w.path, title: Fmt.path(w.path), repo: w.repo, branch: w.branch, blockers: w.blockers,
                        dirty: w.dirtyCount, ahead: w.ahead, secretLike: w.secretLikeIgnored,
                        liveSession: w.liveSession, size: w.sizeBytes, ageDays: w.ageDays)
        }
    }

    public static func folders(_ r: Report) -> [FolderRow] {
        (r.leftovers?.transcriptFolders ?? []).map { f in
            FolderRow(id: f.path, title: f.cwd ?? f.name, state: f.cwdState.rawValue, sessions: f.sessionCount,
                      size: f.sizeBytes, lastModified: f.lastModified)
        }
    }
}

public enum Chips {
    public static func health(_ rows: [HealthRow]) -> [Chip] {
        let kinds = Set(rows.flatMap { $0.flags.map(\.kind) }).sorted()
        return [Chip(id: "all", title: "All", count: rows.count)]
            + kinds.map { k in Chip(id: k, title: kindTitle(k), count: rows.filter { $0.inChip(k) }.count) }
    }

    public static func worktrees(_ rows: [WorktreeRow]) -> [Chip] {
        [Chip(id: "all", title: "All", count: rows.count),
         Chip(id: "safe", title: "Safe", count: rows.filter(\.isSafe).count),
         Chip(id: "blocked", title: "Blocked", count: rows.filter { !$0.isSafe }.count)]
    }

    public static func folders(_ rows: [FolderRow]) -> [Chip] {
        let undetermined = rows.filter { $0.state == "undetermined" }.count
        return [Chip(id: "all", title: "All", count: rows.count),
                Chip(id: "gone", title: "Gone", count: rows.filter { $0.state == "gone" }.count)]
            + (undetermined > 0 ? [Chip(id: "undetermined", title: "Undetermined", count: undetermined)] : [])
    }
}
```


- [ ] **Step 5: Run the tests**

Run: `swift test --filter 'ResumeTests|HealthRowsTests|WorktreeRowsTests|FolderRowsTests' 2>&1 | grep -E "error:|✘|Test run with"`
Expected: `✔ Test run with 6 tests in 4 suites passed`.

- [ ] **Step 6: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed (UI 36).

```bash
git add Sources/MonitorUI Tests/MonitorUITests/RowsTests.swift
git commit -m "Add health, worktree and folder rows with chips and resume command

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: Summaries, badges, actions and store routes

**Files:**
- Create: `Sources/MonitorUI/Summaries.swift`, `Sources/MonitorUI/Actions.swift`
- Modify: `Sources/MonitorUI/Store.swift`
- Test: `Tests/MonitorUITests/NavigationTests.swift`

**Interfaces:**
- Consumes: rows and chips (Tasks 4–5), `Route` (Task 2).
- Produces:
  - `public enum Summaries { static func text(_ s: SidebarSection, _ r: Report?) -> String?; static func badge(_ s: SidebarSection, _ r: Report?) -> SidebarBadge; static func emptyText(_ s: SidebarSection) -> String }`, with `public struct SidebarBadge: Equatable { count: Int; alert: Bool }`.
  - `@MainActor public protocol Actions: AnyObject { func reveal(_ path: String) -> Bool; func copy(_ text: String) }`; `public final class SystemActions: Actions`.
  - `Store.route: Route?`, `Store.routeID: UUID`, `Store.open(_ r: Route)`.
  - `RowAction.perform(with: Actions) -> Bool` (false only when a reveal target is missing).

- [ ] **Step 1: Write the failing test**

Create `Tests/MonitorUITests/NavigationTests.swift`:

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@MainActor final class FakeActions: Actions {
    var existing: Set<String>
    var revealed: [String] = []
    var copied: [String] = []
    init(existing: Set<String> = []) { self.existing = existing }
    func reveal(_ path: String) -> Bool {
        guard existing.contains(path) else { return false }
        revealed.append(path)
        return true
    }
    func copy(_ text: String) { copied.append(text) }
}

@Suite struct SummaryTests {
    @Test func perSectionSummariesFromTheSampleReport() {
        let r = SampleReports.attention(now: 10_000)
        #expect(Summaries.text(.sessions, r) == "4 live · 1 waiting")
        #expect(Summaries.text(.tasks, r) == "2 open · 1 stuck")
        #expect(Summaries.text(.health, r) == "5 flagged · 2 live")
        let gb = Fmt.bytes(r.leftovers!.worktreeBytes), safe = Fmt.bytes(r.leftovers!.safeWorktreeBytes)
        #expect(Summaries.text(.worktrees, r) == "5 · \(gb) · 2 safe (\(safe))")
        #expect(Summaries.text(.folders, r) == "2 gone · \(Fmt.bytes(r.leftovers!.goneFolderBytes)) · 1 undetermined")
        #expect(Summaries.text(.worktrees, report()) == nil) // leftovers not scanned
        #expect(Summaries.text(.sessions, nil) == nil)
    }

    @Test func badgesHideZeroAndOnlyStuckTasksAlert() {
        let r = SampleReports.attention(now: 10_000)
        #expect(Summaries.badge(.tasks, r) == SidebarBadge(count: 2, alert: true))
        #expect(Summaries.badge(.sessions, r) == SidebarBadge(count: 4, alert: false))
        #expect(Summaries.badge(.folders, r) == SidebarBadge(count: 2, alert: false)) // gone only
        #expect(Summaries.badge(.tasks, SampleReports.clear(now: 10_000)).alert == false)
        #expect(Summaries.badge(.worktrees, report()) == SidebarBadge(count: 0, alert: false))
    }

    @Test func emptyTexts() {
        #expect(SidebarSection.allCases.map(Summaries.emptyText) == [
            "No live sessions", "No open background tasks", "No flagged sessions", "No worktrees",
            "No transcript folders for deleted directories"])
    }
}

@Suite struct ActionTests {
    @MainActor @Test func performRevealsExistingPathsAndCopies() {
        let fake = FakeActions(existing: ["/here"])
        #expect(RowAction.reveal("Reveal", path: "/here").perform(with: fake))
        #expect(!RowAction.reveal("Reveal", path: "/gone").perform(with: fake))
        #expect(RowAction.copy("Copy", text: "abc").perform(with: fake))
        #expect(fake.revealed == ["/here"])
        #expect(fake.copied == ["abc"])
    }

    @MainActor @Test func systemRevealReturnsFalseForMissingPath() {
        #expect(!SystemActions().reveal("/nonexistent/\(UUID().uuidString)"))
    }
}

@Suite struct StoreRouteTests {
    @MainActor @Test func openingTheSameRouteTwiceGivesTwoIDs() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ccsm-route-\(UUID().uuidString)")
        let store = Store(claudeDir: dir, projectsDir: dir, cacheURL: dir.appendingPathComponent("c.plist"))
        let r = Route(.tasks, selectedId: "s/b1")
        store.open(r)
        let first = store.routeID
        store.open(r)
        #expect(store.route == r)
        #expect(store.routeID != first)
    }
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter 'SummaryTests|ActionTests|StoreRouteTests' 2>&1 | grep -E "error:|Test run with" | head -5`
Expected: compile errors, `cannot find type 'Actions' in scope`.

- [ ] **Step 3: Implement summaries**

Create `Sources/MonitorUI/Summaries.swift`:

```swift
import Foundation
import SessionMonitorCore

public struct SidebarBadge: Equatable, Sendable {
    public var count: Int
    /// Coloured: only background tasks with at least one stuck task.
    public var alert: Bool
}

public enum Summaries {
    /// Toolbar summary over all rows (filter and chips ignored). nil while there is no data.
    public static func text(_ s: SidebarSection, _ r: Report?) -> String? {
        guard let r else { return nil }
        switch s {
        case .sessions:
            let waiting = r.needsYou.filter { $0.status == "waiting" }.count
            return "\(r.live.count) live · \(waiting) waiting"
        case .tasks:
            let stuck = r.backgroundTasks.filter { $0.state == .stuck }.count
            return "\(r.backgroundTasks.count) open · \(stuck) stuck"
        case .health:
            return "\(r.health.count) flagged · \(r.health.filter(\.live).count) live"
        case .worktrees:
            guard let l = r.leftovers else { return nil }
            let safe = l.worktrees.filter(\.safeToRemove).count
            return "\(l.worktrees.count) · \(Fmt.bytes(l.worktreeBytes)) · \(safe) safe (\(Fmt.bytes(l.safeWorktreeBytes)))"
        case .folders:
            guard let l = r.leftovers else { return nil }
            let gone = l.transcriptFolders.filter { $0.cwdState == .gone }.count
            let undetermined = l.transcriptFolders.filter { $0.cwdState == .undetermined }.count
            return "\(gone) gone · \(Fmt.bytes(l.goneFolderBytes))" + (undetermined > 0 ? " · \(undetermined) undetermined" : "")
        }
    }

    /// Sidebar badge; the view hides it when the count is 0.
    public static func badge(_ s: SidebarSection, _ r: Report?) -> SidebarBadge {
        guard let r else { return SidebarBadge(count: 0, alert: false) }
        switch s {
        case .sessions: return SidebarBadge(count: r.live.count, alert: false)
        case .tasks: return SidebarBadge(count: r.backgroundTasks.count,
                                         alert: r.backgroundTasks.contains { $0.state == .stuck })
        case .health: return SidebarBadge(count: r.health.count, alert: false)
        case .worktrees: return SidebarBadge(count: r.leftovers?.worktrees.count ?? 0, alert: false)
        case .folders: return SidebarBadge(count: r.leftovers?.transcriptFolders.filter { $0.cwdState == .gone }.count ?? 0,
                                           alert: false)
        }
    }

    public static func emptyText(_ s: SidebarSection) -> String {
        switch s {
        case .sessions: "No live sessions"
        case .tasks: "No open background tasks"
        case .health: "No flagged sessions"
        case .worktrees: "No worktrees"
        case .folders: "No transcript folders for deleted directories"
        }
    }
}
```

- [ ] **Step 4: Implement actions**

Create `Sources/MonitorUI/Actions.swift`:

```swift
import AppKit
import Foundation

/// The only side effects the window has: show a file in Finder, put text on the clipboard.
@MainActor public protocol Actions: AnyObject {
    /// False (and nothing happens) when the path no longer exists.
    func reveal(_ path: String) -> Bool
    func copy(_ text: String)
}

@MainActor public final class SystemActions: Actions {
    public init() {}

    public func reveal(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        return true
    }

    public func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension RowAction {
    /// False only when a reveal target is missing.
    @MainActor public func perform(with actions: Actions) -> Bool {
        switch self {
        case let .reveal(_, path): return actions.reveal(path)
        case let .copy(_, text):
            actions.copy(text)
            return true
        }
    }
}
```

- [ ] **Step 5: Add routes to the store**

In `Sources/MonitorUI/Store.swift`, add after `@Published public private(set) var lastFastScan: Date?`:

```swift
    /// Where the window should go next; `routeID` changes on every `open`, even for the same route.
    @Published public private(set) var route: Route?
    @Published public private(set) var routeID = UUID()
```

and add this method after `show(_:)`:

```swift
    public func open(_ r: Route) {
        route = r
        routeID = UUID()
    }
```

- [ ] **Step 6: Run the tests**

Run: `swift test --filter 'SummaryTests|ActionTests|StoreRouteTests' 2>&1 | grep -E "error:|✘|Test run with"`
Expected: `✔ Test run with 6 tests in 3 suites passed`.

- [ ] **Step 7: Full suite, handoff note, commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed (core 39, UI 42).

Append to `NOTES.md`:

```markdown
## Handoff

- Popover and window plan (docs/superpowers/plans/2026-12-03-popover-and-window.md): Phase A (Tasks 1-6, model) done at <HEAD sha>; core 39 + UI 42 tests. Next: Task 7.
```

```bash
git add Sources/MonitorUI Tests/MonitorUITests/NavigationTests.swift NOTES.md
git commit -m "Add section summaries, sidebar badges, read-only actions and store routes

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

## Phase B — views

UI tasks have no unit-testable logic left (it is all in Phase A). Their test is the snapshot PNG, read and checked by eye against the spec, plus the full suite staying green. Snapshots of real SwiftUI tables need the offscreen window from Task 7.

### Task 7: Snapshot renderer, components, popover

**Files:**
- Create: `Sources/MonitorUI/Snapshot.swift`, `Sources/MonitorUI/Components.swift`, `Sources/MonitorUI/Popover/PopoverView.swift`
- Modify: `Sources/MonitorUI/Views.swift` (move `MenuBarLabel` out), `Sources/CCSessionMonitor/main.swift` (snapshot flags)

**Interfaces:**
- Consumes: `StatusLine`, `Attention.list`, `AttentionPrefs`, `AttentionMode`, `Store.open`, `SampleReports` (Tasks 1–6).
- Produces: `public struct PopoverView: View` with `init(store: Store, prefsOverride: AttentionPrefs? = nil, now: (() -> Date)? = nil)`; `Snapshot.png(_ view:, width:, height: CGFloat?) -> Data?`; `StatusDot`, `Pill`, `FactList`, `MenuBarLabel` in `Components.swift`.

- [ ] **Step 1: Snapshot renderer**

Create `Sources/MonitorUI/Snapshot.swift`:

```swift
import AppKit
import SwiftUI

/// Renders a view to PNG through a real (off-screen) window, so AppKit-backed views such as
/// `Table`, `List` and `NavigationSplitView` draw too (`ImageRenderer` cannot draw them).
@MainActor public enum Snapshot {
    /// `height` nil = the view's fitting height at `width`.
    public static func png<V: View>(_ view: V, width: CGFloat, height: CGFloat? = nil) -> Data? {
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        let size = CGSize(width: width, height: height ?? host.fittingSize.height)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)) // let tables load their rows
        defer { window.orderOut(nil) }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
```

- [ ] **Step 2: Components**

Create `Sources/MonitorUI/Components.swift` (move `MenuBarLabel` here from `Views.swift` and delete it there):

```swift
import SessionMonitorCore
import SwiftUI

public struct MenuBarLabel: View {
    @ObservedObject var store: Store
    public init(store: Store) { self.store = store }

    public var body: some View {
        let b = Badge(store.report)
        HStack(spacing: 2) {
            Image(systemName: b.symbol)
            if !b.title.isEmpty { Text(b.title).monospacedDigit() }
        }
        .onAppear { store.start() }
    }
}

struct StatusDot: View {
    let level: StatusLine.Level
    var body: some View {
        switch level {
        case .loading: ProgressView().controlSize(.small)
        case .clear: Circle().fill(.green).frame(width: 8, height: 8)
        case .waiting: Circle().fill(.orange).frame(width: 8, height: 8)
        case .stuck: Circle().fill(.red).frame(width: 8, height: 8)
        }
    }
}

struct Pill: View {
    let text: String
    let tint: Color
    init(_ text: String, tint: Color) { self.text = text; self.tint = tint }
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Label/value pairs for the detail pane.
struct FactList: View {
    let facts: [Fact]
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(facts) { f in
                GridRow {
                    Text(f.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(f.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
    }
}
```

- [ ] **Step 3: Popover**

Create `Sources/MonitorUI/Popover/PopoverView.swift`:

```swift
import AppKit
import SessionMonitorCore
import SwiftUI

public struct PopoverView: View {
    @ObservedObject var store: Store
    let prefsOverride: AttentionPrefs?
    @AppStorage("popover.flagged") private var flagged: AttentionMode = .hidden
    @AppStorage("popover.safe") private var safe: AttentionMode = .hidden
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    public init(store: Store, prefsOverride: AttentionPrefs? = nil) {
        self.store = store
        self.prefsOverride = prefsOverride
    }

    var prefs: AttentionPrefs { prefsOverride ?? AttentionPrefs(flagged: flagged, safe: safe) }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date.timeIntervalSince1970
            let status = StatusLine(store.report)
            let list = Attention.list(store.report, prefs: prefs, now: now)
            VStack(alignment: .leading, spacing: 8) {
                header(status)
                if !list.rows.isEmpty || list.hint != nil {
                    Divider()
                    rows(list)
                }
                Divider()
                footer
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
        }
    }

    func header(_ s: StatusLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(level: s.level)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.headline)
                if let sub = s.subtitle { Text(sub).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder func rows(_ list: AttentionList) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(list.rows.enumerated()), id: \.element.id) { i, item in
                if item.isOptional, i == 0 || !list.rows[i - 1].isOptional {
                    Text("For later").font(.caption).foregroundStyle(.tertiary).padding(.top, 4)
                }
                row(item)
            }
            if let hint = list.hint {
                Button { go(hint.route) } label: {
                    HStack {
                        Text(hint.text).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
    }

    func row(_ item: AttentionItem) -> some View {
        Button { go(item.route) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon(item.kind)).foregroundStyle(tint(item.kind)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).lineLimit(1)
                        .font(item.monospaced ? .system(.body, design: .monospaced) : .body)
                    if let sub = item.subtitle {
                        Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let t = item.trailing { Text(t).monospacedDigit().foregroundStyle(.secondary) }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    func icon(_ k: AttentionItem.Kind) -> String {
        switch k {
        case .waiting: "hand.raised"
        case .stuck: "exclamationmark.octagon"
        case .flagged: "heart.text.square"
        case .safe: "folder"
        case .more: "ellipsis.circle"
        }
    }

    func tint(_ k: AttentionItem.Kind) -> Color {
        switch k {
        case .waiting, .flagged: .orange
        case .stuck: .red
        case .safe, .more: .secondary
        }
    }

    var footer: some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(store.lastFastScan.map { "updated \(Fmt.duration(ctx.date.timeIntervalSince($0))) ago" } ?? "")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button { store.refreshFull() } label: {
                if store.fullScanning { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless).help("Full rescan").disabled(store.fullScanning)
            Spacer()
            Button("Open window") { go(nil) }.keyboardShortcut("o")
            Menu {
                Picker("Flagged live sessions", selection: $flagged) {
                    ForEach(AttentionMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Safe-to-remove worktrees", selection: $safe) {
                    ForEach(AttentionMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { Image(systemName: "gearshape") }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    /// Closes the popover and brings the window up, at `route` when given.
    func go(_ route: Route?) {
        if let route { store.open(route) }
        dismiss()
        openWindow(id: "main")
        NSApp.activate()
    }
}
```

- [ ] **Step 4: Snapshot flag for the popover**

In `Sources/CCSessionMonitor/main.swift`, replace the `snapshot(to:)` function and the `--snapshot` handling with:

```swift
/// `--snapshot out.png --popover attention|clear` renders the popover from a sample report.
/// `--snapshot out.png --window <section>` renders the window (Task 8).
@MainActor func snapshot(to path: String, args: [String]) -> Int32 {
    func value(_ flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
    let now = Date().timeIntervalSince1970
    let store = Store()
    var data: Data?
    if let state = value("--popover") {
        store.show(state == "clear" ? SampleReports.clear(now: now) : SampleReports.attention(now: now))
        let prefs = AttentionPrefs(flagged: AttentionMode(rawValue: value("--flagged") ?? "hidden") ?? .hidden,
                                   safe: AttentionMode(rawValue: value("--safe") ?? "hidden") ?? .hidden)
        data = Snapshot.png(PopoverView(store: store, prefsOverride: prefs)
                                .background(Color(nsColor: .windowBackgroundColor)), width: 320)
    } else {
        FileHandle.standardError.write(Data("usage: --snapshot out.png --popover attention|clear [--flagged row|hint|hidden] [--safe row|hint|hidden]\n".utf8))
        return 2
    }
    guard let data else { return 1 }
    do { try data.write(to: URL(fileURLWithPath: path)) } catch { return 1 }
    return 0
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    NSApplication.shared.setActivationPolicy(.accessory)
    exit(MainActor.assumeIsolated { snapshot(to: args[i + 1], args: args) })
}
```

and change the `MenuBarExtra` content from `MenuPanel(store: store)` to `PopoverView(store: store)`.

- [ ] **Step 5: Build, render, check by eye**

Run: `swift build 2>&1 | grep -E "error|warning: " ; echo built`
Expected: `built`, no errors.

Run:
```bash
B=$(swift build --show-bin-path)/CCSessionMonitor
$B --snapshot /tmp/pop-attention.png --popover attention
$B --snapshot /tmp/pop-rows.png --popover attention --flagged row --safe row
$B --snapshot /tmp/pop-hint.png --popover attention --flagged hint --safe hint
$B --snapshot /tmp/pop-clear.png --popover clear
ls -la /tmp/pop-*.png
```
Expected: four PNGs. Read each with the Read tool and check against the spec: red dot "1 waiting · 1 stuck"; rows "Checkout flow" and monospaced "make e2e"; in `pop-rows` a "For later" label then flagged rows and "2 worktrees safe to remove"; in `pop-hint` one muted hint line; `pop-clear` green "All clear", "4 live sessions, nothing needs you", no rows. Buttons must render (not the 🚫 placeholder of `ImageRenderer`).

- [ ] **Step 6: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed (core 39, UI 42).

```bash
git add Sources/MonitorUI Sources/CCSessionMonitor/main.swift
git commit -m "Add the attention popover and an off-screen snapshot renderer

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: Window: split view, sidebar, tables, toolbar, routing

**Files:**
- Create: `Sources/MonitorUI/Window/MainWindow.swift`, `Sources/MonitorUI/Window/Tables.swift`
- Modify: `Sources/CCSessionMonitor/main.swift` (`--window` snapshot)

**Interfaces:**
- Consumes: rows, chips, `ColumnComparator`, `Summaries`, `Route`, `Store.route/routeID` (Phase A); `Snapshot`, `Pill` (Task 7).
- Produces: `public struct MainWindow: View` with `init(store: Store, actions: Actions, section: SidebarSection? = nil, selectedId: String? = nil)`; `DetailView` is a placeholder here (`Text(summary)`) and replaced in Task 9.

- [ ] **Step 1: Tables**

Create `Sources/MonitorUI/Window/Tables.swift`:

```swift
import SessionMonitorCore
import SwiftUI

/// Chips above a table. Hidden when there are none.
struct ChipBar: View {
    let chips: [Chip]
    @Binding var selected: String
    var body: some View {
        if !chips.isEmpty {
            HStack(spacing: 6) {
                ForEach(chips) { c in
                    Button { selected = c.id } label: {
                        Text(c.id == "all" ? c.title : "\(c.title) \(c.count)")
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(selected == c.id ? Color.secondary.opacity(0.2) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.top, 8)
        }
    }
}

/// Empty and no-match states; nil when there are rows to show.
func emptyState(total: Int, shown: Int, filter: String, section: SidebarSection) -> String? {
    if total == 0 { return Summaries.emptyText(section) }
    if shown == 0 { return filter.isEmpty ? "Nothing matches this chip" : "Nothing matches “\(filter)”" }
    return nil
}

struct SessionsTable: View {
    let rows: [SessionRow]
    @Binding var selection: String?
    @State private var order = SessionRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Session", sortUsing: ColumnComparator<SessionRow>(.session)) { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.title).lineLimit(1)
                    Text(r.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            TableColumn("Status", sortUsing: ColumnComparator<SessionRow>(.status)) { r in
                Pill(r.status, tint: r.status == "waiting" ? .orange : r.status == "busy" ? .green : .secondary)
            }.width(80)
            TableColumn("For", sortUsing: ColumnComparator<SessionRow>(.statusAge)) { r in
                Text(r.forText).monospacedDigit()
            }.width(60)
            TableColumn("Context", sortUsing: ColumnComparator<SessionRow>(.context)) { r in
                Text(r.contextText).monospacedDigit()
            }.width(70)
            TableColumn("Flags", sortUsing: ColumnComparator<SessionRow>(.flags)) { r in Text(r.flagsText) }.width(50)
        }
    }
}

struct TasksTable: View {
    let rows: [TaskRow]
    @Binding var selection: String?
    @State private var order = TaskRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Command", sortUsing: ColumnComparator<TaskRow>(.command)) { r in
                Text(r.command).font(.system(.body, design: .monospaced)).lineLimit(1)
            }
            TableColumn("Session", sortUsing: ColumnComparator<TaskRow>(.session)) { r in Text(r.session).lineLimit(1) }
            TableColumn("State", sortUsing: ColumnComparator<TaskRow>(.state)) { r in
                Pill(r.state.rawValue, tint: r.state == .stuck ? .red : r.state == .running ? .green : .secondary)
            }.width(80)
            TableColumn("Age", sortUsing: ColumnComparator<TaskRow>(.age)) { r in Text(r.ageText).monospacedDigit() }
                .width(60)
            TableColumn("Output idle", sortUsing: ColumnComparator<TaskRow>(.outputIdle)) { r in
                Text(r.outputIdleText).monospacedDigit()
            }.width(80)
        }
    }
}

struct HealthTable: View {
    let rows: [HealthRow]
    @Binding var selection: String?
    @State private var order = HealthRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Folder", sortUsing: ColumnComparator<HealthRow>(.folder)) { r in Text(r.folder).lineLimit(1) }
            TableColumn("Live", sortUsing: ColumnComparator<HealthRow>(.live)) { r in
                if r.live { Pill("live", tint: .blue) }
            }.width(50)
            TableColumn("Last activity", sortUsing: ColumnComparator<HealthRow>(.lastActivity)) { r in
                Text(r.lastActivityText).monospacedDigit()
            }.width(90)
            TableColumn("Flags", sortUsing: ColumnComparator<HealthRow>(.flags)) { r in
                Text(r.flagsText).lineLimit(2).foregroundStyle(.secondary)
            }
        }
    }
}

struct WorktreesTable: View {
    let rows: [WorktreeRow]
    @Binding var selection: String?
    @State private var order = WorktreeRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Worktree", sortUsing: ColumnComparator<WorktreeRow>(.worktree)) { r in Text(r.title).lineLimit(1) }
            TableColumn("Status", sortUsing: ColumnComparator<WorktreeRow>(.status)) { r in
                Pill(r.status, tint: r.isSafe ? .green : .orange)
            }.width(140)
            TableColumn("Size", sortUsing: ColumnComparator<WorktreeRow>(.size)) { r in
                Text(r.sizeText).monospacedDigit()
            }.width(80)
            TableColumn("Modified", sortUsing: ColumnComparator<WorktreeRow>(.modified)) { r in
                Text(r.modifiedText).monospacedDigit()
            }.width(70)
        }
    }
}

struct FoldersTable: View {
    let rows: [FolderRow]
    @Binding var selection: String?
    @State private var order = FolderRow.defaultOrder
    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn("Folder", sortUsing: ColumnComparator<FolderRow>(.folder)) { r in Text(r.title).lineLimit(1) }
            TableColumn("State", sortUsing: ColumnComparator<FolderRow>(.state)) { r in
                Pill(r.state, tint: r.state == "gone" ? .orange : .secondary)
            }.width(100)
            TableColumn("Size", sortUsing: ColumnComparator<FolderRow>(.size)) { r in
                Text(r.sizeText).monospacedDigit()
            }.width(80)
            TableColumn("Last modified", sortUsing: ColumnComparator<FolderRow>(.modified)) { r in
                Text(r.modifiedText)
            }.width(110)
        }
    }
}
```

- [ ] **Step 2: Window**

Create `Sources/MonitorUI/Window/MainWindow.swift`:

```swift
import SessionMonitorCore
import SwiftUI

public struct MainWindow: View {
    @ObservedObject var store: Store
    let actions: Actions
    @AppStorage("window.section") private var section: SidebarSection = .sessions
    @State private var filter = ""
    @State private var chip = "all"
    @State private var selection: String?
    private let initial: Route?

    /// `section`/`selectedId` are for snapshots; the app opens it without them.
    public init(store: Store, actions: Actions, section: SidebarSection? = nil, selectedId: String? = nil) {
        self.store = store
        self.actions = actions
        initial = section.map { Route($0, selectedId: selectedId) }
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
        } content: {
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                content(now: ctx.date.timeIntervalSince1970)
            }
            .id(section) // switching section restores each table's default order
            .navigationSplitViewColumnWidth(min: 420, ideal: 560)
        } detail: {
            DetailView(store: store, actions: actions, section: section, selectedId: selection)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        }
        .navigationTitle(section.title)
        .toolbar { toolbar }
        .searchable(text: $filter, placement: .toolbar, prompt: "Filter")
        .onAppear { if let initial { apply(initial) } else if let r = store.route { apply(r) } }
        .onChange(of: store.routeID) { if let r = store.route { apply(r) } }
        .onChange(of: section) { filter = ""; chip = "all"; selection = nil }
    }

    func apply(_ r: Route) {
        section = r.section
        // onChange(of: section) clears filter, chip and selection; set them after it runs.
        DispatchQueue.main.async {
            filter = ""
            chip = r.chip ?? "all"
            selection = r.selectedId
        }
    }

    var sidebar: some View {
        List(selection: Binding(get: { section }, set: { if let s = $0 { section = s } })) {
            ForEach(["Now", "History", "Cleanup"], id: \.self) { group in
                Section(group) {
                    ForEach(SidebarSection.allCases.filter { $0.group == group }, id: \.self) { s in
                        let b = Summaries.badge(s, store.report)
                        Label(s.title, systemImage: s.systemImage)
                            .badge(b.count == 0 ? nil : Text("\(b.count)").foregroundStyle(b.alert ? .red : .secondary))
                            .tag(s)
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 200)
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                Text(Summaries.text(section, store.report) ?? "").foregroundStyle(.secondary)
                if store.fullScanning, [.worktrees, .folders].contains(section), let at = store.lastFullScan {
                    Text("· as of \(Fmt.duration(Date().timeIntervalSince(at))) ago").foregroundStyle(.tertiary)
                }
            }
        }
        ToolbarItem {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(store.lastFastScan.map { "updated \(Fmt.duration(ctx.date.timeIntervalSince($0))) ago" } ?? "")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        ToolbarItem {
            Button { store.refreshFull() } label: {
                if store.fullScanning { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .help("Full rescan").disabled(store.fullScanning)
        }
    }

    @ViewBuilder func content(now: Double) -> some View {
        if let r = store.report {
            switch section {
            case .sessions: table(Rows.sessions(r, now: now), chips: []) { SessionsTable(rows: $0, selection: $selection) }
            case .tasks: table(Rows.tasks(r, now: now), chips: []) { TasksTable(rows: $0, selection: $selection) }
            case .health:
                let rows = Rows.health(r, now: now)
                table(rows, chips: Chips.health(rows)) { HealthTable(rows: $0, selection: $selection) }
            case .worktrees:
                if r.leftovers == nil { scanning } else {
                    let rows = Rows.worktrees(r)
                    table(rows, chips: Chips.worktrees(rows)) { WorktreesTable(rows: $0, selection: $selection) }
                }
            case .folders:
                if r.leftovers == nil { scanning } else {
                    let rows = Rows.folders(r)
                    table(rows, chips: Chips.folders(rows)) { FoldersTable(rows: $0, selection: $selection) }
                }
            }
        } else {
            scanning
        }
    }

    var scanning: some View {
        ContentUnavailableView { Label("Scanning…", systemImage: "hourglass") }
    }

    /// Chips, then the table of rows that pass filter and chip, or an empty state.
    @ViewBuilder func table<Row: FilterableRow, T: View>(_ rows: [Row], chips: [Chip],
                                                         @ViewBuilder _ make: ([Row]) -> T) -> some View {
        let shown = rows.filter { $0.matches(filter) && ((($0 as? any ChipRow)?.shown(in: chip)) ?? true) }
        VStack(spacing: 0) {
            ChipBar(chips: chips, selected: $chip)
            if let empty = emptyState(total: rows.count, shown: shown.count, filter: filter, section: section) {
                ContentUnavailableView(empty, systemImage: section.systemImage)
            } else {
                make(shown)
            }
        }
    }
}
```

Create a placeholder `Sources/MonitorUI/Window/DetailView.swift` (replaced in Task 9):

```swift
import SessionMonitorCore
import SwiftUI

struct DetailView: View {
    @ObservedObject var store: Store
    let actions: Actions
    let section: SidebarSection
    let selectedId: String?
    var body: some View {
        Text(Summaries.text(section, store.report) ?? "").foregroundStyle(.secondary)
    }
}
```

- [ ] **Step 3: Window snapshot flag**

In `Sources/CCSessionMonitor/main.swift`, inside `snapshot(to:args:)`, add before the `else` that prints usage:

```swift
    } else if let name = value("--window"), let section = SidebarSection(rawValue: name) {
        store.show(SampleReports.attention(now: now))
        data = Snapshot.png(MainWindow(store: store, actions: SystemActions(), section: section,
                                       selectedId: value("--select")),
                            width: 1100, height: 640)
```

and extend the usage line with ` | --window sessions|tasks|health|worktrees|folders [--select <row id>]`.

- [ ] **Step 4: Build, render, check by eye**

Run: `swift build 2>&1 | grep -E "error|warning: " ; echo built`
Expected: `built`.

Run:
```bash
B=$(swift build --show-bin-path)/CCSessionMonitor
for s in sessions tasks health worktrees folders; do $B --snapshot /tmp/win-$s.png --window $s; done
ls -la /tmp/win-*.png
```
Read each PNG. Check: sidebar groups Now / History / Cleanup with badges (Background tasks badge red, no "0" badges); toolbar summary matches `Summaries.text`; Sessions sorted waiting (Checkout flow) first; Tasks stuck first; Health live first; Worktrees largest first with chips All / Safe 2 / Blocked 3; Folders shows the State column and an Undetermined chip.

If the tables render blank in the PNG, increase the run-loop wait in `Snapshot.png` to 1.0 s and retry; if still blank, record it in NOTES.md and rely on the on-screen check in Task 10 for the window.

- [ ] **Step 5: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed.

```bash
git add Sources/MonitorUI Sources/CCSessionMonitor/main.swift
git commit -m "Add the main window: sidebar, sortable tables, chips, filter and routing

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 9: Detail pane

**Files:**
- Modify: `Sources/MonitorUI/Window/DetailView.swift`

**Interfaces:**
- Consumes: `Rows.*`, row `facts`/`actions`, `RowAction.perform(with:)`, `FactList` (earlier tasks).

- [ ] **Step 1: Implement**

Replace `Sources/MonitorUI/Window/DetailView.swift` with:

```swift
import SessionMonitorCore
import SwiftUI

/// Facts and read-only actions for the selected row; the section summary when nothing is
/// selected or the selected row is gone after a refresh.
struct DetailView: View {
    @ObservedObject var store: Store
    let actions: Actions
    let section: SidebarSection
    let selectedId: String?
    @State private var note: (action: String, text: String)?

    struct Selected {
        var title: String
        var subtitle: String?
        var facts: [Fact]
        var actions: [RowAction]
    }

    func selected(now: Double) -> Selected? {
        guard let r = store.report, let id = selectedId else { return nil }
        switch section {
        case .sessions:
            return Rows.sessions(r, now: now).first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.folder, facts: $0.facts, actions: $0.actions) }
        case .tasks:
            return Rows.tasks(r, now: now).first { $0.id == id }
                .map { Selected(title: $0.command, subtitle: $0.session, facts: $0.facts, actions: $0.actions) }
        case .health:
            return Rows.health(r, now: now).first { $0.id == id }
                .map { Selected(title: $0.folder, subtitle: $0.live ? "live" : nil, facts: $0.facts, actions: $0.actions) }
        case .worktrees:
            return Rows.worktrees(r).first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.status, facts: $0.facts, actions: $0.actions) }
        case .folders:
            return Rows.folders(r).first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.state, facts: $0.facts, actions: $0.actions) }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            if let s = selected(now: ctx.date.timeIntervalSince1970) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.headline).textSelection(.enabled)
                            if let sub = s.subtitle { Text(sub).foregroundStyle(.secondary) }
                        }
                        FactList(facts: s.facts)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(s.actions) { a in
                                Button(a.title) { run(a) }
                                if note?.action == a.id, let text = note?.text {
                                    Text(text).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(Summaries.text(section, store.report) ?? "")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    func run(_ a: RowAction) {
        let ok = a.perform(with: actions)
        if case .copy = a { note = (a.id, "Copied") } else if !ok { note = (a.id, "No longer exists") } else { return }
        let shown = a.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if note?.action == shown { note = nil }
        }
    }
}
```

- [ ] **Step 2: Build, render a selected row, check by eye**

Run:
```bash
swift build 2>&1 | grep -E "error|warning: " ; echo built
B=$(swift build --show-bin-path)/CCSessionMonitor
$B --snapshot /tmp/win-detail-session.png --window sessions --select 104
$B --snapshot /tmp/win-detail-health.png --window health --select s-mobile
$B --snapshot /tmp/win-detail-wt.png --window worktrees --select /Users/me/Projects/blog/.claude/worktrees/demo-login
```
Read each PNG. Check: session 104 shows Status waiting, Waiting for "permission prompt", and actions Reveal transcript, Copy session id (no resume); health `s-mobile` (past) offers Copy resume command; the worktree lists ".env" under secret-like ignored files and offers Reveal in Finder and Copy path.

- [ ] **Step 3: Full suite and commit**

Run: `swift test 2>&1 | grep -E "error:|✘|Test run with"` — all passed.

```bash
git add Sources/MonitorUI/Window/DetailView.swift
git commit -m "Add the detail pane with facts and read-only actions

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 10: App wiring, old panel removed, docs, on-screen check

**Files:**
- Modify: `Sources/CCSessionMonitor/main.swift`
- Delete: `Sources/MonitorUI/Views.swift` (only `MenuPanel` and its private views remain there after Task 7)
- Modify: `README.md` (app section, line 54 `--snapshot`)

- [ ] **Step 1: Add the window scene**

In `Sources/CCSessionMonitor/main.swift`, change the app body to:

```swift
struct CCSessionMonitorApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        // .window keeps the popover live while open (timers, "updated Xs ago").
        .menuBarExtraStyle(.window)

        Window("Claude sessions", id: "main") {
            MainWindow(store: store, actions: SystemActions())
        }
        .defaultSize(width: 1100, height: 640)
        .defaultLaunchBehavior(.suppressed)
    }
}
```

- [ ] **Step 2: Remove the old panel**

Run: `grep -rn "MenuPanel\|struct Section<\|struct Tile\|struct More\|struct Empty" Sources Tests`
Expected: matches only in `Sources/MonitorUI/Views.swift`. Then `git rm Sources/MonitorUI/Views.swift` and `swift build 2>&1 | grep -E "error|warning: " ; echo built` → `built`.

- [ ] **Step 3: Update the README**

Replace README line 54 (`CCSessionMonitor --snapshot out.png` renders the panel from a full scan to a PNG.) with:

```markdown
The menu bar popover lists only what needs you: sessions waiting on you and stuck
background tasks ("All clear" otherwise). Flagged live sessions and safe-to-remove
worktrees can be shown as rows or as one hint line from the gear menu. "Open window"
(⌘O) or any row opens the window: a sidebar (Sessions, Background tasks, Health,
Worktrees, Transcript folders), sortable tables with a filter, and a detail pane whose
only actions are Reveal in Finder and Copy. Requires macOS 15.

Snapshots from built-in sample data (no scan):
`CCSessionMonitor --snapshot out.png --popover attention|clear [--flagged row|hint|hidden] [--safe row|hint|hidden]`
and `CCSessionMonitor --snapshot out.png --window sessions|tasks|health|worktrees|folders [--select <row id>]`.
```

Also update any README sentence that still describes the single scrolling panel (search: `grep -n "panel" README.md`).

- [ ] **Step 4: Install and check on screen**

Run:
```bash
swift test 2>&1 | grep -E "error:|✘|Test run with"
P=$(pgrep -x CCSessionMonitor); [ -n "$P" ] && osascript -e 'tell application id "local.cc-session-monitor" to quit'
scripts/make-app.sh | tail -1
rm -rf ~/Applications/CCSessionMonitor.app && cp -R dist/CCSessionMonitor.app ~/Applications/
open ~/Applications/CCSessionMonitor.app
```

Then check with `screencapture` (computer-use if granted) and record each result:
1. No window appears at launch; only the menu bar icon.
2. Clicking the icon shows the popover with the real status; it resizes without jumping when rows appear.
3. "Open window" opens the window and the popover closes; the app shows no Dock icon.
4. A popover row (if any) opens the window with that row selected; clicking the same row again after switching sections still navigates.
5. Gear menu: switching "Safe-to-remove worktrees" to Row adds the row; back to Hidden removes it.
6. Window: sort a column, switch section and back (default order restored); type in Filter; Reveal in Finder opens Finder; Copy path puts the path on the clipboard (`pbpaste`).
7. Quit and relaunch: window frame and last section are remembered (if the frame is not, note it in NOTES.md).

- [ ] **Step 5: Commit**

```bash
git add -A Sources README.md
git commit -m "Open the window from the popover; remove the old panel; document it

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 11: Review, fixes, final suite

The branch changes CLI JSON output (`transcriptPath`), so all three reviewers run in parallel (Definition of Done step 3).

- [ ] **Step 1: Free first pass**

Run `local_review_diff` with `revision_range: "67a038e..HEAD"` and the scope line below; verify each finding.

- [ ] **Step 2: Three reviewers in parallel**

Scope line: `Popover and window redesign per docs/superpowers/specs/2026-12-03-popover-and-window-design.md: attention model, row models, sorting/filtering, summaries, read-only actions, popover, window, transcriptPath in report JSON, macOS 15.`

- Codex: `codex-ro ask -C /Users/me/Projects/cc-session-monitor "<verbatim review prompt with range 67a038e..HEAD and the scope line>"` (background, `timeout 2700`).
- Gemini: `~/.claude/bin/gemini-ro review --base 67a038e --scope "<scope line + report-only rules>"` (background).
- Fable: Agent with `model: "fable"`, read-only, verbatim review prompt with `git diff 67a038e..HEAD`.

- [ ] **Step 3: Adjudicate and fix**

For each P0/P1: reproduce with a failing test (model) or a snapshot/on-screen observation (view), fix, commit. P2s: fix if inside lines this branch wrote, else NOTES.md. Fill `## Verdicts` in every review log (save the Fable log by hand with the header lines).

- [ ] **Step 4: Re-review fixes and finish**

Send the fix commits to the same three reviewers; repeat until no P0/P1. Then: full suite on HEAD with counts, rebuild and reinstall the app, repeat the on-screen checks touched by fixes, delete `.claude-scope`, remove the `## Handoff` section from NOTES.md, and report with the `Reviewed through:` / `Full suite ran at:` lines.
