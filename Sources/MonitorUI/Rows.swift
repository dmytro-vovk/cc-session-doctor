import Foundation
import SessionMonitorCore

public struct Fact: Equatable, Identifiable, Sendable {
    public var label: String
    public var value: String
    public var id: String { label }
    public init(label: String, value: String) { self.label = label; self.value = value }
}

/// What the detail pane offers. Read-only: reveal in Finder, open a terminal, or copy to the clipboard.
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
    /// Started by one of the session's subagents.
    public var subagent = false

    /// The session, marked when a subagent of it started the task.
    public var sessionText: String { subagent ? "\(session) · subagent" : session }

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
        case .session: .text(sessionText.lowercased())
        case .state: .number(stateRank)
        case .age: age.map { .number($0) }
        case .outputIdle: outputIdle.map { .number($0) }
        }
    }

    public var searchText: [String] { [command, sessionText, state.rawValue, ageText, outputIdleText] }

    public var facts: [Fact] {
        MonitorUI.facts([
            ("Command", command), ("Tool", tool), ("Session", session),
            ("Started by", subagent ? "a subagent" : nil), ("Started", date(startedAt)),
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
            let own = s.cwd.flatMap { $0.isEmpty ? nil : $0 }
            let cwd = own ?? r.health.first { $0.sessionId == s.sessionId }?.cwd
            return SessionRow(id: SessionRow.makeId(pid: s.pid), pid: s.pid, sessionId: s.sessionId,
                       title: s.name ?? s.sessionId, folder: Fmt.path(cwd), status: s.status ?? "?",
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
                    outputIdle: t.outputIdleSeconds.map { $0 + dt }, subagent: t.subagent == true)
        }
    }
}

