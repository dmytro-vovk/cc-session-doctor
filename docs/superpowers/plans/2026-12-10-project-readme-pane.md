# Project README in the details pane — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Projects section: with a project selected and no row selected, the details inspector renders that project's README.

**Architecture:** `Readme` (SessionMonitorCore) finds and reads the file with a size cap. `MarkdownBlocks` (MonitorUI) turns text into blocks with inline `AttributedString`s. `Store.readme(for:)` caches a parsed `ReadmeDoc` per project path, loading off the main actor once per inventory (full scan), keeping the old value while re-reading. `DetailView` shows `ReadmeView` instead of the summary line.

**Tech Stack:** Swift 6, SwiftUI (macOS 15), swift-testing.

Spec: `docs/superpowers/specs/2026-12-10-project-readme-pane-design.md`.

## Global Constraints

- Work only in the worktree `/Users/me/Projects/cc-session-monitor/.claude/worktrees/readme-pane` (branch `feat/readme-pane`). Edit only files listed in its `.claude-scope`.
- Tests use temp dirs only; never touch `~/.claude`, `~/Projects` or the Trash. Never log README content.
- Size cap 256 KiB (`Readme.maxBytes = 256 * 1024`). Lookup order (case-insensitive): `README.md`, `README`, `README.markdown`.
- No network: images become alt text; links kept only for http/https/mailto.
- Run tests with `swift test --filter <Suite> 2>&1 | tail -30`. Known flaky on main under load: `CacheSaveTests.aFullScanWithNothingNewDoesNotRewriteTheCache` — ignore.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

---

### Task 1: `Readme` lookup and capped read (Core)

**Files:**
- Create: `Sources/SessionMonitorCore/Readme.swift`
- Test: `Tests/SessionMonitorCoreTests/ReadmeTests.swift`

**Interfaces — Produces:** `public struct Readme: Sendable, Equatable { fileName: String; text: String; truncated: Bool }`, `Readme.maxBytes`, `Readme.find(in: String) -> URL?`, `Readme.load(at: URL, maxBytes: Int = maxBytes) -> Readme?`, `Readme.load(inProject: String) -> Readme?`.

- [ ] **Step 1: Write the failing test**

```swift
import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct ReadmeTests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("readme-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func write(_ d: URL, _ name: String, _ s: String) throws {
        try s.write(to: d.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    @Test func prefersMarkdownThenPlainThenLongExtensionIgnoringCase() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.markdown", "c")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "README.markdown")
        try write(d, "Readme", "b")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "Readme")
        try write(d, "readme.MD", "a")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "readme.MD")
    }

    @Test func noReadmeAndADirectoryNamedLikeOneIsSkipped() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        #expect(Readme.find(in: d.path) == nil)
        try FileManager.default.createDirectory(at: d.appendingPathComponent("README.md"), withIntermediateDirectories: false)
        #expect(Readme.find(in: d.path) == nil)
        try write(d, "README", "x")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "README")
    }

    @Test func aSymlinkToAFileCounts() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "intro.md", "# Hi\n")
        try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("README.md").path, withDestinationPath: "intro.md")
        #expect(Readme.load(inProject: d.path)?.text == "# Hi\n")
    }

    @Test func missingFolderGivesNothing() {
        #expect(Readme.load(inProject: "/nonexistent-\(UUID().uuidString)") == nil)
    }

    @Test func readsASmallFileWhole() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.md", "# Hi\n\ntext\n")
        #expect(Readme.load(inProject: d.path) == Readme(fileName: "README.md", text: "# Hi\n\ntext\n", truncated: false))
    }

    @Test func anEmptyReadmeCountsAsNone() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.md", "  \n\n")
        #expect(Readme.load(inProject: d.path) == nil)
    }

    @Test func cutsAtTheLastFullLineInsideTheCap() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.md", "aaaa\nbbbb\ncccc\n")
        let r = try #require(Readme.load(at: d.appendingPathComponent("README.md"), maxBytes: 12))
        #expect(r.text == "aaaa\nbbbb\n")
        #expect(r.truncated)
    }

    @Test func invalidUTF8IsReplacedNotRejected() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try Data([0x41, 0xFF, 0x42, 0x0A]).write(to: d.appendingPathComponent("README"))
        #expect(Readme.load(inProject: d.path)?.text == "A\u{FFFD}B\n")
    }
}
```

