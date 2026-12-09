# Removal Sheet Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild the "Move N items to the Trash?" sheet as an idiomatic macOS confirmation: an alert-style header with a summary, a compact list with one row per item (details behind a disclosure), sized to its content, and a short result view.

**Architecture:** All wording lives in pure functions in `RemovalText` (unit-tested). A new `RemovalRequest.build` turns the ticked rows into the sheet's rows (title, icon, tone, size copied from the Projects page; transcripts covered by a ticked folder folded into it). `RemovalSheet` only lays these out; removal itself (`Store.remove`, `Remover`) is unchanged.

**Tech Stack:** Swift 6, SwiftUI on macOS 15, swift-testing (`@Test`, `#expect`), `swift build` / `swift test`.

Spec: `docs/superpowers/specs/2026-12-09-removal-sheet-redesign-design.md` (read it before Task 1).

## Global Constraints

- Return never removes anything: the destructive button has no `.defaultAction` shortcut.
- The destructive button is disabled until every worktree's ignored files are listed, and stays disabled when a listing failed.
- Cancel calls `onClose(nil)` (keeps the ticks); it is the only way out of the preview. The sheet never closes by itself.
- A worktree row shows its ignored files with the row collapsed (never behind the disclosure).
- Sheet width 520 pt, height fits its content; the item list is at most 320 pt tall and scrolls past that.
- Message: "Move N items to the Trash?"; with any branch "Remove N items?". Button: "Move to Trash" / "Remove" (no count).
- Kind words: Worktree, Branch, Transcript, Gone folder, File history, Task output, Session folder.
- Short losses: worktree "git record dropped"; branch "merged into <default>"; transcript "can't be resumed"; gone folder "N sessions can't be resumed"; file history "rewind lost"; task output "logs removed"; session folder "nothing lost". A nil default name reads "the default branch".
- Committed tests never touch the real Trash, `~/.claude` or `~/Projects`: no test in this plan calls `Store.remove` with real items or `RemovalSheet.start()`.
- Commit trailer, exactly: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Run tests with `swift test --filter <Suite> 2>&1 | tail -20`; never dump full logs. The full suite is `swift test 2>&1 | tail -30`. Two timing tests in `BatchCTests` are known flaky on main (about 1 run in 6); re-run once if only those fail.

Two plan decisions that refine the spec (reviewers: these are deliberate):
- **List height** uses `ViewThatFits(in: .vertical)` (plain stack, else a 320 pt `ScrollView`) instead of measuring with `onGeometryChange`. Same result (fits content, capped at 320, re-fits when a row expands), but synchronous, so the offscreen snapshot's fitting height is right on the first layout.
- **The no-default-shortcut and Cancel rules** stay as code with a comment, checked by hand in Task 4: SwiftUI offers no way to read a button's shortcut or press it from a unit test. `RemovalSheet.ready` keeps its existing unit test.

---

### Task 1: Wording functions in `RemovalText`

**Files:**
- Modify: `Sources/MonitorUI/RemovalText.swift`
- Test: `Tests/MonitorUITests/RemovalTextTests.swift`

