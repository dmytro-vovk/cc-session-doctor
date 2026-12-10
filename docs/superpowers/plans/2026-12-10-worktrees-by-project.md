# Worktrees grouped by project — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cleanup › Worktrees shows worktrees nested under collapsible project rows, with sort/filter/chips kept, per-window expansion state, a project summary in the details pane and an "Open in <Terminal>" action.

**Architecture:** Pure grouping/sorting in `WorktreeTree.swift` over `WorktreeRow`s; one row type `WorktreeNode` (project or worktree) feeds a SwiftUI `Table` with `DisclosureTableRow`. Expansion lives in a `WorktreeExpansion` object owned by `MainWindow` (like `TableOrders`). Terminal choice is a pure function over the installed bundle ids.

**Tech Stack:** Swift 6, SwiftUI (macOS 15), Swift Testing (`import Testing`, `@Test`, `#expect`).

Spec: `docs/superpowers/specs/2026-12-10-worktrees-by-project-design.md`.

## Global Constraints

- Work only in the worktree `.claude/worktrees/worktree-outline` (branch `feat/worktree-outline`). Do not touch `ProjectsView.swift` or `Store.swift` (another session edits them).
- Committed tests never touch ~/.claude, ~/Projects or the real Trash; use `WorktreeRow` values or `SampleReports`.
- Test command: `swift test --filter <SuiteName> 2>&1 | tail -30`. Full suite: `swift test 2>&1 | tail -40`. Known pre-existing flaky failure under full load: `CacheSaveTests.aFullScanWithNothingNewDoesNotRewriteTheCache` (BatchCTests) — ignore it only.
- Comments: short, say why; follow the file's existing style. Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

---

### Task 1: WorktreeTree — grouping, aggregates, sorting, visible ids

**Files:**
- Create: `Sources/MonitorUI/WorktreeTree.swift`
- Modify: `Sources/MonitorUI/Rows.swift` (`WorktreeRow.searchText`)
- Test: `Tests/MonitorUITests/WorktreeTreeTests.swift`

**Interfaces — Produces:**
- `extension WorktreeRow { var projectName: String; var name: String }`
- `struct WorktreeGroup: Identifiable, Equatable { static let idPrefix = "project:"; static func id(repo:) -> String; var repo: String; var children: [WorktreeRow]; var anyBlocked: Bool; id, name, count, safeCount, blockedCount, size: Int64?, safeSize: Int64, newestAgeDays: Int?, statusText, allSafe, sizeText, modifiedText, facts: [Fact] }`
- `enum WorktreeNode: Identifiable, Equatable, SortableRow { case project(WorktreeGroup), worktree(WorktreeRow); typealias Column = WorktreeRow.Column; static let defaultOrder }`
- `enum WorktreeTree { static func groups(_ shown: [WorktreeRow], all: [WorktreeRow], order: [ColumnComparator<WorktreeNode>]) -> [WorktreeGroup]; static func visibleIds(_ groups: [WorktreeGroup], expanded: (WorktreeGroup) -> Bool) -> [String]; static func group(_ id: String, in all: [WorktreeRow]) -> WorktreeGroup? }`

- [ ] **Step 1: Write the failing tests** — `Tests/MonitorUITests/WorktreeTreeTests.swift`:

```swift
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct WorktreeTreeTests {
    func wt(_ repo: String, _ name: String, size: Int64? = 100, age: Int = 1, blockers: [String] = []) -> WorktreeRow {
        WorktreeRow(id: "/tmp/p/\(repo)/.claude/worktrees/\(name)", title: "\(repo) › \(name)", repo: "/tmp/p/\(repo)",
                    branch: "claude/\(name)", blockers: blockers, dirty: 0, ahead: 0, secretLike: [], liveSession: false,
                    size: size, ageDays: age)
    }

    @Test func namesComeFromThePath() {
        let r = wt("mail", "brave-7c")
        #expect(r.projectName == "mail")
        #expect(r.name == "brave-7c")
        var other = r; other.id = "/tmp/elsewhere/feature-x"
        #expect(other.name == "feature-x")
    }

    @Test func projectNameIsSearchable() {
        var r = wt("mail", "a"); r.title = "/tmp/elsewhere/a" // a worktree outside .claude/worktrees
        #expect(r.matches("mail"))
    }

    @Test func groupsByRepoWithAggregatesOverShownRows() {
        let rows = [wt("mail", "a", size: 300, age: 9), wt("mail", "b", size: nil, age: 2, blockers: ["dirty"]),
                    wt("dns", "c", size: 50, age: 5)]
        let g = WorktreeTree.groups(rows, all: rows, order: WorktreeNode.defaultOrder)
        #expect(g.map(\.name) == ["mail", "dns"]) // total size, largest first
        let mail = g[0]
        #expect(mail.id == "project:/tmp/p/mail")
        #expect(mail.count == 2 && mail.safeCount == 1 && mail.blockedCount == 1)
        #expect(mail.size == 300) // unknown sizes are left out of the total
        #expect(mail.newestAgeDays == 2)
        #expect(mail.statusText == "1 of 2 safe")
        #expect(!mail.allSafe && mail.anyBlocked)
        #expect(g[1].allSafe && !g[1].anyBlocked)
    }

    @Test func unknownTotalWhenNoSizeIsKnown() {
        let rows = [wt("mail", "a", size: nil)]
        let g = WorktreeTree.groups(rows, all: rows, order: WorktreeNode.defaultOrder)
        #expect(g[0].size == nil && g[0].sizeText == "?")
    }

    @Test func anyBlockedLooksAtAllRowsNotJustShown() {
        let safe = wt("mail", "a"), blocked = wt("mail", "b", blockers: ["dirty"])
        let g = WorktreeTree.groups([safe], all: [safe, blocked], order: WorktreeNode.defaultOrder)
        #expect(g[0].count == 1 && g[0].anyBlocked)
    }

    @Test func childrenAndProjectsSortByTheSameColumn() {
        let rows = [wt("b-proj", "z", size: 10, age: 3), wt("b-proj", "y", size: 30, age: 1),
                    wt("a-proj", "x", size: 25, age: 7)]
        let bySizeDown = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.size, order: .reverse)])
        #expect(bySizeDown.map(\.name) == ["b-proj", "a-proj"]) // 40 vs 25
        #expect(bySizeDown[0].children.map(\.name) == ["y", "z"])
        let byName = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.worktree)])
        #expect(byName.map(\.name) == ["a-proj", "b-proj"])
        #expect(byName[1].children.map(\.name) == ["y", "z"])
        let byNewest = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.modified)])
        #expect(byNewest.map(\.name) == ["b-proj", "a-proj"]) // newest 1d vs 7d
        #expect(byNewest[0].children.map(\.name) == ["y", "z"])
    }

    @Test func statusSortsProjectsByBlockedCount() {
        let rows = [wt("calm", "a"), wt("busy", "b", blockers: ["dirty"]), wt("busy", "c", blockers: ["dirty"]),
                    wt("some", "d", blockers: ["dirty"]), wt("some", "e")]
        let g = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.status, order: .reverse)])
        #expect(g.map(\.name) == ["busy", "some", "calm"])
        #expect(g[1].children.map(\.name) == ["d", "e"]) // blocked first when reversed
    }

    @Test func tiesFallBackToName() {
        let rows = [wt("b", "q", size: 5), wt("a", "p", size: 5)]
        let g = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.size)])
        #expect(g.map(\.name) == ["a", "b"])
    }

    @Test func noShownRowsNoProject() {
        let all = [wt("mail", "a"), wt("dns", "b", blockers: ["dirty"])]
        let safeOnly = all.filter { $0.shown(in: "safe") }
        #expect(WorktreeTree.groups(safeOnly, all: all, order: WorktreeNode.defaultOrder).map(\.name) == ["mail"])
    }

    @Test func visibleIdsSkipCollapsedChildren() {
        let rows = [wt("mail", "a"), wt("dns", "b")]
        let g = WorktreeTree.groups(rows, all: rows, order: [ColumnComparator(.worktree)])
        let ids = WorktreeTree.visibleIds(g) { $0.name == "mail" }
        #expect(ids == ["project:/tmp/p/dns", "project:/tmp/p/mail", rows[0].id])
    }

    @Test func groupLookupById() {
        let rows = [wt("mail", "a", size: 10), wt("mail", "b", size: 20, blockers: ["dirty"]), wt("dns", "c")]
        let g = WorktreeTree.group("project:/tmp/p/mail", in: rows)
        #expect(g?.count == 2 && g?.size == 30 && g?.anyBlocked == true)
        #expect(WorktreeTree.group(rows[0].id, in: rows) == nil)
        #expect(WorktreeTree.group("project:/tmp/p/gone", in: rows) == nil)
        #expect(g?.facts.first == Fact(label: "Repo", value: "/tmp/p/mail"))
    }

    @Test func nodeSortValues() {
        let r = wt("mail", "Abc", size: 7, age: 4)
        #expect(WorktreeNode.worktree(r).sortValue(.worktree) == .text("abc"))
        #expect(WorktreeNode.worktree(r).sortValue(.size) == .number(7))
        #expect(WorktreeNode.worktree(r).id == r.id)
    }
}
```

(If `Fact` is not `Equatable`, compare `.label`/`.value` instead.)