- [ ] **Step 2: Run** `swift test --filter ReadmeTests 2>&1 | tail -20` — expect compile failure (`Readme` not defined). Save the output for the report.

- [ ] **Step 3: Implement** `Sources/SessionMonitorCore/Readme.swift`:

```swift
import Foundation

/// A project's README, read for the window's details pane. Held in memory only: never logged, never cached on disk.
public struct Readme: Sendable, Equatable {
    public var fileName: String
    public var text: String
    /// The file was longer than the cap; `text` ends at the last full line inside it.
    public var truncated: Bool

    public init(fileName: String, text: String, truncated: Bool) {
        self.fileName = fileName; self.text = text; self.truncated = truncated
    }

    public static let maxBytes = 256 * 1024
    /// Lower-cased names, in order of preference.
    static let names = ["readme.md", "readme", "readme.markdown"]

    /// The README directly in `dir` (not in subfolders), names matched ignoring case, in the order
    /// README.md, README, README.markdown. Only a regular file counts (a symlink to one does).
    public static func find(in dir: String) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        for want in names {
            for e in entries.sorted() where e.lowercased() == want {
                let url = base.appendingPathComponent(e)
                let real = url.resolvingSymlinksInPath()
                if (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return url }
            }
        }
        return nil
    }

    /// Reads at most `maxBytes`; nil when unreadable or blank. Invalid UTF-8 is replaced, not rejected.
    public static func load(at url: URL, maxBytes: Int = maxBytes) -> Readme? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var data: Data
        do { data = try h.read(upToCount: maxBytes + 1) ?? Data() } catch { return nil }
        let truncated = data.count > maxBytes
        if truncated {
            data = Data(data.prefix(maxBytes))
            if let nl = data.lastIndex(of: 0x0A) { data = Data(data[...nl]) }
        }
        let text = String(decoding: data, as: UTF8.self)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Readme(fileName: url.lastPathComponent, text: text, truncated: truncated)
    }

    /// The README of the project folder at `dir`, if it has one.
    public static func load(inProject dir: String) -> Readme? {
        find(in: dir).flatMap { load(at: $0) }
    }
}
```

- [ ] **Step 4: Run** `swift test --filter ReadmeTests 2>&1 | tail -20` — expect all 8 pass.
- [ ] **Step 5: Commit** `git add Sources/SessionMonitorCore/Readme.swift Tests/SessionMonitorCoreTests/ReadmeTests.swift && git commit -m "Readme: find and read a project's README with a size cap"`

---

### Task 2: `MarkdownBlocks` parser (MonitorUI)

**Files:**
- Create: `Sources/MonitorUI/Markdown.swift`
- Test: `Tests/MonitorUITests/MarkdownTests.swift`

**Interfaces — Produces:** `public enum MarkdownBlock: Equatable, Sendable` (cases below), `MarkdownBlocks.parse(_ src: String) -> [MarkdownBlock]`, `MarkdownBlocks.inline(_ s: String) -> AttributedString`.

- [ ] **Step 1: Write the failing test**