**Interfaces:**
- Consumes: `RemovalItem`, `RemovalResult`, `RemovalOutcome` (SessionMonitorCore), `Fmt.plural(_:_:)`, `Fmt.bytes(_:)` (MonitorUI/Model.swift).
- Produces (all `public static` on `RemovalText`):
  - `kindLabel(_ item: RemovalItem) -> String`
  - `message(_ items: [RemovalItem], count: Int) -> String`
  - `informative(_ items: [RemovalItem], bytes: Int64, sizeUnknown: Bool, defaultName: String?) -> String`
  - `shortLoss(_ item: RemovalItem, defaultName: String?, sessions: Int = 0, coveredTranscripts: Int = 0) -> String`
  - `secondaryLine(_ item: RemovalItem, bytes: Int64?, defaultName: String?, sessions: Int = 0, coveredTranscripts: Int = 0) -> String`
  - `styled(_ s: String) -> AttributedString` (git/claude commands in monospaced caption)
  - `listingFailed(_ names: [String]) -> String?`
  - `allRemoved(_ results: [RemovalResult]) -> Bool`
  - `finishedMessage(_ results: [RemovalResult], count: Int) -> String`
  - `finishedDetail(_ results: [RemovalResult]) -> String`
  - `reason(_ r: RemovalResult) -> String?`
  - `entry(...)` keeps its signature; its texts lose backticks; transcript and gone-folder `loses` gain the original-path sentence.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/MonitorUITests/RemovalTextTests.swift`, inside `RemovalTextTests`:

```swift
    let wt = RemovalItem.worktree(path: "/r/.claude/worktrees/a", repo: "/r")
    let branch = RemovalItem.branch(repo: "/r", name: "wa", tip: "0123", afterWorktree: nil)
    let transcript = RemovalItem.transcript(sessionId: "abcdef0123", paths: ["/c/p/abcdef0123.jsonl"])
    let folder = RemovalItem.goneFolder(path: "/c/projects/-x")
    let history = RemovalItem.leftover(kind: .fileHistory, sessionId: "s", path: "/h")

    @Test func messageSaysRemoveOnlyWithBranches() {
        #expect(RemovalText.message([wt], count: 1) == "Move 1 item to the Trash?")
        #expect(RemovalText.message([wt, branch], count: 2) == "Remove 2 items?")
    }

    @Test func informativeListsEachLossOnceInOrder() {
        let all = RemovalText.informative([history, transcript, branch, wt, folder, wt], bytes: 2048, sizeUnknown: false, defaultName: "main")
        #expect(all == "\(Fmt.bytes(2048)). Worktrees lose git's record of them; branches are deleted, their commits stay in main; "
                + "transcripts can no longer be resumed; file history loses rewind. The rest can be put back from the Trash.")
        #expect(RemovalText.informative([wt], bytes: 2048, sizeUnknown: true, defaultName: nil)
                == "At least \(Fmt.bytes(2048)). Worktrees lose git's record of them. Files can be put back from the Trash.")
        #expect(RemovalText.informative([branch], bytes: 0, sizeUnknown: false, defaultName: nil)
                == "Branches are deleted, their commits stay in the default branch.")
        #expect(RemovalText.informative([.leftover(kind: .sessionEnv, sessionId: "s", path: "/e")], bytes: 0, sizeUnknown: false,
                                        defaultName: nil) == "Files can be put back from the Trash.")
    }

    @Test func kindLabelsAndShortLosses() {
        #expect([wt, branch, transcript, folder, history].map(RemovalText.kindLabel)
                == ["Worktree", "Branch", "Transcript", "Gone folder", "File history"])
        #expect(RemovalText.kindLabel(.leftover(kind: .taskOutput, sessionId: "s", path: "/t")) == "Task output")
        #expect(RemovalText.kindLabel(.leftover(kind: .sessionEnv, sessionId: "s", path: "/e")) == "Session folder")
        #expect(RemovalText.shortLoss(wt, defaultName: "main") == "git record dropped")
        #expect(RemovalText.shortLoss(branch, defaultName: nil) == "merged into the default branch")
        #expect(RemovalText.shortLoss(transcript, defaultName: nil) == "can't be resumed")
        #expect(RemovalText.shortLoss(folder, defaultName: nil, sessions: 3) == "3 sessions can't be resumed")
        #expect(RemovalText.shortLoss(folder, defaultName: nil, sessions: 1, coveredTranscripts: 2)
                == "1 session can't be resumed · includes 2 transcripts")
        #expect(RemovalText.shortLoss(history, defaultName: nil) == "rewind lost")
        #expect(RemovalText.shortLoss(.leftover(kind: .taskOutput, sessionId: "s", path: "/t"), defaultName: nil) == "logs removed")
        #expect(RemovalText.shortLoss(.leftover(kind: .sessionEnv, sessionId: "s", path: "/e"), defaultName: nil) == "nothing lost")
    }

    @Test func secondaryLineOmitsBranchSizeAndSaysWhenUnknown() {
        #expect(RemovalText.secondaryLine(wt, bytes: 2048, defaultName: nil) == "Worktree · \(Fmt.bytes(2048)) · git record dropped")
        #expect(RemovalText.secondaryLine(wt, bytes: nil, defaultName: nil) == "Worktree · size unknown · git record dropped")
        #expect(RemovalText.secondaryLine(branch, bytes: 0, defaultName: "main") == "Branch · merged into main")
    }

    @Test func entriesHaveNoBackticksAndTranscriptsSayWhereTheyWork() {
        for item in [wt, branch, transcript, folder, history] {
            let e = RemovalText.entry(id: "x", item, defaultName: "main", ignored: nil)
            #expect(!(e.steps + [e.loses]).joined().contains("`"))
        }
        #expect(RemovalText.entry(id: "x", transcript, defaultName: nil, ignored: nil).loses.hasSuffix("it works again only at its original path"))
        #expect(RemovalText.entry(id: "x", folder, defaultName: nil, ignored: nil).loses.hasSuffix("its transcripts work again only at their original path"))
    }

    @Test func styledMarksCommandsMonospaced() {
        let s = RemovalText.styled("Then git worktree remove drops git's record")
        #expect(s.runs.count == 3)
        #expect(String(s.characters) == "Then git worktree remove drops git's record")
        #expect(RemovalText.styled("Move /a to the Trash").runs.count == 1)
    }

    @Test func listingFailedNamesEveryWorktree() {
        #expect(RemovalText.listingFailed([]) == nil)
        #expect(RemovalText.listingFailed(["a", "b"]) == "The ignored files of a, b could not be listed: untick them to remove the rest.")
    }

    @Test func finishedTextsCountAsThePreviewDid() {
        let done = [RemovalResult(item: wt, outcome: .removed, trashed: [TrashedPath(original: "/r/.claude/worktrees/a", inTrash: nil)]),
                    RemovalResult(item: folder, outcome: .removed, trashed: [TrashedPath(original: "/c/projects/-x", inTrash: nil)]),
                    RemovalResult(item: transcript, outcome: .removed)] // went with its folder: not an item
        #expect(RemovalText.allRemoved(done))
        #expect(RemovalText.finishedMessage(done, count: 2) == "2 items moved to the Trash")
        #expect(RemovalText.finishedMessage([RemovalResult(item: branch, outcome: .removed)], count: 1) == "1 item removed")
        let mixed = done + [RemovalResult(item: branch, outcome: .skipped("moved since the preview")),
                            RemovalResult(item: history, outcome: .partial("folder moved; its settings stay"))]
        #expect(!RemovalText.allRemoved(mixed))
        #expect(RemovalText.finishedMessage(mixed, count: 4) == "2 of 4 items removed")
        #expect(RemovalText.finishedDetail(mixed) == "1 skipped, 1 partly done:")
        #expect(RemovalText.finishedDetail(Array(mixed.prefix(4))) == "1 skipped:")
        #expect(RemovalText.reason(mixed[3]) == "Skipped: moved since the preview")
        #expect(RemovalText.reason(mixed[4]) == "Partly done: folder moved; its settings stay")
        #expect(RemovalText.reason(mixed[0]) == nil)
    }
```

Also change the existing assertion in `worktreeEntrySaysTrashThenRecordAndWhatIsLost` — it still passes (`contains("git worktree remove")`), leave it. In `transcriptFolderAndLeftoverEntries` the `loses.contains("claude --resume")` check still passes; leave it.

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter RemovalTextTests 2>&1 | tail -20`
Expected: build FAILS with "type 'RemovalText' has no member 'message'" (and the other new names).

- [ ] **Step 3: Implement**

In `Sources/MonitorUI/RemovalText.swift`: change `import Foundation` to

```swift
import Foundation
import SessionMonitorCore
import SwiftUI
```

(keep the single existing `import SessionMonitorCore`; do not duplicate it).

In `entry(...)` change exactly these strings:
- worktree step 2: `"Then git worktree remove drops git's record of it, only if nothing is left at the path"`
- transcript loses: `"claude --resume of this session, its entry in the desktop app's list, its history in this app; it works again only at its original path"`
- gone folder loses: `"every session in it: resume, the desktop app's list, history in this app; its transcripts work again only at their original path"`