- [ ] **Step 2: Run, expect compile failure** — `swift test --filter WorktreeTreeTests 2>&1 | tail -20` → errors like `value of type 'WorktreeRow' has no member 'projectName'`.

- [ ] **Step 3: Implement** — create `Sources/MonitorUI/WorktreeTree.swift`:

```swift
import Foundation
import SessionMonitorCore

extension WorktreeRow {
    /// The project a worktree belongs to: its repo folder's name.
    public var projectName: String { (repo as NSString).lastPathComponent }
    /// The worktree alone: the part after `/.claude/worktrees/`, else the folder's name.
    public var name: String {
        let parts = id.components(separatedBy: "/.claude/worktrees/")
        if parts.count == 2, let first = parts[1].split(separator: "/").first { return String(first) }
        return (id as NSString).lastPathComponent
    }
}

/// One project's worktrees in the Worktrees table. Totals are over `children`, the worktrees shown under it.
public struct WorktreeGroup: Identifiable, Equatable {
    public static let idPrefix = "project:"
    public static func id(repo: String) -> String { idPrefix + repo }

    public var repo: String
    public var children: [WorktreeRow]
    /// Any of the project's worktrees is blocked, shown or not: such a project starts expanded.
    public var anyBlocked: Bool

    public var id: String { Self.id(repo: repo) }
    public var name: String { (repo as NSString).lastPathComponent }
    public var count: Int { children.count }
    public var safeCount: Int { children.filter(\.isSafe).count }
    public var blockedCount: Int { count - safeCount }
    public var allSafe: Bool { blockedCount == 0 }
    /// Total of the known sizes; nil when none is known.
    public var size: Int64? {
        let known = children.compactMap(\.size)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
    public var safeSize: Int64 { children.filter(\.isSafe).compactMap(\.size).reduce(0, +) }
    public var newestAgeDays: Int? { children.map(\.ageDays).min() }
    public var statusText: String { "\(safeCount) of \(count) safe" }
    public var sizeText: String { size.map(Fmt.bytes) ?? "?" }
    public var modifiedText: String { newestAgeDays.map { "\($0)d" } ?? "–" }

    public var facts: [Fact] {
        MonitorUI.facts([
            ("Repo", repo),
            ("Worktrees", "\(count)"),
            ("Safe", "\(safeCount) · \(Fmt.bytes(safeSize))"),
            ("Total size", sizeText),
            ("Newest modified", newestAgeDays.map { "\(Fmt.plural($0, "day")) ago" }),
        ])
    }
}

/// A row of the Worktrees table: a project or one of its worktrees.
public enum WorktreeNode: Identifiable, Equatable, SortableRow {
    case project(WorktreeGroup)
    case worktree(WorktreeRow)

    public typealias Column = WorktreeRow.Column
    public static let defaultOrder = [ColumnComparator<WorktreeNode>(.size, order: .reverse)]

    public var id: String {
        switch self {
        case let .project(g): g.id
        case let .worktree(w): w.id
        }
    }

    /// A project sorts by an aggregate of the column: name, blocked count, total size, newest.
    public func sortValue(_ c: Column) -> SortValue? {
        switch self {
        case let .worktree(w):
            return c == .worktree ? .text(w.name.lowercased()) : w.sortValue(c) // the name the row shows
        case let .project(g):
            switch c {
            case .worktree: return .text(g.name.lowercased())
            case .status: return .number(Double(g.blockedCount))
            case .size: return g.size.map { .number(Double($0)) }
            case .modified: return g.newestAgeDays.map { .number(Double($0)) }
            }
        }
    }
}

public enum WorktreeTree {
    /// `shown` (already filtered and chipped) grouped by repo; projects and their worktrees sorted by `order`.
    /// `all` decides which projects have a blocked worktree.
    public static func groups(_ shown: [WorktreeRow], all: [WorktreeRow],
                              order: [ColumnComparator<WorktreeNode>]) -> [WorktreeGroup] {
        let blocked = Set(all.filter { !$0.isSafe }.map(\.repo))
        let groups = Dictionary(grouping: shown, by: \.repo).map { repo, rows in
            WorktreeGroup(repo: repo,
                          children: sorted(rows.map(WorktreeNode.worktree), order).compactMap {
                              if case let .worktree(w) = $0 { w } else { nil }
                          },
                          anyBlocked: blocked.contains(repo))
        }
        return sorted(groups.map(WorktreeNode.project), order).compactMap {
            if case let .project(g) = $0 { g } else { nil }
        }
    }

    /// Ids of the rows on screen: every project, and the worktrees of expanded ones.
    public static func visibleIds(_ groups: [WorktreeGroup], expanded: (WorktreeGroup) -> Bool) -> [String] {
        groups.flatMap { g in [g.id] + (expanded(g) ? g.children.map(\.id) : []) }
    }

    /// The project row with this id, over all of its worktrees; nil for a worktree id or a project now gone.
    public static func group(_ id: String, in all: [WorktreeRow]) -> WorktreeGroup? {
        guard id.hasPrefix(WorktreeGroup.idPrefix) else { return nil }
        let repo = String(id.dropFirst(WorktreeGroup.idPrefix.count))
        let rows = all.filter { $0.repo == repo }
        return rows.isEmpty ? nil : WorktreeGroup(repo: repo, children: rows, anyBlocked: rows.contains { !$0.isSafe })
    }

    /// By `order`, then name, then id, so equal rows keep one order across refreshes.
    static func sorted(_ nodes: [WorktreeNode], _ order: [ColumnComparator<WorktreeNode>]) -> [WorktreeNode] {
        let comparators = order + [ColumnComparator(.worktree)]
        return nodes.sorted { a, b in
            for c in comparators {
                let r = c.compare(a, b)
                if r != .orderedSame { return r == .orderedAscending }
            }
            return a.id < b.id
        }
    }
}
```