```swift
import Foundation
import Testing
@testable import MonitorUI

@Suite struct MarkdownTests {
    func flat(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.map {
            switch $0 {
            case .heading(let l, let t): "h\(l):\(String(t.characters))"
            case .paragraph(let t): "p:\(String(t.characters))"
            case .item(let m, let d, let t): "i\(d)\(m):\(String(t.characters))"
            case .code(let s): "code:\(s)"
            case .quote(let t): "q:\(String(t.characters))"
            case .rule: "hr"
            }
        }
    }

    @Test func splitsAReadmeIntoBlocks() {
        let src = """
        <p align="center"><img src="https://x/logo.png"></p>

        # Title #

        Some **bold** text
        continues here.

        - one
        - two
          - nested
        1. first
        - [x] done
        - [ ] todo

        > quoted
        > more

        ```swift
        let x = 1

        ```
        ---
        Setext
        ======
        | a | b |
        |---|---|
        | 1 | 2 |
        """
        #expect(flat(MarkdownBlocks.parse(src)) == [
            "h1:Title", "p:Some bold text continues here.", "i0•:one", "i0•:two", "i1•:nested",
            "i01.:first", "i0☑:done", "i0☐:todo", "q:quoted more", "code:let x = 1", "hr", "h1:Setext",
            "code:| a | b |\n| 1 | 2 |",
        ])
    }

    @Test func aListItemTakesItsContinuationLines() {
        #expect(flat(MarkdownBlocks.parse("- first line\n  second line\n\nafter")) == ["i0•:first line second line", "p:after"])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(flat(MarkdownBlocks.parse("```\nabc\n  def")) == ["code:abc\n  def"])
    }

    @Test func imagesBecomeAltTextAndOnlyWebAndMailLinksStayLive() throws {
        let blocks = MarkdownBlocks.parse("![Logo](https://x/l.png) see [docs](https://ex.com/d), [local](docs/x.md), [mail](mailto:a@b.c) <b>x</b> <https://auto.example>")
        guard case .paragraph(let t) = try #require(blocks.first) else { Issue.record("not a paragraph"); return }
        #expect(String(t.characters) == "Logo see docs, local, mail x https://auto.example")
        let links = t.runs.compactMap(\.link)
        #expect(links.contains(URL(string: "https://ex.com/d")!))
        #expect(links.contains(URL(string: "mailto:a@b.c")!))
        #expect(!links.contains { $0.scheme == nil })
        #expect(t.runs.allSatisfy { $0.imageURL == nil })
    }

    @Test func badInlineMarkdownFallsBackToPlainText() {
        #expect(flat(MarkdownBlocks.parse("a [b](")) == ["p:a [b]("])
    }
}
```

Note: if `<https://auto.example>` does not come out as `https://auto.example` with Foundation's inline parser, rewrite autolinks `<scheme://…>` to `[url](url)` in `inline` before parsing (the test is the contract).

- [ ] **Step 2: Run** `swift test --filter MarkdownTests 2>&1 | tail -20` — expect compile failure.

- [ ] **Step 3: Implement** `Sources/MonitorUI/Markdown.swift`:

```swift
import Foundation

/// One block of a README for the details pane.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: AttributedString)
    /// `marker` is "•", "☐", "☑" or the list number with its dot ("1."); `depth` counts nesting from 0.
    case item(marker: String, depth: Int, text: AttributedString)
    case paragraph(AttributedString)
    case code(String)
    case quote(AttributedString)
    case rule
}

/// A small block parser for READMEs, not full CommonMark: ATX and setext headings, paragraphs, bullet,
/// numbered and task lists, fenced code, quotes, rules; tables are kept as written in a code block.
/// Inline styling (bold, italic, code, links) comes from Foundation's inline-only Markdown. Images become
/// their alt text and HTML tags are dropped, so nothing is ever fetched.
public enum MarkdownBlocks {
    public static func parse(_ src: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var para: [String] = [], quote: [String] = [], table: [String] = []
        var item: (marker: String, depth: Int, lines: [String])?
        var code: [String]?
        var fence: Character = "`"

        func flush() {
            if !para.isEmpty { out.append(.paragraph(inline(para.joined(separator: " ")))); para = [] }
            if !quote.isEmpty { out.append(.quote(inline(quote.joined(separator: " ")))); quote = [] }
            if !table.isEmpty { out.append(.code(table.joined(separator: "\n"))); table = [] }
            if let i = item { out.append(.item(marker: i.marker, depth: i.depth, text: inline(i.lines.joined(separator: " ")))); item = nil }
        }
        func endCode(_ lines: [String]) {
            var l = lines
            while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
            out.append(.code(l.joined(separator: "\n")))
        }

        for raw in src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if var c = code {
                if t.count >= 3, t.allSatisfy({ $0 == fence }) { endCode(c); code = nil } else { c.append(raw); code = c }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { flush(); fence = t.first!; code = []; continue }
            if t.isEmpty { flush(); continue }
            if !quote.isEmpty, !t.hasPrefix(">") { flush() }
            if !table.isEmpty, !t.hasPrefix("|") { flush() }
            if isHTMLLine(t) { continue }
            if let h = atxHeading(t) { flush(); out.append(.heading(level: h.level, text: inline(h.text))); continue }
            if !para.isEmpty, t.allSatisfy({ $0 == "=" }) || t.allSatisfy({ $0 == "-" }) {
                let text = para.joined(separator: " "); para = []
                out.append(.heading(level: t.first == "=" ? 1 : 2, text: inline(text))); continue
            }
            if isRule(t) { flush(); out.append(.rule); continue }
            if t.hasPrefix(">") { if quote.isEmpty { flush() }; quote.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces)); continue }
            if t.hasPrefix("|") {
                if table.isEmpty { flush() }
                if !t.allSatisfy({ "|-: ".contains($0) }) { table.append(t) } // the |---|---| line goes
                continue
            }
            if let li = listItem(raw) { flush(); item = (li.marker, li.depth, [li.text]); continue }
            if item != nil { item!.lines.append(t) } else { para.append(t) }
        }
        if let c = code { endCode(c) }
        flush()
        return out
    }

    static func isHTMLLine(_ t: String) -> Bool {
        t.wholeMatch(of: /<\/?[A-Za-z][A-Za-z0-9]*(\s[^>]*)?\/?>.*/) != nil || t.hasPrefix("<!--")
    }

    static func atxHeading(_ t: String) -> (level: Int, text: String)? {
        guard let m = t.wholeMatch(of: /(#{1,6})\s+(.*?)(\s+#+)?\s*/) else { return nil }
        return (m.output.1.count, String(m.output.2))
    }

    static func isRule(_ t: String) -> Bool {
        let s = t.filter { $0 != " " }
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    static func listItem(_ raw: String) -> (marker: String, depth: Int, text: String)? {
        guard let m = raw.wholeMatch(of: /([ \t]*)([-*+]|\d{1,9}[.)])\s+(.*)/) else { return nil }
        let indent = m.output.1.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        var marker = String(m.output.2)
        var text = String(m.output.3)
        if "-*+".contains(marker) {
            marker = "•"
            if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) }
            else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4) }
        } else {
            marker = String(marker.dropLast()) + "."
        }
        return (marker, min(indent / 2, 4), text)
    }

    /// Inline Markdown of one block. Images become their alt text, HTML tags go, and only http, https and
    /// mailto links stay clickable (a relative link has nothing to open).
    public static func inline(_ s: String) -> AttributedString {
        var text = s.replacing(/!\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
        text = text.replacing(/!\[([^\]]*)\]\[[^\]]*\]/) { String($0.output.1) }
        text = text.replacing(/<\/?[A-Za-z][A-Za-z0-9]*(\s[^>]*)?\/?>/) { _ in "" }
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var a = (try? AttributedString(markdown: text, options: opts)) ?? AttributedString(text)
        let dead = a.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link else { return nil }
            return ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? nil : run.range
        }
        for r in dead { a[r].link = nil }
        for run in a.runs where run.imageURL != nil { a[run.range].imageURL = nil }
        return a
    }
}
```

Caution: the last `for run in a.runs where … { a[…] = … }` mutates while iterating; if the compiler or runtime objects, collect the ranges first as done for `dead`.

- [ ] **Step 4: Run** `swift test --filter MarkdownTests 2>&1 | tail -30` — all pass. Adjust parser (not tests) on failure; if a test expectation is genuinely wrong, stop and report rather than editing it.
- [ ] **Step 5: Commit** `git add Sources/MonitorUI/Markdown.swift Tests/MonitorUITests/MarkdownTests.swift && git commit -m "MarkdownBlocks: small block parser for READMEs"`

---

### Task 3: README cache on `Store`

**Files:**
- Modify: `Sources/MonitorUI/Store.swift` (inventory `didSet` at line 17; new section at the end of the class, after `projectRow`)
- Test: `Tests/MonitorUITests/ReadmePaneTests.swift`

**Interfaces — Consumes:** `Readme.load(inProject:)`, `MarkdownBlocks.parse`. **Produces:** `public struct ReadmeDoc: Equatable, Sendable { fileName; truncated; blocks }` with `init(_ r: Readme)`, `public enum ReadmeState: Equatable { case loading, missing, loaded(ReadmeDoc) }`, `Store.readme(for projectId: String) -> ReadmeState?`, internal `Store.readmeLoader`, `Store.readmeTask(forPath:)`.

- [ ] **Step 1: Write the failing test**

```swift
import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}