Leave `footer` in place for now (the old sheet still uses it; Task 3 removes it).

Add, inside `enum RemovalText`, after `ignoredLines`:

```swift
    /// The word for an item's kind in the sheet's rows.
    public static func kindLabel(_ item: RemovalItem) -> String {
        switch item {
        case .worktree: "Worktree"
        case .branch: "Branch"
        case .transcript: "Transcript"
        case .goneFolder: "Gone folder"
        case let .leftover(kind, _, _):
            switch kind {
            case .fileHistory: "File history"
            case .taskOutput: "Task output"
            case .sessionEnv: "Session folder"
            }
        }
    }

    static func isBranch(_ i: RemovalItem) -> Bool { if case .branch = i { true } else { false } }

    /// A branch is deleted, not moved: with one, the sheet says "Remove".
    public static func message(_ items: [RemovalItem], count: Int) -> String {
        items.contains(where: isBranch) ? "Remove \(Fmt.plural(count, "item"))?" : "Move \(Fmt.plural(count, "item")) to the Trash?"
    }

    /// The header's sentences: total size, what is lost (each kind once, fixed order), where things can be put back.
    public static func informative(_ items: [RemovalItem], bytes: Int64, sizeUnknown: Bool, defaultName: String?) -> String {
        var sentences: [String] = []
        if bytes > 0 { sentences.append((sizeUnknown ? "At least " : "") + Fmt.bytes(bytes) + ".") }
        var clauses: [String] = []
        if items.contains(where: { if case .worktree = $0 { true } else { false } }) {
            clauses.append("worktrees lose git's record of them")
        }
        if items.contains(where: isBranch) {
            clauses.append("branches are deleted, their commits stay in \(defaultName ?? "the default branch")")
        }
        if items.contains(where: { switch $0 { case .transcript, .goneFolder: true; default: false } }) {
            clauses.append("transcripts can no longer be resumed")
        }
        if items.contains(where: { if case .leftover(.fileHistory, _, _) = $0 { true } else { false } }) {
            clauses.append("file history loses rewind")
        }
        if !clauses.isEmpty {
            let s = clauses.joined(separator: "; ")
            sentences.append(s.prefix(1).uppercased() + s.dropFirst() + ".")
        }
        if items.contains(where: { !isBranch($0) }) {
            sentences.append(items.contains(where: isBranch) ? "The rest can be put back from the Trash." : "Files can be put back from the Trash.")
        }
        return sentences.joined(separator: " ")
    }

    public static func shortLoss(_ item: RemovalItem, defaultName: String?, sessions: Int = 0, coveredTranscripts: Int = 0) -> String {
        switch item {
        case .worktree: return "git record dropped"
        case .branch: return "merged into \(defaultName ?? "the default branch")"
        case .transcript: return "can't be resumed"
        case .goneFolder:
            let s = "\(Fmt.plural(sessions, "session")) can't be resumed"
            return coveredTranscripts > 0 ? s + " · includes \(Fmt.plural(coveredTranscripts, "transcript"))" : s
        case let .leftover(kind, _, _):
            switch kind {
            case .fileHistory: return "rewind lost"
            case .taskOutput: return "logs removed"
            case .sessionEnv: return "nothing lost"
            }
        }
    }

    /// A row's second line: "<Kind> · <size> · <short loss>" (no size for a branch).
    public static func secondaryLine(_ item: RemovalItem, bytes: Int64?, defaultName: String?, sessions: Int = 0,
                                     coveredTranscripts: Int = 0) -> String {
        var parts = [kindLabel(item)]
        if !isBranch(item) { parts.append(bytes.map(Fmt.bytes) ?? "size unknown") }
        parts.append(shortLoss(item, defaultName: defaultName, sessions: sessions, coveredTranscripts: coveredTranscripts))
        return parts.joined(separator: " · ")
    }

    static let commands = ["git worktree remove", "claude --resume"]

    /// A step or loss with its commands in monospaced type (instead of backticks).
    public static func styled(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for c in commands {
            var from = a.startIndex
            while let r = a[from...].range(of: c) {
                a[r].swiftUI.font = Font.caption.monospaced() // the SwiftUI attribute, not AppKit's
                from = r.upperBound
            }
        }
        return a
    }

    public static func listingFailed(_ names: [String]) -> String? {
        names.isEmpty ? nil : "The ignored files of \(names.joined(separator: ", ")) could not be listed: untick them to remove the rest."
    }

    /// Items removed as the user counts them: a transcript that went with its folder (nothing of its own moved)
    /// is part of that folder.
    static func removedCount(_ results: [RemovalResult]) -> Int {
        results.filter { r in
            guard r.outcome == .removed else { return false }
            if case .transcript = r.item { return !r.trashed.isEmpty }
            return true
        }.count
    }

    public static func allRemoved(_ results: [RemovalResult]) -> Bool { results.allSatisfy { $0.outcome == .removed } }

    /// `count`: the preview's item count.
    public static func finishedMessage(_ results: [RemovalResult], count: Int) -> String {
        if allRemoved(results) {
            return results.contains(where: { isBranch($0.item) }) ? "\(Fmt.plural(count, "item")) removed"
                                                                 : "\(Fmt.plural(count, "item")) moved to the Trash"
        }
        return "\(removedCount(results)) of \(Fmt.plural(count, "item")) removed"
    }

    /// "1 skipped, 1 partly done:" above the list of what was not done.
    public static func finishedDetail(_ results: [RemovalResult]) -> String {
        let skipped = results.filter { if case .skipped = $0.outcome { true } else { false } }.count
        let partial = results.filter { if case .partial = $0.outcome { true } else { false } }.count
        var parts: [String] = []
        if skipped > 0 { parts.append("\(skipped) skipped") }
        if partial > 0 { parts.append("\(partial) partly done") }
        return parts.joined(separator: ", ") + ":"
    }

    public static func reason(_ r: RemovalResult) -> String? {
        switch r.outcome {
        case .removed: nil
        case .skipped(let why): "Skipped: \(why)"
        case .partial(let why): "Partly done: \(why)"
        }
    }
```

