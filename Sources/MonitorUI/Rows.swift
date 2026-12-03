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