/// The details pane shows the selected project's README. It is read off the main actor once per project
/// and per full scan (a new inventory), never on fast refreshes or row selection.
@MainActor @Suite struct ReadmePaneTests {
    let now = 1_796_400_000.0

    func setUp() throws -> (Store, URL, ReadCounter) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("readme-pane-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = Store()
        let counter = ReadCounter()
        store.readmeLoader = { path in counter.bump(); return Readme.load(inProject: path).map(ReadmeDoc.init) }
        store.show(SampleReports.attention(now: now), inventory: inventory(dir.path))
        return (store, dir, counter)
    }

    func inventory(_ dir: String) -> ProjectInventory {
        ProjectInventory(projects: [
            Project(id: "repo:\(dir)", kind: .repo, name: "x", path: dir),
            Project(id: "gone:/nope", kind: .gone, name: "nope", path: "/nope"),
            Project(id: "norepo", kind: .noRepo, name: "No repo", path: nil),
        ], generatedAt: now)
    }

    func settle(_ store: Store, _ dir: URL) async { await store.readmeTask(forPath: dir.path)?.value }

    @Test func readsOnceThenServesTheCache() async throws {
        let (store, dir, counter) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        try "# Hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let id = "repo:\(dir.path)"
        #expect(store.readme(for: id) == .loading)
        await settle(store, dir)
        guard case .loaded(let doc)? = store.readme(for: id) else { Issue.record("not loaded"); return }
        #expect(doc.fileName == "README.md")
        #expect(doc.blocks.count == 1)
        _ = store.readme(for: id); _ = store.readme(for: id)
        store.show(SampleReports.attention(now: now)) // a refresh without a new inventory
        _ = store.readme(for: id)
        await settle(store, dir)
        #expect(counter.count == 1)
    }

    @Test func aProjectWithoutAReadmeIsMissing() async throws {
        let (store, dir, _) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = store.readme(for: "repo:\(dir.path)")
        await settle(store, dir)
        #expect(store.readme(for: "repo:\(dir.path)") == .missing)
    }

    @Test func noRepoGoneAndUnknownProjectsAreNeverRead() throws {
        let (store, dir, counter) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        #expect(store.readme(for: "norepo") == nil)
        #expect(store.readme(for: "gone:/nope") == nil)
        #expect(store.readme(for: ProjectRows.goneId) == nil)
        #expect(store.readme(for: "repo:/elsewhere") == nil)
        #expect(counter.count == 0)
    }