Then make `summary` use the shared count: replace its `let removed = results.filter { ... }` block and `["Removed \(removed.count)"]` with `var parts = ["Removed \(removedCount(results))"]` (delete the old `removed` constant).

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter RemovalTextTests 2>&1 | tail -20`
Expected: all RemovalTextTests pass (the old five plus the eight new ones); check the count in the output.

- [ ] **Step 5: Commit**

```bash
git add Sources/MonitorUI/RemovalText.swift Tests/MonitorUITests/RemovalTextTests.swift
git commit -m "RemovalText: wording for the redesigned removal sheet

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: `RemovalRequest.build` — the sheet's rows

**Files:**
- Create: `Sources/MonitorUI/RemovalRequest.swift`
- Modify: `Sources/MonitorUI/Window/RemovalSheet.swift:1-14` (move `RemovalRequest` out)
- Modify: `Sources/MonitorUI/RemovalSelection.swift` (`Removable.sizeKnown`)
- Modify: `Sources/MonitorUI/Window/ProjectsView.swift` (`bar`, the "Review and move to Trash…" action)
- Modify: `Sources/CCSessionMonitor/main.swift` (`--sheet`)
- Modify: `Tests/MonitorUITests/RemovalSheetTests.swift` (`request()`)
- Test: `Tests/MonitorUITests/RemovalRequestTests.swift` (new)

**Interfaces:**
- Consumes: `Removable`, `RemovalSelection.bytes(_:_:)`, `ProjectItemRow` (`id`, `systemImage`, `iconHelp`, `tone`, `title`, `children`), `Tone`, `RemovalText.name(_:)`.
- Produces:
  - `public struct RemovalRow: Identifiable, Equatable, Sendable { id: String; item: RemovalItem; title: String; systemImage: String; tone: Tone; iconHelp: String; bytes: Int64?; sessions: Int; coveredTranscripts: Int }`
  - `public struct RemovalRequest: Identifiable { id: UUID; items: [(row: String, item: RemovalItem)]; rows: [RemovalRow]; defaultName: String?; bytes: Int64; sizeUnknown: Bool; count: Int (computed = rows.count) }`
  - `public static func RemovalRequest.build(_ sel: Set<String>, _ rem: [String: Removable], rows: [ProjectItemRow], defaultName: String?) -> RemovalRequest`
  - `Removable.sizeKnown: Bool` (default `true`; `false` for a worktree with `sizeBytes == nil`)

- [ ] **Step 1: Write the failing tests**

Create `Tests/MonitorUITests/RemovalRequestTests.swift`:

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RemovalRequestTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    func row(_ id: String, _ title: String, children: [ProjectItemRow] = []) -> ProjectItemRow {
        ProjectItemRow(id: id, group: .transcripts, systemImage: "doc.text", iconHelp: "help \(title)", tone: .done, title: title,
                       children: children)
    }

    /// A ticked gone folder f covering transcript S1 (all its files in f) and partly S2 (one file in f, one elsewhere),
    /// a worktree never measured, and a branch.
    func fixture() -> (Set<String>, [String: Removable], [ProjectItemRow]) {
        let rem: [String: Removable] = [
            "p|folder:/c/f": Removable(item: .goneFolder(path: "/c/f"), bytes: 30, requires: ["p|session:S1", "p|session:S2"],
                                       safe: false, paths: ["/c/f"], covered: ["/c/f/S1.jsonl": 10, "/c/f/S2.jsonl": 5, "/c/f/S3.jsonl": 1]),
            "p|session:S1": Removable(item: .transcript(sessionId: "S1", paths: ["/c/f/S1.jsonl"]), bytes: 10, safe: false,
                                      paths: ["/c/f/S1.jsonl"]),
            "p|session:S2": Removable(item: .transcript(sessionId: "S2", paths: ["/c/f/S2.jsonl", "/c/g/S2.jsonl"]), bytes: 5 + 4,
                                      safe: false, paths: ["/c/f/S2.jsonl", "/c/g/S2.jsonl"]),
            "p|worktree:/r/w": Removable(item: .worktree(path: "/r/w", repo: "/r"), bytes: 0, safe: true, paths: ["/r/w"], sizeKnown: false),
            "p|branch:b": Removable(item: .branch(repo: "/r", name: "b", tip: "1", afterWorktree: nil), bytes: 0, safe: true),
        ]
        let rows = [row("p|worktree:/r/w", "w"), row("p|branch:b", "b"),
                    row("group", "Transcripts", children: [row("p|session:S1", "first"), row("p|session:S2", "second")]),
                    row("p|folder:/c/f", "f")]
        return (Set(rem.keys), rem, rows)
    }

    @Test func coveredTranscriptsFoldIntoTheirFolder() {
        let (sel, rem, rows) = fixture()
        let r = RemovalRequest.build(sel, rem, rows: rows, defaultName: "main")
        #expect(r.rows.map(\.id) == ["p|worktree:/r/w", "p|branch:b", "p|session:S2", "p|folder:/c/f"]) // page order, S1 folded
        #expect(r.count == RemovalSelection.count(sel, rem))
        #expect(r.items.count == 5) // the remover still gets S1, with its folder
        let f = r.rows.last!
        #expect(f.sessions == 3 && f.coveredTranscripts == 1)
    }

    @Test func rowSizesAddUpToTheTotal() {
        let (sel, rem, rows) = fixture()
        let r = RemovalRequest.build(sel, rem, rows: rows, defaultName: nil)
        #expect(r.bytes == RemovalSelection.bytes(sel, rem))
        #expect(r.rows.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) } == r.bytes)
        #expect(r.rows.first { $0.id == "p|session:S2" }?.bytes == 4) // its file in f is counted with f
        #expect(r.rows.first?.bytes == nil && r.sizeUnknown) // the unmeasured worktree
    }

    @Test func titleIconAndToneComeFromThePageRow() {
        let (sel, rem, rows) = fixture()
        let r = RemovalRequest.build(sel, rem, rows: rows, defaultName: nil)
        let s2 = r.rows.first { $0.id == "p|session:S2" }!
        #expect(s2.title == "second" && s2.systemImage == "doc.text" && s2.tone == .done && s2.iconHelp == "help second")
        // A ticked row the page did not pass in still gets a row, named by RemovalText.name.
        let r2 = RemovalRequest.build(["p|branch:b"], rem, rows: [], defaultName: nil)
        #expect(r2.rows.map(\.title) == ["b"])
    }

    @Test func unmeasuredWorktreeIsNotSizeKnown() {
        var inv = SampleProjects.inventory(now: now)
        let pi = inv.projects.firstIndex { $0.id == shop }!
        let wi = inv.projects[pi].worktrees.firstIndex(where: \.safeToRemove)!
        inv.projects[pi].worktrees[wi].sizeBytes = nil
        let rem = RemovalSelection.removables(shop, inv, report: SampleReports.attention(now: now))
        #expect(rem["\(shop)|worktree:\(inv.projects[pi].worktrees[wi].path)"]?.sizeKnown == false)
    }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter RemovalRequestTests 2>&1 | tail -20`
Expected: build FAILS ("type 'RemovalRequest' has no member 'build'", "extra argument 'sizeKnown'").

- [ ] **Step 3: Implement**

`Sources/MonitorUI/RemovalSelection.swift`: in `struct Removable`, after `covered`, add

```swift
    /// false: a worktree whose size was never measured (`bytes` is then 0, not its size).
    public var sizeKnown = true
