import Foundation

public struct TokenTotals: Codable, Sendable, Equatable {
    public var input = 0
    public var cacheRead = 0
    public var cacheCreation = 0
    public var output = 0
    public init(input: Int = 0, cacheRead: Int = 0, cacheCreation: Int = 0, output: Int = 0) {
        self.input = input; self.cacheRead = cacheRead; self.cacheCreation = cacheCreation; self.output = output
    }
    public var total: Int { input + cacheRead + cacheCreation + output }
    /// Context size of one request.
    public var context: Int { input + cacheRead + cacheCreation }

    init(usage u: [String: Any]) {
        func i(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
        self.init(input: i("input_tokens"), cacheRead: i("cache_read_input_tokens"),
                  cacheCreation: i("cache_creation_input_tokens"), output: i("output_tokens"))
    }
    static func + (a: TokenTotals, b: TokenTotals) -> TokenTotals {
        TokenTotals(input: a.input + b.input, cacheRead: a.cacheRead + b.cacheRead,
                    cacheCreation: a.cacheCreation + b.cacheCreation, output: a.output + b.output)
    }
}

public struct BackgroundTask: Codable, Sendable, Equatable {
    public var id: String
    /// First line of the command (Bash) or the description (other tools). Truncated.
    public var label: String
    public var tool: String
    public var startedAt: Double?
    public var endedAt: Double?
    /// completed / failed / killed / stopped from a task notification, or kill_requested
    /// when a KillShell/TaskStop call named the task (those send no notification).
    public var endStatus: String?
    public var outputPath: String?
    public var timedOutAfterMs: Int?
    public var isOpen: Bool { endStatus == nil }
}

public struct TranscriptSummary: Codable, Sendable {
    public var sessionId: String
    public var path: String
    public var cwd: String?
    public var firstTimestamp: Double?
    public var lastTimestamp: Double?
    /// Sum of gaps between consecutive entries that are shorter than the idle cut-off.
    public var activeSeconds: Double = 0
    public var compactions = 0
    /// Distinct assistant messages (deduped by message.id).
    public var assistantTurns = 0
    public var tokens = TokenTotals()
    public var maxContextTokens = 0
    /// Requests that wrote more than `Thresholds.cacheRebuildTokens` to the cache.
    public var cacheRebuilds = 0
    public var maxCacheWrite = 0
    public var backgroundTasks: [BackgroundTask] = []
    public var subagentCount = 0
    public var subagentTokens = 0
    public var bytes = 0

    public init(sessionId: String, path: String) {
        self.sessionId = sessionId
        self.path = path
    }
}

public enum TranscriptScanner {
    static let killTools: Set<String> = ["KillShell", "KillBash", "TaskStop"]
    static let killIdKeys = ["task_id", "shell_id", "bash_id"]