    @Test func aNewInventoryRereadsKeepingTheOldTextMeanwhile() async throws {
        let (store, dir, counter) = try setUp(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("README.md"), id = "repo:\(dir.path)"
        try "# One\n".write(to: file, atomically: true, encoding: .utf8)
        _ = store.readme(for: id); await settle(store, dir)
        let first = store.readme(for: id)
        try "# Two\n".write(to: file, atomically: true, encoding: .utf8)
        store.show(SampleReports.attention(now: now), inventory: inventory(dir.path)) // a full scan
        #expect(store.readme(for: id) == first) // no flash back to the summary while re-reading
        await settle(store, dir)
        guard case .loaded(let doc)? = store.readme(for: id), case .heading(_, let t) = doc.blocks.first else {
            Issue.record("not reloaded"); return
        }
        #expect(String(t.characters) == "Two")
        #expect(counter.count == 2)
    }
}
```

- [ ] **Step 2: Run** `swift test --filter ReadmePaneTests 2>&1 | tail -20` — expect compile failure.

- [ ] **Step 3: Implement.** In `Store.swift` change line 17 to:

```swift
    @Published public private(set) var inventory: ProjectInventory? { didSet { projectsInputs &+= 1; readmeGen &+= 1 } }
```

Add before the class (after imports) or at file end:

```swift
/// A README parsed for the details pane.
public struct ReadmeDoc: Equatable, Sendable {
    public var fileName: String
    public var truncated: Bool
    public var blocks: [MarkdownBlock]
    public init(_ r: Readme) { fileName = r.fileName; truncated = r.truncated; blocks = MarkdownBlocks.parse(r.text) }
}

public enum ReadmeState: Equatable {
    case loading, missing
    case loaded(ReadmeDoc)
}
```

Add inside `Store`, after `projectRow`:

```swift
    // MARK: README of the selected project

    /// Bumped with each new inventory (a full scan): cached READMEs are read again, once, when next asked for.
    private var readmeGen = 0
    /// Per project path. Not @Published: `objectWillChange` is sent only when a read changes what is shown.
    private var readmeCache: [String: (gen: Int, state: ReadmeState)] = [:]
    private var readmeTasks: [String: Task<Void, Never>] = [:]
    /// Reads and parses one project's README; runs off the main actor. Replaced in tests.
    var readmeLoader: @Sendable (String) -> ReadmeDoc? = { Readme.load(inProject: $0).map(ReadmeDoc.init) }

    /// The README of a repo project for the details pane; nil for "No repo", gone and unknown projects.
    /// Starts a read the first time a project is asked for, and once after each full scan; until it
    /// finishes, the last value read (or `.loading`) is returned.
    public func readme(for projectId: String) -> ReadmeState? {
        guard let p = inventory?.projects.first(where: { $0.id == projectId }), p.kind == .repo, let dir = p.path else { return nil }
        let entry = readmeCache[dir]
        if entry?.gen != readmeGen, readmeTasks[dir] == nil { startReadme(dir) }
        return entry?.state ?? .loading
    }

    /// The running read for a project folder (tests).
    func readmeTask(forPath dir: String) -> Task<Void, Never>? { readmeTasks[dir] }