```

and in `removables(...)` change the worktree line to pass it:

```swift
                out["\(p.id)|worktree:\(w.path)"] = Removable(item: .worktree(path: w.path, repo: w.repo), bytes: w.sizeBytes ?? 0,
                                                              safe: true, paths: [w.path], sizeKnown: w.sizeBytes != nil)
```

`Sources/MonitorUI/Window/RemovalSheet.swift`: delete the `/// What the user asked to remove...` comment and the whole `public struct RemovalRequest { ... }` (lines 4-14). The sheet still reads `request.items`, `request.defaultName` and `request.count`, which the new type keeps.

Create `Sources/MonitorUI/RemovalRequest.swift`:

```swift
import Foundation
import SessionMonitorCore

/// One row of the removal sheet: an item as the user counts it, shown as on the Projects page.
public struct RemovalRow: Identifiable, Equatable, Sendable {
    /// The page row's id.
    public var id: String
    public var item: RemovalItem
    public var title: String
    public var systemImage: String
    public var tone: Tone
    public var iconHelp: String
    /// What removing this row frees, each file counted once; nil for a worktree never measured.
    public var bytes: Int64?
    /// A gone folder: the sessions in it, and the ticked transcript rows that go with it.
    public var sessions = 0
    public var coveredTranscripts = 0
}

/// What the user asked to remove. Copied from the page when the sheet opens, so it stays right after the rows go.
public struct RemovalRequest: Identifiable {
    public let id = UUID()
    /// Everything to remove, in page order. A transcript covered by a ticked folder is here too (it goes with
    /// the folder) but has no row of its own.
    public var items: [(row: String, item: RemovalItem)]
    public var rows: [RemovalRow]
    public var defaultName: String?
    /// `RemovalSelection.bytes`: each file once.
    public var bytes: Int64
    /// Some worktree's size was never measured: `bytes` is a lower bound.
    public var sizeUnknown: Bool
    /// Items as the user counts them (`RemovalSelection.count`).
    public var count: Int { rows.count }

    public static func build(_ sel: Set<String>, _ rem: [String: Removable], rows pageRows: [ProjectItemRow],
                             defaultName: String?) -> RemovalRequest {
        let page = pageRows.flatMap { [$0] + $0.children }
        let byId = Dictionary(page.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let onPage = page.map(\.id).filter { sel.contains($0) && rem[$0] != nil }
        let seen = Set(onPage)
        // Page order; a ticked row the page did not pass in goes last.
        let ids = onPage + sel.filter { rem[$0] != nil && !seen.contains($0) }.sorted()
        // Files of ticked gone folders: path → bytes (as RemovalSelection.bytes/count).
        let covered = ids.compactMap { rem[$0] }.reduce(into: [String: Int64]()) { $0.merge($1.covered) { a, _ in a } }
        var rows: [RemovalRow] = []
        var folded: [String: Int] = [:]
        for id in ids {
            let r = rem[id]!
            var bytes: Int64? = r.sizeKnown ? r.bytes : nil
            if case .transcript = r.item {
                if !r.paths.isEmpty, r.paths.allSatisfy({ covered[$0] != nil }) {
                    // Goes with its folder: counted there, no row.
                    if let f = ids.first(where: { rem[$0]!.covered[r.paths[0]] != nil }) { folded[f, default: 0] += 1 }
                    continue
                }
                bytes = max(0, r.bytes - r.paths.reduce(Int64(0)) { $0 + (covered[$1] ?? 0) })
            }
            let p = byId[id]
            var sessions = 0
            if case .goneFolder = r.item { sessions = r.covered.count }
            rows.append(RemovalRow(id: id, item: r.item, title: p?.title ?? RemovalText.name(r.item),
                                   systemImage: p?.systemImage ?? "doc", tone: p?.tone ?? .idle, iconHelp: p?.iconHelp ?? "",
                                   bytes: bytes, sessions: sessions))
        }
        for i in rows.indices { rows[i].coveredTranscripts = folded[rows[i].id] ?? 0 }
        return RemovalRequest(items: ids.map { (row: $0, item: rem[$0]!.item) }, rows: rows, defaultName: defaultName,
                              bytes: RemovalSelection.bytes(sel, rem), sizeUnknown: rows.contains { $0.bytes == nil })
    }
}
```

`Sources/MonitorUI/Window/ProjectsView.swift`, in `bar(...)`, replace the button's action body (the `let order = ...` line and the `request = RemovalRequest(...)` statement) with:

```swift
                request = RemovalRequest.build(sel, rem, rows: rows, defaultName: defaultName)
```

`Sources/CCSessionMonitor/main.swift`, in the `--sheet` branch, replace

```swift
        let request = RemovalRequest(items: ids.map { (row: $0, item: rem[$0]!.item) }, defaultName: "main")
```

with

```swift
        let request = RemovalRequest.build(Set(ids), rem, rows: ProjectRows.page(pid, inv, report: report, now: now),
                                           defaultName: "main")
```