In `Sources/MonitorUI/Rows.swift`, `WorktreeRow.searchText` becomes:

```swift
    public var searchText: [String] { [title, projectName, status, sizeText, modifiedText] }
```

- [ ] **Step 4: Run** `swift test --filter WorktreeTreeTests 2>&1 | tail -20` → all pass. Also `swift test --filter RowsTests 2>&1 | tail -5` → pass.
- [ ] **Step 5: Commit** `git add Sources/MonitorUI/WorktreeTree.swift Sources/MonitorUI/Rows.swift Tests/MonitorUITests/WorktreeTreeTests.swift && git commit -m "WorktreeTree: worktrees grouped by project, sorted by one column"`

---

### Task 2: WorktreeExpansion — which projects are open

**Files:**
- Create: `Sources/MonitorUI/WorktreeExpansion.swift`
- Test: `Tests/MonitorUITests/WorktreeExpansionTests.swift`

**Interfaces — Consumes:** `WorktreeGroup` (Task 1). **Produces:** `@MainActor @Observable public final class WorktreeExpansion { public init(); func isExpanded(_ g: WorktreeGroup, filtering: Bool) -> Bool; func set(_ g: WorktreeGroup, expanded: Bool, filtering: Bool); func filterCleared(); func reveal(repo: String); static func isFiltering(_ filter: String) -> Bool }`

- [ ] **Step 1: Failing tests** — `Tests/MonitorUITests/WorktreeExpansionTests.swift`:

```swift
import Testing
@testable import MonitorUI

@MainActor @Suite struct WorktreeExpansionTests {
    func g(_ repo: String, blocked: Bool) -> WorktreeGroup { WorktreeGroup(repo: repo, children: [], anyBlocked: blocked) }

    @Test func untouchedProjectsOpenWhenSomethingIsBlocked() {
        let e = WorktreeExpansion()
        #expect(e.isExpanded(g("/r/a", blocked: true), filtering: false))
        #expect(!e.isExpanded(g("/r/b", blocked: false), filtering: false))
    }

    @Test func toggleOverridesTheDefault() {
        let e = WorktreeExpansion()
        e.set(g("/r/a", blocked: true), expanded: false, filtering: false)
        e.set(g("/r/b", blocked: false), expanded: true, filtering: false)
        #expect(!e.isExpanded(g("/r/a", blocked: true), filtering: false))
        #expect(e.isExpanded(g("/r/b", blocked: false), filtering: false))
    }

    @Test func filteringOpensAllAndItsTogglesAreDroppedAfter() {
        let e = WorktreeExpansion()
        let a = g("/r/a", blocked: false), b = g("/r/b", blocked: false)
        #expect(e.isExpanded(a, filtering: true))
        e.set(b, expanded: false, filtering: true)
        #expect(!e.isExpanded(b, filtering: true))
        #expect(!e.isExpanded(b, filtering: false)) // the saved state, untouched
        e.filterCleared()
        #expect(e.isExpanded(b, filtering: true))
    }

    @Test func revealOpensTheProject() {
        let e = WorktreeExpansion()
        let a = g("/r/a", blocked: false)
        e.set(a, expanded: false, filtering: true)
        e.reveal(repo: "/r/a")
        #expect(e.isExpanded(a, filtering: false) && e.isExpanded(a, filtering: true))
    }

    @Test func whitespaceIsNotAFilter() {
        #expect(!WorktreeExpansion.isFiltering("  "))
        #expect(WorktreeExpansion.isFiltering(" mail"))
    }
}
```

- [ ] **Step 2: Run** `swift test --filter WorktreeExpansionTests 2>&1 | tail -10` → compile failure (`cannot find 'WorktreeExpansion'`).
- [ ] **Step 3: Implement** `Sources/MonitorUI/WorktreeExpansion.swift`:

```swift
import Foundation
import Observation

/// Which projects of the Worktrees table are expanded. Kept by the window, like `TableOrders`, so it outlives the
/// table's views when the window closes or another section is shown.
@MainActor @Observable public final class WorktreeExpansion {
    /// The reader's own toggles, by repo path. A project not here is expanded when it has a blocked worktree.
    var toggled: [String: Bool] = [:]
    /// Toggles made while filter text is typed (every project starts expanded then); dropped when it is cleared.
    var whileFiltering: [String: Bool] = [:]
    public init() {}

    /// Filter text counts as `matches` reads it.
    static func isFiltering(_ filter: String) -> Bool { !filter.trimmingCharacters(in: .whitespaces).isEmpty }

    func isExpanded(_ g: WorktreeGroup, filtering: Bool) -> Bool {
        filtering ? whileFiltering[g.repo] ?? true : toggled[g.repo] ?? g.anyBlocked
    }

    func set(_ g: WorktreeGroup, expanded: Bool, filtering: Bool) {
        if filtering { whileFiltering[g.repo] = expanded } else { toggled[g.repo] = expanded }
    }

    func filterCleared() { whileFiltering = [:] }

    /// A worktree a route selects is shown: its project opens, filtered or not.
    func reveal(repo: String) {
        toggled[repo] = true
        whileFiltering[repo] = true
    }
}
```

- [ ] **Step 4: Run** → pass. **Step 5: Commit** "WorktreeExpansion: per-window open projects".

---

### Task 3: Open in Terminal

**Files:**
- Create: `Sources/MonitorUI/Terminals.swift`
- Modify: `Sources/MonitorUI/Rows.swift` (`RowAction`, `WorktreeRow.actions`), `Sources/MonitorUI/Actions.swift` (protocol, `SystemActions`, `perform`), `Tests/MonitorUITests/NavigationTests.swift` (`FakeActions` conforms)
- Test: `Tests/MonitorUITests/TerminalsTests.swift`

**Interfaces — Produces:** `struct TerminalApp { bundleId, name }`, `enum Terminals { static let known: [TerminalApp]; static let defaultsKey = "terminal.app"; static func installed(_ isInstalled: (String) -> Bool) -> [TerminalApp]; static func preferred(stored: String?, installed: [TerminalApp]) -> TerminalApp? }`, `RowAction.shell(String, path: String)`, `Actions.openInTerminal(_ path: String) -> Bool`.

- [ ] **Step 1: Failing tests** — `Tests/MonitorUITests/TerminalsTests.swift`:

```swift
import Testing
@testable import MonitorUI

@MainActor @Suite struct TerminalsTests {
    @Test func installedKeepsTheKnownOrder() {
        let have: Set = ["com.googlecode.iterm2", "com.apple.Terminal"]
        #expect(Terminals.installed { have.contains($0) }.map(\.name) == ["Terminal", "iTerm"])
    }

    @Test func preferredIsTheStoredOneWhileInstalled() {
        let inst = Terminals.installed { ["com.googlecode.iterm2", "com.apple.Terminal"].contains($0) }
        #expect(Terminals.preferred(stored: "com.googlecode.iterm2", installed: inst)?.name == "iTerm")
        #expect(Terminals.preferred(stored: "com.mitchellh.ghostty", installed: inst)?.name == "Terminal")
        #expect(Terminals.preferred(stored: nil, installed: inst)?.name == "Terminal")
        #expect(Terminals.preferred(stored: nil, installed: []) == nil)
    }

    @Test func worktreeRowOffersAShell() {
        let r = WorktreeRow(id: "/tmp/p/mail/.claude/worktrees/a", title: "mail › a", repo: "/tmp/p/mail", branch: nil,
                            blockers: [], dirty: 0, ahead: 0, secretLike: [], liveSession: false, size: 1, ageDays: 1)
        #expect(r.actions.contains(.shell("Open in Terminal", path: r.id)))
    }

    @Test func shellRunsThroughActions() {
        let a = FakeActions(existing: ["/tmp/x"])
        #expect(RowAction.shell("Open in Terminal", path: "/tmp/x").perform(with: a))
        #expect(a.shells == ["/tmp/x"])
        #expect(!RowAction.shell("Open in Terminal", path: "/tmp/gone").perform(with: a)) // "No longer exists"
    }
}
```

- [ ] **Step 2: Run** `swift test --filter TerminalsTests 2>&1 | tail -10` → compile failure.
- [ ] **Step 3: Implement.** `Sources/MonitorUI/Terminals.swift`:

```swift
import Foundation

public struct TerminalApp: Equatable, Identifiable, Sendable {
    public var bundleId: String
    public var name: String
    public var id: String { bundleId }
}

/// Terminal apps "Open in Terminal" can use, and which one it uses.
public enum Terminals {
    /// In the order the first installed one becomes the default.
    public static let known = [
        TerminalApp(bundleId: "com.apple.Terminal", name: "Terminal"),
        TerminalApp(bundleId: "com.googlecode.iterm2", name: "iTerm"),
        TerminalApp(bundleId: "com.mitchellh.ghostty", name: "Ghostty"),
        TerminalApp(bundleId: "dev.warp.Warp-Stable", name: "Warp"),
        TerminalApp(bundleId: "com.github.wez.wezterm", name: "WezTerm"),
        TerminalApp(bundleId: "net.kovidgoyal.kitty", name: "kitty"),
        TerminalApp(bundleId: "org.alacritty", name: "Alacritty"),
    ]
    /// UserDefaults key of the last terminal picked from the button's menu.
    public static let defaultsKey = "terminal.app"

    public static func installed(_ isInstalled: (String) -> Bool) -> [TerminalApp] {
        known.filter { isInstalled($0.bundleId) }
    }

    /// The stored pick while it is installed, else the first installed one.
    public static func preferred(stored: String?, installed: [TerminalApp]) -> TerminalApp? {
        installed.first { $0.bundleId == stored } ?? installed.first
    }
}
```

`Sources/MonitorUI/Rows.swift` — `RowAction`:

```swift
public enum RowAction: Equatable, Identifiable, Sendable {
    case reveal(String, path: String)
    case copy(String, text: String)
    /// Opens a terminal at the folder; the details pane draws it with a menu of the other terminals.
    case shell(String, path: String)

    public var title: String {
        switch self {
        case let .reveal(t, _), let .copy(t, _), let .shell(t, _): t
        }
    }
    public var id: String { title }
}
```

`WorktreeRow.actions`:

```swift
    public var actions: [RowAction] {
        [.reveal("Reveal in Finder", path: id), .shell("Open in Terminal", path: id), .copy("Copy path", text: id)]
    }
```

`Sources/MonitorUI/Actions.swift`: add `func openInTerminal(_ path: String) -> Bool` to the `Actions` protocol; in `SystemActions`:

```swift
    /// Opens the preferred installed terminal at `path`; false when the folder is gone.
    public func openInTerminal(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let ws = NSWorkspace.shared
        let installed = Terminals.installed { ws.urlForApplication(withBundleIdentifier: $0) != nil }
        guard let app = Terminals.preferred(stored: UserDefaults.standard.string(forKey: Terminals.defaultsKey),
                                            installed: installed),
              let appURL = ws.urlForApplication(withBundleIdentifier: app.bundleId) else { return false }
        ws.open([URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: appURL,
                configuration: NSWorkspace.OpenConfiguration())
        return true
    }
```

In `RowAction.perform`, add `case let .shell(_, path): return actions.openInTerminal(path)`; update its doc comment to "False only when a reveal or shell target is missing."

`Tests/MonitorUITests/NavigationTests.swift` `FakeActions`: add `var shells: [String] = []` and

```swift
    func openInTerminal(_ path: String) -> Bool {
        guard existing.contains(path) else { return false }
        shells.append(path)
        return true
    }
```

Fix any other test that asserted the old worktree `actions` list (grep `Reveal in Finder` in Tests).

- [ ] **Step 4: Run** `swift test --filter "TerminalsTests|NavigationTests|RowsTests" 2>&1 | tail -10` → pass. **Step 5: Commit** "Open in Terminal on worktree rows".

---

### Task 4: The outline table, window state and details

**Files:**
- Modify: `Sources/MonitorUI/Window/Tables.swift` (`TableOrders.worktrees`, `WorktreesTable`, new `TerminalButton`… no: `TerminalButton` goes in DetailView.swift)
- Modify: `Sources/MonitorUI/Window/MainWindow.swift`, `Sources/MonitorUI/Window/DetailView.swift`, `Sources/MonitorUI/Rows.swift` (remove `WorktreeRow.defaultOrder` if nothing else uses it)
- Modify tests: `Tests/MonitorUITests/TableOrderTests.swift:59`, `Tests/MonitorUITests/RowsTests.swift:136`
- Test: `Tests/MonitorUITests/WorktreeWindowTests.swift`

**Interfaces — Consumes:** Tasks 1–3.

- [ ] **Step 1: Failing tests** — `Tests/MonitorUITests/WorktreeWindowTests.swift` (hosting pattern copied from `TableOrderTests`):

