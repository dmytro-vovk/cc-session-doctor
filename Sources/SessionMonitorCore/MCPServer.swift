import Foundation

/// Read-only MCP server (newline-delimited JSON-RPC 2.0 over stdio) on top of `AgentViews`.
public final class MCPServer: @unchecked Sendable {
    public static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let scan: () -> ScanResult
    private let clock: () -> Double
    private let memoSeconds: Double
    private let lock = NSLock()
    private var memo: (at: Double, ended: Double, result: ScanResult)?

    public init(scan: @escaping () -> ScanResult,
                clock: @escaping () -> Double = { Date().timeIntervalSince1970 },
                memoSeconds: Double = 30) {
        self.scan = scan
        self.clock = clock
        self.memoSeconds = memoSeconds
    }

    // MARK: Serve loop

    public func serve(input: FileHandle, output: FileHandle) {
        var buffer = Data()
        func emit(_ line: Data) {
            // Strict: invalid UTF-8 anywhere (even inside a JSON string) is a parse error, never repaired.
            guard let text = String(data: line, encoding: .utf8) else {
                output.write(Data((Self.rpcError(id: .null, code: -32700, message: "parse error") + "\n").utf8))
                return
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let reply = handle(text) else { return }
            output.write(Data((reply + "\n").utf8))
        }
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                emit(Data(buffer[buffer.startIndex..<nl]))
                buffer.removeSubrange(buffer.startIndex...nl)
            }
        }
        emit(buffer)
    }

    // MARK: JSON-RPC

    public func handle(_ line: String) -> String? {
        guard let msg = JSON.parse(line) else { return Self.rpcError(id: .null, code: -32700, message: "parse error") }
        // Valid JSON that is not a request object (batches are not supported).
        guard case .object = msg else { return Self.rpcError(id: .null, code: -32600, message: "invalid request") }
        guard let id = msg["id"] else { return nil } // notification
        guard let method = msg["method"]?.stringValue else {
            // A response to a request of ours (we send none): no reply, as for a notification.
            if msg["method"] == nil, msg["result"] != nil || msg["error"] != nil { return nil }
            return Self.rpcError(id: id, code: -32600, message: "invalid request")
        }
        let params = msg["params"] ?? .object([:])
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.stringValue
            let version = asked.flatMap { Self.supportedVersions.contains($0) ? $0 : nil } ?? Self.supportedVersions[0]
            return Self.rpcResult(id: id, .object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("ccsd"), "version": .string(SessionMonitorCoreVersion.value)]),
                "instructions": .string("Read-only view of Claude Code sessions and git worktrees: which sessions were abandoned, which worktrees hold unsaved work."),
            ]))
        case "ping": return Self.rpcResult(id: id, .object([:]))
        case "tools/list": return Self.rpcResult(id: id, .object(["tools": .array(Self.tools)]))
        case "tools/call":
            // An unknown tool is a protocol error (invalid params), not a failed tool call.
            guard let name = params["name"]?.stringValue, Self.toolNames.contains(name) else {
                return Self.rpcError(id: id, code: -32602, message: "unknown tool \(params["name"]?.stringValue.map { "\"\($0)\"" } ?? "(none)")")
            }
            return Self.rpcResult(id: id, callTool(params))
        default: return Self.rpcError(id: id, code: -32601, message: "method not found")
        }
    }

    private static func rpcResult(id: JSON, _ result: JSON) -> String {
        JSON.object(["jsonrpc": .string("2.0"), "id": id, "result": result]).encoded()
    }

    private static func rpcError(id: JSON, code: Int, message: String) -> String {
        JSON.object(["jsonrpc": .string("2.0"), "id": id,
                     "error": .object(["code": JSON(code), "message": .string(message)])]).encoded()
    }

    // MARK: Tools

    private static func schema(_ props: [String: (String, String)]) -> JSON {
        .object(["type": .string("object"),
                 "properties": .object(props.mapValues { .object(["type": .string($0.0), "description": .string($0.1)]) }),
                 "additionalProperties": .bool(false)])
    }

    private static let projectArg = ("string", "Project name (case-insensitive) or path; default: all projects")

    private static func tool(_ name: String, _ description: String, _ props: [String: (String, String)]) -> JSON {
        .object(["name": .string(name), "description": .string(description), "inputSchema": schema(props),
                 "annotations": .object(["readOnlyHint": .bool(true), "openWorldHint": .bool(false)])])
    }

    static let tools: [JSON] = [
        tool("abandoned_sessions",
             "Claude Code sessions that look abandoned: live but idle, with stuck background tasks, or ended with work left in their worktree.",
             ["project": projectArg,
              "idle_hours": ("number", "Hours a live session must be idle to count (default 24)"),
              "days": ("number", "Only sessions with activity in the last N days, live ones included; an idle or waiting live session with no known activity uses its status age, any other live session with none is kept; default: no limit")]),
        tool("worktrees_at_risk",
             "Git worktrees under .claude/worktrees with risk class work_at_risk, in_use, unverified (only submodules could not be checked) or safe, and the blockers behind it.",
             ["project": projectArg,
              "include_safe": ("boolean", "Also list safe worktrees (default false)")]),
        tool("project_summary",
             "Per-project counts of live and abandoned sessions, worktrees by risk, unmerged branches and removable bytes.",
             ["project": projectArg]),
        tool("get_item",
             "Full record of one session or one worktree. Pass exactly one of session_id or worktree_path.",
             ["session_id": ("string", "Session id, or a unique prefix of at least 8 characters"),
              "worktree_path": ("string", "Worktree path")]),
    ]

    private struct ArgError: Error { var message: String }

    private static func toolResult(_ json: JSON, isError: Bool) -> JSON {
        .object(["content": .array([.object(["type": .string("text"), "text": .string(json.encoded())])]),
                 "structuredContent": json, "isError": .bool(isError)])
    }

    static let toolNames: Set<String> = ["abandoned_sessions", "worktrees_at_risk", "project_summary", "get_item"]

    private static func toolError(_ message: String) -> JSON {
        toolResult(.object(["error": .string(message)]), isError: true)
    }

    private func callTool(_ params: JSON) -> JSON {
        guard let name = params["name"]?.stringValue else { return Self.toolError("missing tool name") }
        let args = params["arguments"].flatMap { $0 == .null ? nil : $0 } ?? .object([:])
        guard case .object(let argMap) = args else { return Self.toolError("arguments must be an object") }
        do {
            guard Self.toolNames.contains(name) else { return Self.toolError("unknown tool \"\(name)\"") }
            let allowed: Set<String> = switch name {
            case "abandoned_sessions": ["project", "idle_hours", "days"]
            case "worktrees_at_risk": ["project", "include_safe"]
            case "project_summary": ["project"]
            default: ["session_id", "worktree_path"]
            }
            if let extra = argMap.keys.filter({ !allowed.contains($0) }).sorted().first {
                throw ArgError(message: "unknown argument \"\(extra)\"")
            }
            func string(_ k: String) throws -> String? {
                guard let v = argMap[k], v != .null else { return nil }
                guard let s = v.stringValue, !s.isEmpty else { throw ArgError(message: "\(k) must be a non-empty string") }
                return s
            }
            func positive(_ k: String) throws -> Double? {
                guard let v = argMap[k], v != .null else { return nil }
                guard let d = v.doubleValue, d > 0, d.isFinite else { throw ArgError(message: "\(k) must be a number above 0") }
                return d
            }
            func bool(_ k: String) throws -> Bool? {
                guard let v = argMap[k], v != .null else { return nil }
                guard let b = v.boolValue else { throw ArgError(message: "\(k) must be a boolean") }
                return b
            }
            // Validate arguments before paying for a scan.
            let project = name == "get_item" ? nil : try string("project")
            let idleHours = name == "abandoned_sessions" ? try positive("idle_hours") : nil
            let days = name == "abandoned_sessions" ? try positive("days") : nil
            let includeSafe = name == "worktrees_at_risk" ? try bool("include_safe") : nil
            let sessionId = name == "get_item" ? try string("session_id") : nil
            let worktreePath = name == "get_item" ? try string("worktree_path") : nil

            let (result, at) = scanned()
            guard let inventory = result.inventory else {
                return Self.toolError("scan produced no project inventory")
            }
            let c = AgentViews.Context(report: result.report, inventory: inventory, now: at)
            let json: JSON
            switch name {
            case "abandoned_sessions":
                json = try AgentViews.abandonedSessions(c, project: project, idleHours: idleHours ?? 24, days: days)
            case "worktrees_at_risk":
                json = try AgentViews.worktreesAtRisk(c, project: project, includeSafe: includeSafe ?? false)
            case "project_summary":
                json = try AgentViews.projectSummary(c, project: project)
            default:
                json = try AgentViews.getItem(c, sessionId: sessionId, worktreePath: worktreePath)
            }
            return Self.toolResult(json, isError: false)
        } catch let e as ArgError {
            return Self.toolError(e.message)
        } catch let e as AgentViews.ViewError {
            return Self.toolError(e.message)
        } catch {
            return Self.toolError("\(error)")
        }
    }

    /// The last scan while it is younger than `memoSeconds`, else a fresh one.
    private func scanned() -> (ScanResult, Double) {
        lock.lock(); defer { lock.unlock() }
        let now = clock()
        if let m = memo, now - m.ended < memoSeconds { return (m.result, m.at) }
        let r = scan()
        // Views use the scan's start time; the memo's age counts from its end, so a slow scan is still reused.
        memo = (now, clock(), r)
        return (r, now)
    }
}