(`ids` stays as it is; everything after it reads `request.items`, which is unchanged.)

`Tests/MonitorUITests/RemovalSheetTests.swift`, replace the body of `request()` with:

```swift
        let inv = SampleProjects.inventory(now: now), report = SampleReports.attention(now: now)
        let rem = RemovalSelection.removables(shop, inv, report: report)
        return RemovalRequest.build(RemovalSelection.allSafe(rem), rem, rows: ProjectRows.page(shop, inv, report: report, now: now),
                                    defaultName: "main")
```

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter 'RemovalRequestTests|RemovalSheetTests|RemovalSelectionTests|ProjectsMemoTests' 2>&1 | tail -20`
Expected: all pass; RemovalRequestTests shows 4 tests run.

Mutation check: in `build`, change `continue` (the covered-transcript branch) to nothing (delete the line), run `swift test --filter RemovalRequestTests 2>&1 | tail -5`, expect `coveredTranscriptsFoldIntoTheirFolder` and `rowSizesAddUpToTheTotal` to FAIL; restore.

- [ ] **Step 5: Commit**

```bash
git add Sources/MonitorUI/RemovalRequest.swift Sources/MonitorUI/RemovalSelection.swift Sources/MonitorUI/Window/RemovalSheet.swift \
        Sources/MonitorUI/Window/ProjectsView.swift Sources/CCSessionMonitor/main.swift \
        Tests/MonitorUITests/RemovalRequestTests.swift Tests/MonitorUITests/RemovalSheetTests.swift
git commit -m "Removal request carries the sheet's rows

Title, icon, tone and size copied from the page row; transcripts that
go with a ticked folder fold into it; unmeasured worktrees stay unknown.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: The redesigned `RemovalSheet`

**Files:**
- Modify: `Sources/MonitorUI/Window/RemovalSheet.swift` (whole view after the struct header)
- Modify: `Sources/MonitorUI/RemovalText.swift` (delete `footer`)
- Modify: `Sources/CCSessionMonitor/main.swift` (snapshot size of `--sheet`)
- Test: `Tests/MonitorUITests/RemovalSheetTests.swift`

**Interfaces:**
- Consumes: everything Task 1 and Task 2 produce; `Tone.color` (internal extension in `ProjectsView.swift`); `Store.ignoredSummaries(_:)`, `Store.remove(_:)`, `Store.removalProgress`, `Store.fullScanning`; `Snapshot.png(_:width:height:chrome:)` (height nil = fitting height).
- Produces: `RemovalSheet` with the same `init(store:request:ignored:phase:onClose:)` and `Phase`; `static func ready(worktrees:ignored:)` unchanged; new `static func notDone(_ results: [RemovalResult], rows: [RemovalRow]) -> [(row: RemovalRow, reason: String)]`; `static let listCap: CGFloat = 320`.

- [ ] **Step 1: Write the failing tests**

In `Tests/MonitorUITests/RemovalSheetTests.swift` add `import AppKit` at the top, then replace `sheetRendersPreviewAndResults` with:

```swift
    /// Height in points of a snapshot rendered 520 pt wide (the bitmap may be @2x).
    func height(_ png: Data?) -> Double {
        guard let png, let rep = NSBitmapImageRep(data: png) else { return 0 }
        return Double(rep.pixelsHigh) * 520 / Double(rep.pixelsWide)
    }

    func ignoredFor(_ r: RemovalRequest, _ s: IgnoredSummary) -> [String: IgnoredSummary] {
        Dictionary(uniqueKeysWithValues: r.items.compactMap { e -> (String, IgnoredSummary)? in
            if case .worktree(let p, _) = e.item { return (p, s) }
            return nil
        })
    }

    @Test func sheetFitsItsContent() {
        let store = Store()
        let full = request()
        let ok = IgnoredSummary(top: [.init(path: ".build/", bytes: 400 << 20)], restCount: 2, restBytes: 8 << 10, failed: false)
        var one = full
        one.items = Array(full.items.prefix(1)); one.rows = Array(full.rows.prefix(1))
        let small = height(Snapshot.png(RemovalSheet(store: store, request: one, ignored: ignoredFor(one, ok), onClose: { _ in }), width: 520))
        #expect(small > 100 && small < 330) // one row: no empty gap (the old sheet was a fixed 480)
        var many = full
        many.rows = (0..<40).map { i in var r = full.rows[0]; r.id = "\(i)"; return r }
        let big = height(Snapshot.png(RemovalSheet(store: store, request: many, ignored: ignoredFor(many, ok), onClose: { _ in }), width: 520))
        #expect(big > small && big < Double(RemovalSheet.listCap) + 260) // the list stops at 320 and scrolls
    }

    @Test func sheetRendersEveryPhase() {
        let store = Store()
        let r = request()
        let removed = r.items.map { RemovalResult(item: $0.item, outcome: .removed, trashed: [TrashedPath(original: "/x/\($0.row)", inTrash: nil)]) }
        var mixed = removed
        mixed[0].outcome = .skipped("moved since the preview")
        mixed[1].outcome = .partial("folder moved; git still lists the worktree")
        for phase: RemovalSheet.Phase in [.preview, .running, .done(removed), .done(mixed)] {
            let png = Snapshot.png(RemovalSheet(store: store, request: r, ignored: [:], phase: phase, onClose: { _ in }), width: 520)
            #expect((png?.count ?? 0) > 10_000)
        }
        // A mixed selection: everything removable on the page, so a branch and a gone folder with its transcripts.
        let inv = SampleProjects.inventory(now: now), report = SampleReports.attention(now: now)
        let rem = RemovalSelection.removables(shop, inv, report: report)
        let all = RemovalRequest.build(Set(rem.keys), rem, rows: ProjectRows.page(shop, inv, report: report, now: now), defaultName: "main")
        #expect(all.items.contains { RemovalText.isBranch($0.item) })
        #expect(all.rows.contains { if case .goneFolder = $0.item { true } else { false } })
        let png = Snapshot.png(RemovalSheet(store: store, request: all, ignored: [:], onClose: { _ in }), width: 520)
        #expect((png?.count ?? 0) > 10_000)
    }

    @Test func finishedListShowsOnlyWhatWasNotDone() {
        let r = request()
        var results = r.items.map { RemovalResult(item: $0.item, outcome: .removed) }
        results[1].outcome = .skipped("has new changes")
        let left = RemovalSheet.notDone(results, rows: r.rows)
        #expect(left.map { $0.row.item } == [results[1].item])
        #expect(left.map { $0.reason } == ["Skipped: has new changes"])
        // A result with no row of its own (a transcript folded into its folder) still shows, by name.
        let orphan = RemovalResult(item: .transcript(sessionId: "abcdef0123", paths: ["/c/f/a.jsonl"]), outcome: .skipped("in use"))
        #expect(RemovalSheet.notDone([orphan], rows: r.rows).map { $0.row.title } == ["session abcdef01"])
    }
```

