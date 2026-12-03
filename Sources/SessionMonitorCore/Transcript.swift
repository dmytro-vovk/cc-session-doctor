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
    /// Size of the main transcript file.
    public var bytes = 0
    /// Total size of the session's subagent transcripts.
    public var subagentBytes = 0
    /// Bytes actually read to produce this summary (main + subagents); less than the file
    /// sizes when a `TranscriptCache` resumed from earlier reads.
    public var bytesRead = 0

    public init(sessionId: String, path: String) {
        self.sessionId = sessionId
        self.path = path
    }
}

protocol LineAccumulator {
    init()
    mutating func consume(_ line: LineView)
}

/// Everything the scanner keeps about one main-thread transcript, resumable at a line boundary.
/// Holds metadata only, never message content.
struct TranscriptAccumulator: LineAccumulator {
    static let killTools: Set<String> = ["KillShell", "KillBash", "TaskStop"]
    static let killIdKeys = ["task_id", "shell_id", "bash_id"]
    /// Tool uses kept to label background tasks; their results arrive within the same turn.
    static let toolUseWindow = 512

    var cwd: String?
    var times: [Double] = []
    var lastTs: Double?
    var compactions = 0
    var usageById: [String: TokenTotals] = [:]
    var anonUsage: [TokenTotals] = []
    var toolUses: [String: (name: String, label: String)] = [:]
    var toolUseOrder: [String] = []
    var tasks: [String: BackgroundTask] = [:]
    var order: [String] = []

    init() {}

    mutating func close(_ id: String, status: String) {
        guard var t = tasks[id], t.isOpen else { return }
        t.endStatus = status
        t.endedAt = lastTs
        tasks[id] = t
    }

    mutating func remember(toolUse id: String, name: String, label: String) {
        if toolUses[id] == nil { toolUseOrder.append(id) }
        toolUses[id] = (name, label)
        if toolUseOrder.count > Self.toolUseWindow {
            toolUses[toolUseOrder.removeFirst()] = nil
        }
    }

    mutating func consume(_ line: LineView) {
        if let raw = line.rawString(after: "\"timestamp\":\""), let t = ISOTime.parse(raw) {
            times.append(t)
            lastTs = t
        }
        if cwd == nil, let c = line.rawString(after: "\"cwd\":\""), !c.isEmpty { cwd = c }
        if line.contains("\"subtype\":\"compact_boundary\"") { compactions += 1 }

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
                if Self.killTools.contains(name) {
                    for k in Self.killIdKeys { if let id = input[k] as? String { close(id, status: "kill_requested") } }
                } else if let id = item["id"] as? String {
                    remember(toolUse: id, name: name, label: TranscriptScanner.label(tool: name, input: input))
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
            for (id, status) in TranscriptScanner.notifications(in: line.string) { close(id, status: status) }
        }
    }