```swift
import AppKit
import SwiftUI
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// The Worktrees section's expansion is the window's; a route to a worktree opens its project.
@MainActor @Suite struct WorktreeWindowTests {
    let now = 1_796_400_000.0

    func host(_ store: Store, _ e: WorktreeExpansion, select: String? = nil) -> NSWindow {
        let v = NSHostingView(rootView: MainWindow(store: store, actions: SystemActions(), section: .worktrees,
                                                   selectedId: select, expansion: e).frame(width: 1100, height: 640))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640), styleMask: [.titled],
                         backing: .buffered, defer: false)
        w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        v.layoutSubtreeIfNeeded(); v.displayIfNeeded()
        return w
    }

    @Test func aRouteToAWorktreeOpensItsProject() {
        let store = Store()
        let report = SampleReports.attention(now: now)
        store.show(report)
        // "admin" has only safe worktrees, so it starts collapsed.
        let target = Rows.worktrees(report).first { $0.projectName == "admin" }!
        let e = WorktreeExpansion()
        let g = WorktreeTree.group(WorktreeGroup.id(repo: target.repo), in: Rows.worktrees(report))!
        #expect(!e.isExpanded(g, filtering: false))
        let w = host(store, e, select: target.id)
        #expect(e.isExpanded(g, filtering: false))
        w.contentView = nil
    }

    @Test func expansionSurvivesCloseAndReopen() {
        let store = Store()
        let report = SampleReports.attention(now: now)
        store.show(report)
        let rows = Rows.worktrees(report)
        let g = WorktreeTree.group(WorktreeGroup.id(repo: rows.first { $0.projectName == "shop" }!.repo), in: rows)!
        let e = WorktreeExpansion()
        var w = host(store, e)
        e.set(g, expanded: false, filtering: false)
        w.contentView = nil // closing drops the views
        w = host(store, e)
        #expect(!e.isExpanded(g, filtering: false))
        w.contentView = nil
    }
}
```

Also change `TableOrderTests.swift:59` to `#expect(orders.worktrees == WorktreeNode.defaultOrder)` and `RowsTests.swift:136` to sort with an explicit `[ColumnComparator<WorktreeRow>(.size, order: .reverse)]` (keep what that test checks).

- [ ] **Step 2: Run** `swift test --filter WorktreeWindowTests 2>&1 | tail -10` → compile failure (`extra argument 'expansion'`).

- [ ] **Step 3: Implement.**

`Tables.swift` — in `TableOrders`: `var worktrees = WorktreeNode.defaultOrder` and in `reset()` `worktrees = WorktreeNode.defaultOrder`. Replace `WorktreesTable` with:

```swift
/// Worktrees under their project. `groups` come sorted (`WorktreeTree.groups`); the table only reports clicks on
/// its headers through `order`.
struct WorktreesTable: View {
    let groups: [WorktreeGroup]
    @Binding var selection: String?
    @Binding var order: [ColumnComparator<WorktreeNode>]
    let isExpanded: (WorktreeGroup) -> Binding<Bool>
    var body: some View {
        Table(of: WorktreeNode.self, selection: $selection, sortOrder: $order) {
            TableColumn("Worktree", sortUsing: ColumnComparator<WorktreeNode>(.worktree)) { n in
                switch n {
                case let .project(g):
                    (Text(g.name).fontWeight(.semibold) + Text(" (\(g.count))").foregroundStyle(.secondary)).lineLimit(1)
                case let .worktree(w): Text(w.name).lineLimit(1)
                }
            }
            TableColumn("Status", sortUsing: ColumnComparator<WorktreeNode>(.status)) { n in
                switch n {
                case let .project(g): Pill(g.statusText, tint: g.allSafe ? .green : .orange)
                case let .worktree(w): Pill(w.status, tint: w.isSafe ? .green : .orange)
                }
            }.width(140)
            TableColumn("Size", sortUsing: ColumnComparator<WorktreeNode>(.size)) { n in
                switch n {
                case let .project(g): Text(g.sizeText).monospacedDigit()
                case let .worktree(w): Text(w.sizeText).monospacedDigit()
                }
            }.width(80)
            TableColumn("Modified", sortUsing: ColumnComparator<WorktreeNode>(.modified)) { n in
                switch n {
                case let .project(g): Text(g.modifiedText).monospacedDigit()
                case let .worktree(w): Text(w.modifiedText).monospacedDigit()
                }
            }.width(70)
        } rows: {
            ForEach(groups) { g in
                DisclosureTableRow(WorktreeNode.project(g), isExpanded: isExpanded(g)) {
                    ForEach(g.children) { w in TableRow(WorktreeNode.worktree(w)) }
                }
            }
        }
    }
}
```

(If `Text + Text` with `.foregroundStyle` does not compile, use `HStack(spacing: 4) { Text(g.name).fontWeight(.semibold); Text("(\(g.count))").foregroundStyle(.secondary) }`.)