Note: `request()` (from Task 2) must yield at least 2 items for `mixed`; the sample shop project's safe set has worktrees, branches and leftovers, so it does. If `#require` style is preferred, add `try #require(r.items.count >= 2)` and mark the test `throws`.

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter RemovalSheetTests 2>&1 | tail -20`
Expected: build FAILS ("type 'RemovalSheet' has no member 'listCap'" / "'notDone'").

- [ ] **Step 3: Implement**

`Sources/MonitorUI/RemovalText.swift`: delete the line `public static let footer = ...`.

`Sources/MonitorUI/Window/RemovalSheet.swift`: replace the whole file with:

```swift
import AppKit
import SessionMonitorCore
import SwiftUI

/// The confirmation for what the user ticked on the Projects page, laid out like an `NSAlert`: a summary up front,
/// one row per item with its steps behind a disclosure. Its destructive button is the only control in the app that
/// removes anything.
public struct RemovalSheet: View {
    public enum Phase: Equatable { case preview, running, done([RemovalResult]) }

    /// The item list's height cap; past it the list scrolls.
    static let listCap: CGFloat = 320

    @ObservedObject var store: Store
    let request: RemovalRequest
    let onClose: ([RemovalResult]?) -> Void
    @State private var ignored: [String: IgnoredSummary]
    @State private var phase: Phase
    @State private var expanded: Set<String> = []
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
    var listing: Bool { worktreePaths.contains { ignored[$0] == nil } }
    var hasBranch: Bool { request.items.contains { RemovalText.isBranch($0.item) } }

    func ignoredFor(_ item: RemovalItem) -> IgnoredSummary? {
        if case .worktree(let p, _) = item { return ignored[p] }
        return nil
    }