    func summary(sessionId: String, path: String, thresholds: Thresholds) -> TranscriptSummary {
        var s = TranscriptSummary(sessionId: sessionId, path: path)
        s.cwd = cwd
        s.compactions = compactions
        let sorted = times.sorted()
        s.firstTimestamp = sorted.first
        s.lastTimestamp = sorted.last
        if sorted.count > 1 {
            for i in 1..<sorted.count {
                let g = sorted[i] - sorted[i - 1]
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
        return s
    }
}

/// Token total of one subagent transcript (deduped by message.id).
struct SubagentAccumulator: LineAccumulator {
    var byId: [String: Int] = [:]
    var anon = 0
    init() {}
    mutating func consume(_ line: LineView) {
        guard line.contains("\"usage\""), let o = line.json(),
              let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any] else { return }
        let t = TokenTotals(usage: u).total
        if let id = msg["id"] as? String { byId[id] = t } else { anon += t }
    }
    var total: Int { byId.values.reduce(anon, +) }
}

/// Where the last read of a file stopped, and which file that was.
struct FileCursor {
    var device: UInt64
    var inode: UInt64
    /// Offset just past the last newline read; the next read starts here.
    var committed: Int
    /// File size at the last read. A smaller size means the file was rewritten.
    var size: Int
}

enum Incremental {
    /// Brings `acc` up to date with the file and returns the accumulator to summarise (which
    /// also includes a final unterminated line, without committing it), the file size and the
    /// number of bytes read. Starts over when the file was replaced or got smaller than at the
    /// last read (append-only files only grow).
    static func advance<A: LineAccumulator>(_ url: URL, cursor: inout FileCursor?, acc: inout A) throws
        -> (view: A, size: Int, read: Int) {
        var st = stat()
        guard stat(url.path, &st) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let dev = UInt64(st.st_dev), ino = UInt64(st.st_ino), size = Int(st.st_size)
        var start = 0
        if let c = cursor, c.device == dev, c.inode == ino, c.size <= size, c.committed <= size {
            start = c.committed
        } else {
            acc = A()
        }
        var view: A?
        var committed = start, total = size
        if size > start {
            var a = acc
            let r = try Lines.read(url, from: start, line: { l in autoreleasepool { a.consume(l) } }, tail: { t in
                var copy = a
                copy.consume(t)
                view = copy
            })
            acc = a
            committed = r.committed
            total = r.size
        }
        cursor = FileCursor(device: dev, inode: ino, committed: committed, size: total)
        return (view ?? acc, total, max(0, total - start))
    }
}

/// Per-file scan state kept between scans, so later scans read only appended bytes.
/// Thread-safe; a file being scanned by another thread is scanned from the start instead.
public final class TranscriptCache: @unchecked Sendable {
    struct Entry {
        var cursor: FileCursor?
        var acc = TranscriptAccumulator()
        var subs: [String: (cursor: FileCursor?, acc: SubagentAccumulator)] = [:]
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()

    public init() {}

    public var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    /// Drops files not in `keep` (e.g. transcripts that left the scan window).
    public func retain(only keep: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        entries = entries.filter { keep.contains($0.key) }
    }

    public func summary(url: URL, thresholds: Thresholds = Thresholds()) throws -> TranscriptSummary {
        let key = url.path
        lock.lock()
        var e = entries.removeValue(forKey: key) ?? Entry()
        lock.unlock()
        let s = try TranscriptScanner.summarise(url: url, entry: &e, thresholds: thresholds)
        lock.lock()
        entries[key] = e
        lock.unlock()
        return s
    }
}

public enum TranscriptScanner {
    /// Scans one main-thread transcript (and its subagents folder) without keeping any content.
    public static func scan(url: URL, thresholds: Thresholds = Thresholds()) throws -> TranscriptSummary {
        var e = TranscriptCache.Entry()
        return try summarise(url: url, entry: &e, thresholds: thresholds)
    }

    static func summarise(url: URL, entry e: inout TranscriptCache.Entry, thresholds: Thresholds) throws
        -> TranscriptSummary {
        let main = try Incremental.advance(url, cursor: &e.cursor, acc: &e.acc)
        var s = main.view.summary(sessionId: url.deletingPathExtension().lastPathComponent, path: url.path,
                                  thresholds: thresholds)
        s.bytes = main.size
        s.bytesRead = main.read

        let subDir = url.deletingPathExtension().appendingPathComponent("subagents")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: subDir.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }
        var subs: [String: (cursor: FileCursor?, acc: SubagentAccumulator)] = [:]
        for name in names {
            var st = e.subs[name] ?? (nil, SubagentAccumulator())
            guard let r = try? Incremental.advance(subDir.appendingPathComponent(name), cursor: &st.cursor,
                                                   acc: &st.acc) else { continue }
            subs[name] = st
            s.subagentCount += 1
            s.subagentTokens += r.view.total
            s.subagentBytes += r.size
            s.bytesRead += r.read
        }
        e.subs = subs
        return s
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