`MainWindow.swift`:
1. Add `@State private var expansion: WorktreeExpansion` with comment "Open projects of the Worktrees table, kept here for the same reason"; init parameter `expansion: WorktreeExpansion = WorktreeExpansion()` (after `filters`), `_expansion = State(initialValue: expansion)`.
2. Generic `table` gets a parameter `visibleIds: (([Row]) -> [String])? = nil` before `make`; `let shownIds = visibleIds?(shown) ?? shown.map(\.id)` with comment "Rows on screen: a collapsed project's worktrees are not, so their selection is dropped".
3. The `.worktrees` case:

```swift
            case .worktrees:
                if r.leftovers == nil { scanning } else {
                    let rows = Rows.worktrees(r)
                    let filtering = WorktreeExpansion.isFiltering(filter)
                    let open = { (g: WorktreeGroup) in expansion.isExpanded(g, filtering: filtering) }
                    table(rows, chips: Chips.worktrees(rows), visibleIds: { shown in
                        WorktreeTree.visibleIds(WorktreeTree.groups(shown, all: rows, order: orders.worktrees), expanded: open)
                    }) { shown in
                        WorktreesTable(groups: WorktreeTree.groups(shown, all: rows, order: orders.worktrees),
                                       selection: $selection, order: Bindable(orders).worktrees,
                                       isExpanded: { g in Binding(get: { open(g) },
                                                                  set: { expansion.set(g, expanded: $0, filtering: filtering) }) })
                    }
                }
```

4. In `apply(_:)`, after `selection = r.selectedId`:

```swift
        // A routed worktree inside a collapsed project would be dropped as not shown.
        if r.section == .worktrees, let id = r.selectedId,
           let w = store.report.map(Rows.worktrees)?.first(where: { $0.id == id }) {
            expansion.reveal(repo: w.repo)
        }
```

5. On the `body` chain, next to `.onChange(of: section)`:

```swift
        // Toggles made while filtering last only as long as the filter.
        .onChange(of: WorktreeExpansion.isFiltering(filters.text[.worktrees] ?? "")) { _, on in
            if !on { expansion.filterCleared() }
        }
```

`DetailView.swift`:
1. `.worktrees` case of `selected(now:)`:

```swift
        case .worktrees:
            let rows = Rows.worktrees(r)
            if let g = WorktreeTree.group(id, in: rows) {
                return Selected(title: g.name, subtitle: Fmt.plural(g.count, "worktree"), facts: g.facts, actions: [])
            }
            return rows.first { $0.id == id }
                .map { Selected(title: $0.title, subtitle: $0.status, facts: $0.facts, actions: $0.actions) }
```

2. In the actions `ForEach`, replace `Button(a.title) { run(a) }` with:

```swift
                                if case .shell = a { TerminalButton { run(a) } } else { Button(a.title) { run(a) } }
```

3. Add at the end of the file:

```swift
/// "Open in <terminal>", with the other installed terminals in its menu; a pick from the menu is remembered.
struct TerminalButton: View {
    let open: () -> Void
    @AppStorage(Terminals.defaultsKey) private var stored = ""

    var body: some View {
        let installed = Terminals.installed { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        let current = Terminals.preferred(stored: stored, installed: installed)
        let others = installed.filter { $0 != current }
        let title = "Open in \(current?.name ?? "Terminal")"
        if others.isEmpty {
            Button(title, action: open)
        } else {
            Menu {
                ForEach(others) { t in
                    Button("Open in \(t.name)") { stored = t.bundleId; open() }
                }
            } label: { Text(title) } primaryAction: { open() }
            .fixedSize()
        }
    }
}
```

(`import AppKit` if `NSWorkspace` is not visible in DetailView.swift.)

- [ ] **Step 4: Run** `swift test --filter "WorktreeWindowTests|TableOrderTests|RowsTests|SectionFiltersTests|WindowLayoutTests|NavigationTests" 2>&1 | tail -15` → pass. Then `swift build 2>&1 | grep -E "error|warning: " | head` → none new.
- [ ] **Step 5: Snapshot sanity** — `swift run CCSessionMonitor --snapshot /tmp/wt-outline.png --window worktrees --width 1100` (uses sample data? check `Snapshot.swift`; if it reads real ~/.claude, skip this step — the controller does the on-screen check). Commit "Worktrees table: worktrees nested under their project".

---

### Task 5: Docs

**Files:** `README.md` (line ~61, the window description).

- [ ] Add one sentence after the window section list: "In Worktrees, worktrees sit under their project (count, total size, safe count); projects with a blocked worktree start expanded, and a worktree's details offer Open in Terminal (the last terminal picked from its menu, else Terminal)." Commit "README: worktrees grouped by project".