    /// Scans one main-thread transcript (and its subagents folder) without keeping any content.
    public static func scan(url: URL, thresholds: Thresholds = Thresholds()) throws -> TranscriptSummary {
        var s = TranscriptSummary(sessionId: url.deletingPathExtension().lastPathComponent, path: url.path)
        var times: [Double] = []
        var lastTs: Double?
        var usageById: [String: TokenTotals] = [:]
        var anonUsage: [TokenTotals] = []
        var toolUses: [String: (name: String, label: String)] = [:]
        var tasks: [String: BackgroundTask] = [:]
        var order: [String] = []

        func close(_ id: String, status: String) {
            guard var t = tasks[id], t.isOpen else { return }
            t.endStatus = status
            t.endedAt = lastTs
            tasks[id] = t
        }

        s.bytes = try Lines.forEachLine(url) { line in
            if let raw = line.rawString(after: "\"timestamp\":\""), let t = ISOTime.parse(raw) {
                times.append(t)
                lastTs = t
            }
            if s.cwd == nil, let c = line.rawString(after: "\"cwd\":\""), !c.isEmpty { s.cwd = c }
            if line.contains("\"subtype\":\"compact_boundary\"") { s.compactions += 1 }

            if line.contains("\"assistant\""), line.contains("\"usage\"") || line.contains("\"tool_use\""),
               let o = line.json(), o["type"] as? String == "assistant",
               let msg = o["message"] as? [String: Any] {
                if let u = msg["usage"] as? [String: Any] {
                    let tt = TokenTotals(usage: u)
                    if let id = msg["id"] as? String { usageById[id] = tt } else { anonUsage.append(tt) }
                }
                for item in (msg["content"] as? [[String: Any]]) ?? [] where item["type"] as? String == "tool_use" {
                    guard let name = item["name"] as? String else { continue }
                    let input = item["input"] as? [String: Any] ?? [:]
                    if killTools.contains(name) {
                        for k in killIdKeys { if let id = input[k] as? String { close(id, status: "kill_requested") } }
                    } else if let id = item["id"] as? String {
                        toolUses[id] = (name, label(tool: name, input: input))
                    }
                }
            }

            if line.contains("\"backgroundTaskId\""), let o = line.json(),
               let tr = o["toolUseResult"] as? [String: Any], let tid = tr["backgroundTaskId"] as? String,
               tasks[tid] == nil {
                var tool = "unknown", lbl = ""
                if let msg = o["message"] as? [String: Any], let content = msg["content"] as? [[String: Any]] {
                    for c in content {
                        if let tu = c["tool_use_id"] as? String, let known = toolUses[tu] {
                            tool = known.name; lbl = known.label
                        }
                    }
                }
                tasks[tid] = BackgroundTask(id: tid, label: lbl, tool: tool, startedAt: lastTs, endedAt: nil,
                                            endStatus: nil, outputPath: tr["backgroundOutputPath"] as? String,
                                            timedOutAfterMs: (tr["timedOutAfterMs"] as? NSNumber)?.intValue)
                order.append(tid)
            }

            if line.contains("<task-notification>") {
                for (id, status) in notifications(in: line.string) { close(id, status: status) }
            }
        }

        times.sort()
        s.firstTimestamp = times.first
        s.lastTimestamp = times.last
        if times.count > 1 {
            for i in 1..<times.count {
                let g = times[i] - times[i - 1]
                if g < thresholds.activeGapSeconds { s.activeSeconds += g }
            }
        }
        let usages = Array(usageById.values) + anonUsage
        s.assistantTurns = usages.count
        for u in usages {
            s.tokens = s.tokens + u
            s.maxContextTokens = max(s.maxContextTokens, u.context)
            s.maxCacheWrite = max(s.maxCacheWrite, u.cacheCreation)
            if u.cacheCreation > thresholds.cacheRebuildTokens { s.cacheRebuilds += 1 }
        }
        s.backgroundTasks = order.compactMap { tasks[$0] }

        let subDir = url.deletingPathExtension().appendingPathComponent("subagents")
        if let subs = try? FileManager.default.contentsOfDirectory(atPath: subDir.path) {
            for f in subs where f.hasSuffix(".jsonl") {
                s.subagentCount += 1
                s.subagentTokens += subagentTokens(subDir.appendingPathComponent(f))
            }
        }
        return s
    }

    static func subagentTokens(_ url: URL) -> Int {
        var byId: [String: Int] = [:]
        var anon = 0
        _ = try? Lines.forEachLine(url) { line in
            guard line.contains("\"usage\""), let o = line.json(),
                  let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any] else { return }
            let t = TokenTotals(usage: u).total
            if let id = msg["id"] as? String { byId[id] = t } else { anon += t }
        }
        return byId.values.reduce(anon, +)
    }

    static func label(tool: String, input: [String: Any]) -> String {
        let raw = (input["command"] as? String) ?? (input["description"] as? String) ?? (input["prompt"] as? String) ?? tool
        let first = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let t = first.trimmingCharacters(in: .whitespaces)
        return t.count > 120 ? String(t.prefix(117)) + "..." : t
    }

    /// (task id, status) pairs from every <task-notification> block in a line. The line is raw
    /// JSON, so the newlines inside the block appear as the two characters `\n`.
    static func notifications(in s: String) -> [(String, String)] {
        var out: [(String, String)] = []
        var rest = s[...]
        while let open = rest.range(of: "<task-notification>") {
            let after = rest[open.upperBound...]
            let end = after.range(of: "</task-notification>")?.lowerBound ?? after.endIndex
            let block = after[..<end]
            if let id = tag("task-id", in: block), let st = tag("status", in: block) { out.append((id, st)) }
            rest = after[end...]
        }
        return out
    }

    static func tag(_ name: String, in s: Substring) -> String? {
        guard let a = s.range(of: "<\(name)>"), let b = s[a.upperBound...].range(of: "</\(name)>") else { return nil }
        let v = s[a.upperBound..<b.lowerBound]
        return v.isEmpty || v.contains("<") || v.contains("\\") ? nil : String(v)
    }
}