    private func startReadme(_ dir: String) {
        let gen = readmeGen, load = readmeLoader
        readmeTasks[dir] = Task { [weak self] in
            let doc = await Task.detached(priority: .utility) { load(dir) }.value
            guard let self else { return }
            self.readmeTasks[dir] = nil
            let state: ReadmeState = doc.map { .loaded($0) } ?? .missing
            if self.readmeCache[dir]?.state != state { self.objectWillChange.send() }
            self.readmeCache[dir] = (gen, state)
        }
    }
```

Note: `readme(for:)` is called during view body evaluation; it only mutates non-published storage there, and the published change happens later inside the task, so SwiftUI does not warn about publishing during a view update.

- [ ] **Step 4: Run** `swift test --filter ReadmePaneTests 2>&1 | tail -20` and `swift test --filter ProjectsMemoTests 2>&1 | tail -5` — all pass.
- [ ] **Step 5: Commit** `git add Sources/MonitorUI/Store.swift Tests/MonitorUITests/ReadmePaneTests.swift && git commit -m "Store: cache the selected project's README per full scan"`

---

### Task 4: Show it in the details pane, docs

**Files:**
- Create: `Sources/MonitorUI/Window/ReadmeView.swift`
- Modify: `Sources/MonitorUI/Window/DetailView.swift` (add `projectId`, replace the `else` branch of `body`)
- Modify: `Sources/MonitorUI/Window/MainWindow.swift:68` (pass `projectId`)
- Modify: `README.md` (window paragraph near line 60-66; the "what it reads" table near line 85-93)

- [ ] **Step 1: Create `ReadmeView.swift`:**

```swift
import SwiftUI

/// A project's README in the details pane, when no row of its page is selected.
struct ReadmeView: View {
    let doc: ReadmeDoc

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text(doc.fileName).font(.caption).foregroundStyle(.secondary)
                ForEach(Array(doc.blocks.enumerated()), id: \.offset) { _, b in block(b) }
                if doc.truncated {
                    Text("README truncated at \(Readme.maxBytes / 1024) KB").font(.caption).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder func block(_ b: MarkdownBlock) -> some View {
        switch b {
        case .heading(let level, let t):
            Text(t).font(level == 1 ? .title2 : level == 2 ? .title3 : .headline).bold().padding(.top, 4)
        case .paragraph(let t):
            Text(t).fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let depth, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(.secondary)
                Text(t).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 14)
        case .code(let s):
            ScrollView(.horizontal) {
                Text(s).font(.system(.callout, design: .monospaced)).padding(8)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .quote(let t):
            Text(t).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
        case .rule:
            Divider()
        }
    }
}
```

`ReadmeView.swift` imports only SwiftUI; add `import SessionMonitorCore` for `Readme.maxBytes`.

- [ ] **Step 2: DetailView.** Add `let projectId: String?` after `selectedId` (keep memberwise init order: `store, actions, section, selectedId, projectId`) with doc comment `/// The project the Projects page shows; its README fills the pane when no row is selected.` Replace the `} else {` summary branch in `body` with:

```swift
            } else if section == .projects, let projectId, case .loaded(let doc)? = store.readme(for: projectId) {
                ReadmeView(doc: doc)
            } else {
                Text(Summaries.text(section, store.report) ?? "")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
```

Update the type's doc comment: "…the section summary (in Projects, the project's README) when nothing is selected…".

- [ ] **Step 3: MainWindow line 68:**

```swift
            Group { if store.windowShown { DetailView(store: store, actions: actions, section: section, selectedId: selection,
                                                      projectId: section == .projects ? store.projectList().flatMap { ProjectRows.effectiveId(storedProject, in: $0) } : nil) } }
```

Fix any other `DetailView(` call sites (`grep -rn "DetailView(" Sources Tests`).

- [ ] **Step 4: README.md.** In the window paragraph (after "a details inspector on the right…" sentence ends) add: "In Projects, with no row selected, the inspector shows the project's README (README.md, README or README.markdown at the repo root, first 256 KB, rendered without fetching images)." In the table of what it reads, add a row: `| \`README.md\` / \`README\` / \`README.markdown\` at a repo root | The selected project's README for the details pane; read only when shown, first 256 KB, kept in memory only. |` (match the table's column count and style).

- [ ] **Step 5: Build and run all tests**

Run: `swift build 2>&1 | grep -E "error|warning: .*(Readme|Markdown|DetailView)" | head; swift test 2>&1 | tail -15` — build clean, all suites pass except possibly the known flaky `CacheSaveTests` timing test. Report test counts.

- [ ] **Step 6: Commit** `git add -A Sources README.md && git commit -m "Projects: show the project's README in the details pane"`