public enum Resume {
    /// `cd '<cwd>' && claude --resume <id>`, with the folder single-quoted. nil unless the folder is an
    /// absolute path (`cd -`, even after `--`, goes to the previous directory), and for an empty id or one
    /// whose first byte is "-" (claude would read it as an option).
    public static func command(sessionId: String, cwd: String?) -> String? {
        guard let cwd, cwd.hasPrefix("/"), let first = sessionId.utf8.first, first != UInt8(ascii: "-") else { return nil }
        let quoted = "'" + cwd.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        let safe = !sessionId.isEmpty && sessionId.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        let id = safe ? sessionId : "'" + sessionId.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return "cd \(quoted) && claude --resume \(id)"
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

    public var lastActivityText: String { lastActivity.map { Fmt.duration(max(0, now - $0)) + " ago" } ?? "–" }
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
            ("Flags", flags.isEmpty ? nil : flags.map(\.detail).joined(separator: "\n")),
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
    /// nil when it could not be measured.
    public var size: Int64?
    public var ageDays: Int

    /// Blockers under the MCP merge rules (merged branch: no unpushed_commits; unmerged_commits, merge_state_unknown);
    /// nil when the inventory was not given. Display only: `blockers` still decides "safe" (removal).
    public var mergeBlockers: [String]? = nil
    public var unmerged: Int? = nil
    public var defaultName: String? = nil

    public var isSafe: Bool { blockers.isEmpty }
    var shownBlockers: [String] { mergeBlockers ?? blockers }
    /// The scanner said unpushed, but the branch is in the default branch.
    var unpushedMerged: Bool { blockers.contains("unpushed_commits") && !shownBlockers.contains("unpushed_commits") }
    /// First blocker in words, or "safe" ("merged" when only the merge rule cleared it).
    public var status: String {
        shownBlockers.first.map { $0.replacingOccurrences(of: "_", with: " ") } ?? (isSafe ? "safe" : "merged")
    }
    public var sizeText: String { size.map(Fmt.bytes) ?? "?" }
    public var modifiedText: String { "\(ageDays)d" }

    public func sortValue(_ c: Column) -> SortValue? {
        switch c {
        case .worktree: .text(title.lowercased())
        case .status: .number(isSafe ? 0 : 1)
        case .size: size.map { .number(Double($0)) } // unknown: missing, sorted last either way
        case .modified: .number(Double(ageDays))
        }
    }

    public var searchText: [String] { [title, projectName, status, sizeText, modifiedText] }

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
            ("Blockers", shownBlockers.isEmpty ? "none" : shownBlockers.map { $0.replacingOccurrences(of: "_", with: " ") }
                .joined(separator: "\n")),
            ("Uncommitted", gitError ? nil : "\(dirty)"),
            ("Unpushed", gitError || unpushedMerged ? nil : ahead.map { "\($0)" }),
            ("Not in \(defaultName ?? "default branch")",
             shownBlockers.contains("unmerged_commits") ? unmerged.map { "\($0)" } : nil),
            ("Secret-like ignored files", secretLike.isEmpty ? nil : secretLike.joined(separator: "\n")),
            ("Live session", liveSession ? "yes" : nil),
            ("Modified", "\(Fmt.plural(ageDays, "day")) ago"),
        ])
    }

    public var actions: [RowAction] {
        [.reveal("Reveal in Finder", path: id), .shell("Open in Terminal", path: id), .copy("Copy path", text: id)]
    }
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

    public static func worktrees(_ r: Report, inventory: ProjectInventory? = nil) -> [WorktreeRow] {
        var byPath: [String: Project] = [:]
        for p in inventory?.projects ?? [] where p.kind == .repo { for w in p.worktrees { byPath[w.path] = p } }
        return (r.leftovers?.worktrees ?? []).map { w in
            var row = WorktreeRow(id: w.path, title: Fmt.path(w.path), repo: w.repo, branch: w.branch, blockers: w.blockers,
                                  dirty: w.dirtyCount, ahead: w.ahead, secretLike: w.secretLikeIgnored,
                                  liveSession: w.liveSession, size: w.sizeBytes, ageDays: w.ageDays)
            if let p = byPath[w.path] {
                let m = AgentViews.worktreeBlockers(w, branches: p.branches, branchesKnown: AgentViews.branchesKnown(p))
                (row.mergeBlockers, row.unmerged, row.defaultName) = (m.blockers, m.unmerged, p.defaultName)
            }
            return row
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

extension Route {
    /// This route with its row and chip dropped when the section has no such row or chip, so a
    /// stale route never leaves a selection or chip armed for a row that appears later. Kept as
    /// is while the data it needs is not scanned yet.
    public func resolved(in report: Report?, now: Double) -> Route {
        guard let r = report else { return self }
        // Row ids with their chip membership (nil for sections without chips).
        let rows: [(id: String, row: (any ChipRow)?)]
        let chips: [Chip]
        switch section {
        case .projects: return self // rows are validated by the view, which has the inventory
        case .sessions: rows = Rows.sessions(r, now: now).map { ($0.id, nil) }; chips = []
        case .tasks: rows = Rows.tasks(r, now: now).map { ($0.id, nil) }; chips = []
        case .health:
            let h = Rows.health(r, now: now)
            rows = h.map { ($0.id, $0) }; chips = Chips.health(h)
        case .worktrees:
            guard r.leftovers != nil else { return self }
            let w = Rows.worktrees(r)
            rows = w.map { ($0.id, $0) }; chips = Chips.worktrees(w)
        case .folders:
            guard r.leftovers != nil else { return self }
            let f = Rows.folders(r)
            rows = f.map { ($0.id, $0) }; chips = Chips.folders(f)
        }
        var out = self
        if let c = chip, c != "all", !chips.contains(where: { $0.id == c }) { out.chip = nil }
        // The row must be in the section and shown under the (resolved) chip.
        let active = out.chip ?? "all"
        if let s = selectedId,
           !rows.contains(where: { $0.id == s && ($0.row?.shown(in: active) ?? true) }) {
            out.selectedId = nil
        }
        return out
    }
}