    /// The finished view's list: what was skipped or only partly done, each with why. A result with no row of
    /// its own (a transcript that was to go with its folder) gets one by name.
    static func notDone(_ results: [RemovalResult], rows: [RemovalRow]) -> [(row: RemovalRow, reason: String)] {
        results.compactMap { res in
            guard let why = RemovalText.reason(res) else { return nil }
            let row = rows.first { $0.item == res.item }
                ?? RemovalRow(id: RemovalText.name(res.item), item: res.item, title: RemovalText.name(res.item),
                              systemImage: "doc", tone: .idle, iconHelp: "", bytes: nil)
            return (row, why)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                alertIcon
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    subtitle
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            content
            buttons
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(phase != .preview)
        .task {
            if loadIgnored, !worktreePaths.isEmpty { ignored = await store.ignoredSummaries(worktreePaths) }
        }
    }

    var alertIcon: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage ?? NSImage())
            .resizable()
            .frame(width: 64, height: 64)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 24))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .yellow)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Warning")
    }

    var title: String {
        switch phase {
        case .preview: RemovalText.message(request.items.map(\.item), count: request.count)
        case .running: hasBranch ? "Removing…" : "Moving to the Trash…"
        case .done(let r): RemovalText.finishedMessage(r, count: request.count)
        }
    }

    @ViewBuilder var subtitle: some View {
        switch phase {
        case .preview:
            Text(RemovalText.informative(request.items.map(\.item), bytes: request.bytes, sizeUnknown: request.sizeUnknown,
                                         defaultName: request.defaultName))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .running:
            let p = store.removalProgress
            let total = max(p?.total ?? 1, 1)
            ProgressView(value: Double(p?.done ?? 0), total: Double(total))
            Text(store.fullScanning ? "Waiting for the scan to finish" : "Step \(min((p?.done ?? 0) + 1, total)) of \(total)")
                .font(.callout).foregroundStyle(.secondary)
        case .done(let r):
            if !RemovalText.allRemoved(r) {
                Text(RemovalText.finishedDetail(r)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder var content: some View {
        switch phase {
        case .preview:
            box { rowList(request.rows) { previewRow($0) } }
        case .running:
            box { rowList(request.rows) { rowLabel($0, secondary: secondary($0)) } }
                .disabled(true).opacity(0.6).accessibilityHidden(true)
        case .done(let r):
            let left = Self.notDone(r, rows: request.rows)
            if !left.isEmpty {
                box {
                    ForEach(Array(left.enumerated()), id: \.offset) { i, e in
                        if i > 0 { Divider() }
                        rowLabel(e.row, secondary: e.reason).padding(.horizontal, 10).padding(.vertical, 6)
                    }
                }
            }
            movedList(r)
        }
    }

    /// A bordered box as tall as its content, at most `listCap`; past that it scrolls.
    func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let stack = VStack(alignment: .leading, spacing: 0) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        return ViewThatFits(in: .vertical) {
            stack
            ScrollView { stack }.frame(height: Self.listCap)
        }
        .frame(maxHeight: Self.listCap)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
    }

    func rowList<Row: View>(_ rows: [RemovalRow], @ViewBuilder _ row: @escaping (RemovalRow) -> Row) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
            if i > 0 { Divider() }
            row(r).padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    func secondary(_ row: RemovalRow) -> String {
        RemovalText.secondaryLine(row.item, bytes: row.bytes, defaultName: request.defaultName, sessions: row.sessions,
                                  coveredTranscripts: row.coveredTranscripts)
    }

    func rowLabel(_ row: RemovalRow, secondary: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: row.systemImage).foregroundStyle(row.tone.color).frame(width: 16)
                .accessibilityLabel(row.iconHelp.isEmpty ? RemovalText.kindLabel(row.item) : row.iconHelp)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).lineLimit(1).truncationMode(.middle).help(row.title)
                Text(secondary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func previewRow(_ row: RemovalRow) -> some View {
        let entry = RemovalText.entry(id: row.id, row.item, defaultName: request.defaultName, ignored: ignoredFor(row.item))
        let open = Binding(get: { expanded.contains(row.id) },
                           set: { if $0 { expanded.insert(row.id) } else { expanded.remove(row.id) } })
        return DisclosureGroup(isExpanded: open) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(entry.steps, id: \.self) { Text(RemovalText.styled($0)) }
                Text(RemovalText.styled("Loses: " + entry.loses))
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 22)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                rowLabel(row, secondary: secondary(row))
                // Ignored files stay on screen with the row collapsed (HANDOFF: removal must show them).
                if case .worktree = row.item { ignoredLines(row.item) }
            }
        }
    }

    @ViewBuilder func ignoredLines(_ item: RemovalItem) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let s = ignoredFor(item) {
                ForEach(RemovalText.ignoredLines(s), id: \.self) { Text($0).foregroundStyle(s.failed ? Color.red : Color.secondary) }
            } else {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini).accessibilityLabel("Listing ignored files")
                    Text("Listing ignored files…").foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption)
        .padding(.leading, 22)
    }

    @ViewBuilder func movedList(_ r: [RemovalResult]) -> some View {
        let moved = r.flatMap(\.trashed)
        if !moved.isEmpty {
            DisclosureGroup("Moved to the Trash (\(Fmt.plural(moved.count, "path")))") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Use Finder's Put Back, or move them back to these paths.").font(.caption).foregroundStyle(.secondary)
                    box {
                        ForEach(moved, id: \.original) {
                            Text($0.original).font(.caption.monospaced()).textSelection(.enabled)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder var buttons: some View {
        switch phase {
        case .preview:
            if let failed = RemovalText.listingFailed(worktreePaths.filter { ignored[$0]?.failed == true }
                                                                   .map { ($0 as NSString).lastPathComponent }) {
                Text(failed).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if listing { ProgressView().controlSize(.small).accessibilityLabel("Listing ignored files") }
                Button("Cancel", role: .cancel) { onClose(nil) }.keyboardShortcut(.cancelAction)
                // No default-action shortcut: Return must not remove anything. Disabled until every worktree's
                // ignored files are on screen (HANDOFF), and for good when one listing failed.
                Button(hasBranch ? "Remove" : "Move to Trash", role: .destructive) { start() }
                    .disabled(!ignoredReady)
            }
        case .running:
            HStack {
                Spacer()
                Button("Cancel") {}.disabled(true)
                Button(hasBranch ? "Remove" : "Move to Trash") {}.disabled(true)
            }
        case .done(let r):
            HStack {
                Spacer()
                // Escape closes the finished view too; closing it removes nothing. One button can carry one
                // shortcut, so an invisible twin carries Escape.
                Button("") { onClose(r) }.keyboardShortcut(.cancelAction)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                Button("OK") { onClose(r) }.keyboardShortcut(.defaultAction)
            }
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

`Sources/CCSessionMonitor/main.swift`, `--sheet` branch: change the final `width: 560, height: 480)` of the `Snapshot.png(RemovalSheet(...)` call to `width: 520)` (height fits the content).

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter 'RemovalSheetTests|RemovalTextTests|RemovalRequestTests' 2>&1 | tail -20`
Expected: all pass. If `sheetFitsItsContent` fails on `small`, print the two heights (`print(small, big)` temporarily) before changing anything; the bound 330 is from the spec's "single item leaves no empty gap".

Then look at the sheet by eye:

```bash
swift build 2>&1 | tail -3 && D=$(mktemp -d) && for s in preview results; do .build/debug/CCSessionMonitor --snapshot "$D/$s.png" --sheet $s; done && echo "$D"
```

Read both PNGs (Read tool). Check: icon with yellow badge top left; bold message; grey informative text; bordered list with no empty space under the last row; worktree rows show the ignored lines; buttons bottom right "Cancel" "Move to Trash"/"Remove"; results shows "N of M items removed", the skipped row with its reason and the "Moved to the Trash (N paths)" disclosure.

- [ ] **Step 5: Full suite and commit**

Run: `swift test 2>&1 | tail -30` — expect all pass (see Global Constraints on the two flaky BatchCTests). Confirm the executed-test count did not drop compared with before Task 1 (461 listed with `swift test list`).

```bash
git add Sources/MonitorUI/Window/RemovalSheet.swift Sources/MonitorUI/RemovalText.swift Sources/CCSessionMonitor/main.swift \
        Tests/MonitorUITests/RemovalSheetTests.swift
git commit -m "Removal sheet laid out like a macOS alert

Summary up front, one row per item with steps behind a disclosure,
list sized to its content, short result view with the trashed paths.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: README and the live check

**Files:**
- Modify: `README.md:73` (one sentence)

- [ ] **Step 1: Update the README sentence**

In `README.md` line 73 replace

`"Review and move to Trash…" opens a preview with every step and what each item loses (a worktree's ignored files are listed).`

with

`"Review and move to Trash…" opens a confirmation: what is lost overall, then one row per item with what it loses (its exact steps behind a disclosure; a worktree's ignored files are always shown). When it is done it shows what was skipped, if anything, and the original path of everything moved to the Trash.`

Commit:

```bash
git add README.md
git commit -m "README: the redesigned removal sheet

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

- [ ] **Step 2: Live check (main agent, not a subagent)**

Build and install the app the way the project does (`scripts/make-app.sh`, then install as in earlier sessions), open the window on a project with removable rows, tick one safe item, press "Review and move to Trash…", and check by screenshot:
- height fits one row; the worktree row shows its ignored files collapsed;
- Return does nothing; Escape and Cancel close it and keep the tick;
- expanding a row shows steps with `git worktree remove` in monospaced type and the list grows.

Do not press "Move to Trash" on real data unless the user asks: the finished view is checked through the `--sheet results` snapshot instead.
