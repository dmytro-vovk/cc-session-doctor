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
    /// true when a subagent of the session started it (nil: the session itself).
    public var subagent: Bool?
    public var isOpen: Bool { endStatus == nil }
}

public struct TranscriptSummary: Codable, Sendable {
    public var sessionId: String
    public var path: String
    public var cwd: String?
    /// Every cwd recorded in the main transcript and its subagent transcripts, sorted.
    public var cwds: [String] = []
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

protocol LineAccumulator: Codable {
    init()
    mutating func consume(_ line: LineView)
}

/// A tool call, by where it is in the transcript: its text is read back from there when needed,
/// so the cache never holds command text.
struct ToolRef: Codable, Equatable {
    var toolUseId: String
    var name: String
    /// Byte offset of the transcript line holding the tool_use.
    var offset: Int
    /// The call asked to run in the background (`run_in_background: true`).
    var background: Bool? = nil
}

/// How a task ended, when the file that ended it did not start it.
struct TaskEnd: Codable, Equatable {
    var status: String
    var at: Double?
}

/// Background tasks of one transcript file (main thread or subagent): started by a tool result, closed by
/// a kill call or a genuine task notification. Metadata only, never command text.
struct TaskTracker: Codable {
    static let killTools: Set<String> = ["KillShell", "KillBash", "TaskStop"]
    static let killIdKeys = ["task_id", "shell_id", "bash_id"]
    /// Tool uses kept to label background tasks. Their results arrive within the same turn: on the
    /// author's machine every start came at most 4 tool uses after its call.
    static let toolUseWindow = 64
    /// Start of the result text of a background Bash call. Subagent transcripts carry the task id only
    /// here (no `toolUseResult.backgroundTaskId`).
    static let backgroundText = "Command running in background with ID: "
    static let outputText = "Output is being written to: "
    /// Longer than any real output path (PATH_MAX is 1024).
    static let maxPath = 1024

    var toolUses: [String: ToolRef] = [:]
    var toolUseOrder: [String] = []
    /// Labels are always empty here; see `taskRefs`.
    var tasks: [String: BackgroundTask] = [:]
    var taskRefs: [String: ToolRef] = [:]
    var order: [String] = []
    /// Kill calls and notifications for tasks this file did not start (a subagent's task noticed by
    /// the main thread, or the other way round), oldest first. The last few are kept: an early stale one
    /// (a kill of an id that was not running yet) must not hide the real end after the start.
    var otherEnds: [String: [TaskEnd]] = [:]
    static let endsKept = 4

    var ordered: [BackgroundTask] { order.compactMap { tasks[$0] } }

    init() {}

    enum CodingKeys: String, CodingKey { case toolUses, toolUseOrder, tasks, taskRefs, order, otherEnds }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolUses = try c.decode([String: ToolRef].self, forKey: .toolUses)
        toolUseOrder = try c.decode([String].self, forKey: .toolUseOrder)
        tasks = try c.decode([String: BackgroundTask].self, forKey: .tasks)
        taskRefs = try c.decode([String: ToolRef].self, forKey: .taskRefs)
        order = try c.decode([String].self, forKey: .order)
        otherEnds = try c.decode([String: [TaskEnd]].self, forKey: .otherEnds).filter { Self.isTaskId($0.key) }
        // Statuses are keywords; anything else in a saved file (an older layout, a hand edit) must not
        // reach the report.
        for (id, t) in tasks { if let st = t.endStatus { tasks[id]?.endStatus = TranscriptScanner.keyword(st) } }
        for (id, list) in otherEnds {
            otherEnds[id] = list.map { TaskEnd(status: TranscriptScanner.keyword($0.status), at: $0.at) }
        }
    }

    mutating func close(_ id: String, status: String, at ts: Double?) {
        guard var t = tasks[id] else {
            // Saved to disk: a kill's id is model input, so keep only what looks like a task id.
            if Self.isTaskId(id) { otherEnds[id, default: []].append(TaskEnd(status: status, at: ts)) }
            if let n = otherEnds[id]?.count, n > Self.endsKept { otherEnds[id]?.removeFirst(n - Self.endsKept) }
            return
        }
        guard t.isOpen else { return }
        t.endStatus = status
        t.endedAt = ts
        tasks[id] = t
    }

    mutating func remember(_ ref: ToolRef) {
        let id = ref.toolUseId
        if toolUses[id] == nil { toolUseOrder.append(id) }
        toolUses[id] = ref
        if toolUseOrder.count > Self.toolUseWindow {
            toolUses[toolUseOrder.removeFirst()] = nil
        }
    }

    /// One `tool_use` item of an assistant message on the line at `offset`.
    mutating func sawToolUse(_ item: [String: Any], offset: Int, at ts: Double?) {
        guard let name = item["name"] as? String else { return }
        let input = item["input"] as? [String: Any] ?? [:]
        if Self.killTools.contains(name) {
            for k in Self.killIdKeys { if let id = input[k] as? String { close(id, status: "kill_requested", at: ts) } }
        } else if let id = item["id"] as? String {
            let n = input["run_in_background"] as? NSNumber
            let bg = n.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
            remember(ToolRef(toolUseId: id, name: name, offset: offset, background: bg ? true : nil))
        }
    }

    mutating func start(_ tid: String, tool: String, ref: ToolRef?, outputPath: String?, timedOutAfterMs: Int?,
                        at ts: Double?) {
        guard tasks[tid] == nil else { return }
        if let ref { taskRefs[tid] = ref }
        tasks[tid] = BackgroundTask(id: tid, label: "", tool: tool, startedAt: ts, endedAt: nil, endStatus: nil,
                                    outputPath: outputPath, timedOutAfterMs: timedOutAfterMs)
        order.append(tid)
    }

    /// Task starts and ends found on a line (tool results and notifications).
    mutating func consumeResults(_ line: LineView, at ts: Double?) {
        var parsed: [String: Any]??
        func json() -> [String: Any]? {
            if parsed == nil { parsed = .some(line.json()) }
            return parsed ?? nil
        }
        if line.contains("\"backgroundTaskId\""), let o = json(),
           let tr = o["toolUseResult"] as? [String: Any], let tid = tr["backgroundTaskId"] as? String,
           tasks[tid] == nil {
            var tool = "unknown"
            var ref: ToolRef?
            if let msg = o["message"] as? [String: Any], let content = msg["content"] as? [[String: Any]] {
                for c in content {
                    if let tu = c["tool_use_id"] as? String, let known = toolUses[tu] {
                        tool = known.name
                        ref = known
                    }
                }
            }
            start(tid, tool: tool, ref: ref, outputPath: tr["backgroundOutputPath"] as? String,
                  timedOutAfterMs: (tr["timedOutAfterMs"] as? NSNumber)?.intValue, at: ts)
        }
        // The text form: only the result of a call that asked for the background, and only when the
        // result starts with the tool's own sentence (a command's output could quote it anywhere).
        if line.contains("Command running in background with ID: "), let o = json(), o["type"] as? String == "user",
           let msg = o["message"] as? [String: Any], let content = msg["content"] as? [[String: Any]] {
            for c in content where c["type"] as? String == "tool_result" {
                guard let tu = c["tool_use_id"] as? String, let known = toolUses[tu], known.background == true,
                      let text = c["content"] as? String, text.hasPrefix(Self.backgroundText),
                      let tid = Self.word(after: Self.backgroundText, in: text) else { continue }
                start(tid, tool: known.name, ref: known, outputPath: Self.path(after: Self.outputText, in: text, id: tid),
                      timedOutAfterMs: nil, at: ts)
            }
        }
        // Only genuine notification entries close a task. The text also shows up quoted in tool output,
        // api-request blobs, prompt snapshots and pasted text, so the entry shape is checked (parsing the
        // line only when it mentions a notification, which is rare).
        if line.contains("<task-notification>"), let o = json(), TranscriptAccumulator.isGenuineNotification(o) {
            for (id, status) in TranscriptScanner.notifications(in: line.string) { close(id, status: status, at: ts) }
        }
    }

    static func isIdChar(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_") }

    /// Task ids are short runs of ASCII letters, digits, `-` and `_`.
    static func isTaskId(_ s: String) -> Bool { !s.isEmpty && s.count <= 64 && s.allSatisfy(isIdChar) }

    /// The task id after `marker` (the sentence goes on with ". Output…").
    static func word(after marker: String, in text: String) -> String? {
        guard let r = text.range(of: marker) else { return nil }
        let id = String(text[r.upperBound...].prefix(while: isIdChar))
        return isTaskId(id) ? id : nil
    }

    /// The absolute path after `marker` ("Output is being written to: /…/<id>.output. You will be notified…"):
    /// up to `/<id>.output` when the text has it (a folder name may hold a space), else up to the next
    /// whitespace without the full stop that ends the sentence.
    static func path(after marker: String, in text: String, id: String) -> String? {
        guard let r = text.range(of: marker) else { return nil }
        let rest = text[r.upperBound...]
        // The occurrence that ends the sentence (followed by ". ", a space or the end), not a folder of
        // the same name earlier in the path.
        var from = rest.startIndex
        while let end = rest.range(of: "/\(id).output", range: from..<rest.endIndex) {
            let after = rest[end.upperBound...]
            let tail = after.hasPrefix(".") ? after.dropFirst() : after
            if tail.isEmpty || tail.first!.isWhitespace {
                let p = rest[..<end.upperBound]
                return p.hasPrefix("/") && !p.contains("\n") && p.count <= Self.maxPath ? String(p) : nil
            }
            from = end.upperBound
        }
        var p = rest.prefix { !$0.isWhitespace }
        if p.hasSuffix(".") { p = p.dropLast() }
        return p.hasPrefix("/") && p.count > 1 && p.count <= Self.maxPath ? String(p) : nil
    }
}

/// Folders a transcript file records as `cwd`, for telling which worktrees a session (or one of its
/// subagents) works in. Not capped: a dropped cwd could later let a worktree in use look removable.
enum CwdSet {
    /// The top-level `cwd` of a line, if it has one. In every real line it is followed by `","sessionId":"`
    /// (a nested `cwd` in a tool input or attachment is not), so that anchor picks it without a parse.
    /// A line without the anchor (spacing, escapes) falls back to a full parse of the top-level key.
    static func cwd(in line: LineView) -> String? {
        let key: StaticString = "\"cwd\":\""
        let anchor: StaticString = "\",\"sessionId\":\""
        var from = 0
        while let k = line.find(key, from: from) {
            if let c = line.rawString(after: key, from: k), !c.isEmpty {
                let end = k + key.utf8CodeUnitCount + c.utf8.count
                if line.has(anchor, at: end) { return c }
            }
            from = k + 1
        }
        if line.contains("\"cwd\""), let c = line.json()?["cwd"] as? String, !c.isEmpty { return c }
        return nil
    }

    static func insert(_ c: String, into set: inout Set<String>) {
        set.insert(c)
    }
}

/// Everything the scanner keeps about one main-thread transcript, resumable at a line boundary.
/// Holds metadata only, never message content (it is saved to disk by `TranscriptCache.save`).
struct TranscriptAccumulator: LineAccumulator {
    var cwd: String?
    var cwds: Set<String> = []
    var times: [Double] = []
    var lastTs: Double?
    var compactions = 0
    var usage = UsageLedger()
    var tracker = TaskTracker()

    init() {}

    /// Measured on real transcripts, genuine notifications are only: `queue-operation` entries; `attachment`
    /// entries with `attachment.type == "queued_command"` and `commandMode == "task-notification"`; `user`
    /// entries whose top-level `origin.kind == "task-notification"`.
    static func isGenuineNotification(_ o: [String: Any]) -> Bool {
        switch o["type"] as? String {
        // A queued user prompt can quote the tag: the content must start with it. (Every real
        // queue-operation notification line does, so no cache version bump is needed.)
        case "queue-operation": return (o["content"] as? String)?.hasPrefix("<task-notification>") == true
        case "attachment":
            let a = o["attachment"] as? [String: Any]
            return a?["type"] as? String == "queued_command" && a?["commandMode"] as? String == "task-notification"
        case "user": return (o["origin"] as? [String: Any])?["kind"] as? String == "task-notification"
        default: return false
        }
    }

    mutating func consume(_ line: LineView) {
        if let raw = line.rawString(after: "\"timestamp\":\""), let t = ISOTime.parse(raw) {
            times.append(t)
            lastTs = t
        }
        if let c = CwdSet.cwd(in: line) {
            if cwd == nil { cwd = c }
            CwdSet.insert(c, into: &cwds)
        }
        if line.contains("\"subtype\":\"compact_boundary\"") { compactions += 1 }

        if line.contains("\"assistant\""), line.contains("\"usage\"") || line.contains("\"tool_use\""),
           let o = line.json(), o["type"] as? String == "assistant",
           let msg = o["message"] as? [String: Any] {
            if let u = msg["usage"] as? [String: Any] {
                usage.add(id: msg["id"] as? String, TokenTotals(usage: u))
            }
            for item in (msg["content"] as? [[String: Any]]) ?? [] where item["type"] as? String == "tool_use" {
                tracker.sawToolUse(item, offset: line.offset, at: lastTs)
            }
        }
        tracker.consumeResults(line, at: lastTs)
    }

    // Saved layout: the large arrays are packed into binary blobs (property-list arrays of
    // numbers are slow and large to encode for ~10^6 timestamps).
    enum CodingKeys: String, CodingKey {
        case cwd, cwds, times, lastTs, compactions, usage, tracker
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(cwd, forKey: .cwd)
        try c.encode(cwds.sorted(), forKey: .cwds)
        try c.encode(Pack.doubles(times), forKey: .times)
        try c.encodeIfPresent(lastTs, forKey: .lastTs)
        try c.encode(compactions, forKey: .compactions)
        try c.encode(usage, forKey: .usage)
        try c.encode(tracker, forKey: .tracker)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        cwds = Set(try c.decode([String].self, forKey: .cwds))
        times = Pack.doubles(try c.decode(Data.self, forKey: .times))
        lastTs = try c.decodeIfPresent(Double.self, forKey: .lastTs)
        compactions = try c.decode(Int.self, forKey: .compactions)
        usage = try c.decode(UsageLedger.self, forKey: .usage)
        tracker = try c.decode(TaskTracker.self, forKey: .tracker)
    }

    func summary(sessionId: String, path: String, thresholds: Thresholds) -> TranscriptSummary {
        var s = TranscriptSummary(sessionId: sessionId, path: path)
        s.cwd = cwd
        s.cwds = cwds.sorted()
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
        s.assistantTurns = usage.turns
        s.tokens = usage.tokens
        s.maxContextTokens = usage.maxContext
        s.maxCacheWrite = usage.maxCacheWrite
        s.cacheRebuilds = usage.cacheRebuilds(over: thresholds.cacheRebuildTokens)
        s.backgroundTasks = tracker.ordered
        return s
    }
}

/// Little-endian binary packing for the cache file.
enum Pack {
    static func doubles(_ v: [Double]) -> Data {
        var d = Data(capacity: v.count * 8)
        for x in v { withUnsafeBytes(of: x.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    static func doubles(_ d: Data) -> [Double] {
        stride(from: 0, to: d.count - d.count % 8, by: 8).map { i in
            Double(bitPattern: UInt64(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt64.self) }))
        }
    }

    static func uints(_ v: [UInt64]) -> Data {
        var d = Data(capacity: v.count * 8)
        for x in v { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
        return d
    }

    static func uints(_ d: Data) -> [UInt64] {
        stride(from: 0, to: d.count - d.count % 8, by: 8).map { i in
            UInt64(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt64.self) })
        }
    }

    static func tokens(_ v: [TokenTotals]) -> Data {
        var d = Data(capacity: v.count * 32)
        for t in v {
            for x in [t.input, t.cacheRead, t.cacheCreation, t.output] {
                withUnsafeBytes(of: Int64(x).littleEndian) { d.append(contentsOf: $0) }
            }
        }
        return d
    }

    static func tokens(_ d: Data) -> [TokenTotals] {
        stride(from: 0, to: d.count - d.count % 32, by: 32).map { i in
            func at(_ k: Int) -> Int {
                Int(Int64(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i + k * 8, as: Int64.self) }))
            }
            return TokenTotals(input: at(0), cacheRead: at(1), cacheCreation: at(2), output: at(3))
        }
    }
}

/// Token total of one subagent transcript (deduped by message.id), and the background tasks it started.
struct SubagentAccumulator: LineAccumulator {
    var usage = UsageLedger()
    var lastTs: Double?
    var tracker = TaskTracker()
    var cwds: Set<String> = []
    init() {}
    mutating func consume(_ line: LineView) {
        if let c = CwdSet.cwd(in: line) { CwdSet.insert(c, into: &cwds) }
        if let raw = line.rawString(after: "\"timestamp\":\""), let t = ISOTime.parse(raw) { lastTs = t }
        if line.contains("\"usage\"") || line.contains("\"tool_use\""), let o = line.json(),
           let msg = o["message"] as? [String: Any] {
            if let u = msg["usage"] as? [String: Any] {
                usage.add(id: msg["id"] as? String, TokenTotals(usage: u))
            }
            if o["type"] as? String == "assistant" {
                // Only calls that can start or end a task: this file has no `backgroundTaskId` results, and
                // remembering every call would add up to 64 refs per subagent file to the saved cache.
                for item in (msg["content"] as? [[String: Any]]) ?? [] where item["type"] as? String == "tool_use" {
                    let name = item["name"] as? String ?? ""
                    let n = (item["input"] as? [String: Any])?["run_in_background"] as? NSNumber
                    let bg = n.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
                    if bg || TaskTracker.killTools.contains(name) {
                        tracker.sawToolUse(item, offset: line.offset, at: lastTs)
                    }
                }
            }
        }
        tracker.consumeResults(line, at: lastTs)
    }
    var total: Int { usage.tokens.total }
}

/// Where the last read of a file stopped, and which file that was.
struct FileCursor: Codable, Equatable {
    var device: UInt64
    var inode: UInt64
    /// Offset just past the last newline read; the next read starts here.
    var committed: Int
    /// File size at the last read. A smaller size means the file was rewritten.
    var size: Int
}

/// `dev_t` is Int32 and can be negative: reinterpret the bits instead of converting (which traps).
func devKey(_ d: dev_t) -> UInt64 { UInt64(UInt32(bitPattern: d)) }

enum Incremental {
    /// Brings `acc` up to date with the file and returns the accumulator to summarise (which
    /// also includes a final unterminated line, without committing it), the file size and the
    /// number of bytes read. Starts over when the file was replaced or got smaller than at the
    /// last read (append-only files only grow).
    static func advance<A: LineAccumulator>(_ url: URL, cursor: inout FileCursor?, acc: inout A) throws
        -> (view: A, size: Int, read: Int, reset: Bool) {
        var st = stat()
        guard stat(url.path, &st) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let dev = devKey(st.st_dev), ino = UInt64(st.st_ino), size = Int(st.st_size)
        var start = 0, reset = false
        if let c = cursor, c.device == dev, c.inode == ino, c.size <= size, c.committed <= size {
            start = c.committed
        } else {
            acc = A()
            reset = cursor != nil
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
        return (view ?? acc, total, max(0, total - start), reset)
    }
}

/// Per-file scan state kept between scans, so later scans read only appended bytes.
/// Thread-safe. A scan works on a copy of the file's entry, so the entry stays in the cache
/// (and in any save taken meanwhile) until the scan writes the new state back.
public final class TranscriptCache: @unchecked Sendable {
    struct SubEntry: Codable {
        var cursor: FileCursor?
        var acc = SubagentAccumulator()
    }

    struct Entry: Codable {
        var cursor: FileCursor?
        var acc = TranscriptAccumulator()
        var subs: [String: SubEntry] = [:]
        /// Task labels read back from the transcript, keyed by "task id@line offset".
        /// In memory only: never saved, because labels are command text.
        var labels: [String: String] = [:]

        enum CodingKeys: String, CodingKey { case cursor, acc, subs }
    }

    /// Bump when the saved layout or the meaning of a saved field changes.
    /// 2: entries saved before the escaped-cwd fallback have `acc.cwd == nil` for good, so they are
    /// ignored (version mismatch) and every transcript is rescanned once.
    /// 3: saved accumulators may hold tasks closed by quoted `<task-notification>` text.
    /// 4: task state moved into `TaskTracker`; subagent files track background tasks too.
    /// 5: per-message usage folded into `UsageLedger`; 64 tool uses kept instead of 512.
    /// 6: every cwd a main or subagent transcript records is kept (`cwds`), for worktree use.
    static let fileVersion = 6

    struct SavedFile: Codable {
        var version: Int
        var entries: [String: Entry]
        /// Entries in the file that could not be decoded and were left out. Not saved.
        var dropped = 0

        enum CodingKeys: String, CodingKey { case version, entries }

        init(version: Int, entries: [String: Entry]) {
            self.version = version
            self.entries = entries
        }

        /// Decodes entry by entry: one that fails (a damaged file) is dropped and its transcript is
        /// read again, instead of the whole cache. Another version's entries are not decoded at all.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            entries = [:]
            guard version == TranscriptCache.fileVersion else { return }
            let e = try c.nestedContainer(keyedBy: AnyKey.self, forKey: .entries)
            for key in e.allKeys {
                if let entry = try? e.decode(Entry.self, forKey: key) { entries[key.stringValue] = entry } else { dropped += 1 }
            }
        }

        struct AnyKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
    }

    /// Leftover temporary files of a killed save are removed by a later save once they are this old;
    /// a save takes well under a second, so a younger one may belong to a save still running.
    static let staleTempAge: TimeInterval = 3600

    /// `~/Library/Caches/cc-session-doctor/transcripts-v1.plist`. The file name is fixed (not `fileVersion`;
    /// the folder changed once, with the app's name, and `LegacyName.migrateCache` moves the old one): the version inside the file rejects an old layout and the next
    /// save overwrites it in place, so a bump never orphans a ~17 MB file.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cc-session-doctor", isDirectory: true)
            .appendingPathComponent("transcripts-v1.plist")
    }

    private var entries: [String: Entry] = [:]
    /// True when `entries` differs from what was last saved or loaded. Guarded by `lock`.
    private var dirty = false
    private let lock = NSLock()
    /// Serialises saves, so the file on disk is always the last snapshot taken.
    private let saveLock = NSLock()

    public init() {}

    public var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    /// Drops files under any of `roots` (all files when nil) that are not in `keep`, e.g.
    /// transcripts that left the scan window. Files elsewhere (another claude dir) are kept.
    public func retain(only keep: Set<String>, under roots: [String]? = nil) {
        lock.lock(); defer { lock.unlock() }
        let before = entries.count
        defer { if entries.count != before { dirty = true } }
        entries = entries.filter { e in
            if keep.contains(e.key) { return true }
            guard let roots else { return false }
            return !roots.contains { r in e.key.hasPrefix(r.hasSuffix("/") ? r : r + "/") }
        }
    }

    /// Writes the cache (offsets, counters, ids, timestamps: no transcript text) to `url`,
    /// owner-only, replacing the old file atomically.
    public func save(to url: URL) throws {
        saveLock.lock(); defer { saveLock.unlock() }
        lock.lock()
        let file = SavedFile(version: Self.fileVersion, entries: entries)
        // Cleared before the write: a change made during it stays dirty for the next save.
        dirty = false
        lock.unlock()
        let data = try autoreleasepool { () throws -> Data in
            let enc = PropertyListEncoder()
            enc.outputFormat = .binary
            return try enc.encode(file)
        }
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        // Created owner-only before any byte is written.
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try h.write(contentsOf: data); try h.close() } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        guard rename(tmp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw CocoaError(.fileWriteUnknown)
        }
        Self.removeStaleTemps(of: url)
    }

    /// Removes `.<name>.<UUID>.tmp` regular files next to `url` older than `staleTempAge`: what a save
    /// killed between create and rename leaves. Only this exact name pattern; never folders or links.
    static func removeStaleTemps(of url: URL, now: Date = Date()) {
        let dir = url.deletingLastPathComponent()
        let prefix = ".\(url.lastPathComponent)."
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
            let middle = name.dropFirst(prefix.count).dropLast(".tmp".count)
            guard UUID(uuidString: String(middle)) != nil else { continue }
            let path = dir.appendingPathComponent(name).path
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { continue }
            let modified = Double(st.st_mtimespec.tv_sec)
            guard now.timeIntervalSince1970 - modified > staleTempAge else { continue }
            unlink(path)
        }
    }

    /// `save(to:)` only when something changed since the last save or load. Returns whether it wrote.
    @discardableResult
    public func saveIfDirty(to url: URL) throws -> Bool {
        lock.lock(); let d = dirty; lock.unlock()
        guard d else { return false }
        do { try save(to: url) } catch { lock.lock(); dirty = true; lock.unlock(); throw error }
        return true
    }

    /// Replaces the in-memory cache with the saved one. False (cache unchanged) when the file
    /// is missing, unreadable, or from another version. Entries that cannot be decoded are left
    /// out (those transcripts are read again) and the cache is marked for saving.
    @discardableResult
    public func load(from url: URL) -> Bool {
        let decoded: SavedFile? = autoreleasepool {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListDecoder().decode(SavedFile.self, from: data)
        }
        guard let file = decoded, file.version == Self.fileVersion else { return false }
        lock.lock()
        entries = file.entries
        dirty = file.dropped > 0
        lock.unlock()
        return true
    }

    public func summary(url: URL, thresholds: Thresholds = Thresholds()) throws -> TranscriptSummary {
        let key = url.path
        lock.lock()
        let old = entries[key]
        var e = old ?? Entry()
        lock.unlock()
        let s = try TranscriptScanner.summarise(url: url, entry: &e, thresholds: thresholds)
        lock.lock()
        if old == nil || s.bytesRead > 0 || old?.cursor != e.cursor || old?.subs.mapValues(\.cursor) != e.subs.mapValues(\.cursor) {
            dirty = true
        }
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
        // Remembered labels describe the old file's lines.
        if main.reset { e.labels = [:] }
        var s = main.view.summary(sessionId: url.deletingPathExtension().lastPathComponent, path: url.path,
                                  thresholds: thresholds)
        s.bytes = main.size
        s.bytesRead = main.read
        let subDir = url.deletingPathExtension().appendingPathComponent("subagents")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: subDir.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }.sorted()
        var subs: [String: TranscriptCache.SubEntry] = [:]
        // Where each task's start line is, to read its label back.
        var refs: [String: (ref: ToolRef, file: URL)] = [:]
        for (id, ref) in main.view.tracker.taskRefs { refs[id] = (ref, url) }
        var ends = main.view.tracker.otherEnds
        var subCwds = Set<String>()
        for name in names {
            let file = subDir.appendingPathComponent(name)
            var st = e.subs[name] ?? TranscriptCache.SubEntry()
            guard let r = try? Incremental.advance(file, cursor: &st.cursor, acc: &st.acc) else { continue }
            subs[name] = st
            s.subagentCount += 1
            s.subagentTokens += r.view.total
            s.subagentBytes += r.size
            s.bytesRead += r.read
            if r.reset { e.labels = e.labels.filter { !$0.key.hasSuffix("@\(name)") } }
            for t in r.view.tracker.ordered where !s.backgroundTasks.contains(where: { $0.id == t.id }) {
                var t = t
                t.subagent = true
                s.backgroundTasks.append(t)
                if let ref = r.view.tracker.taskRefs[t.id] { refs[t.id] = (ref, file) }
            }
            ends.merge(r.view.tracker.otherEnds) { a, b in a + b }
            subCwds.formUnion(r.view.cwds)
        }
        e.subs = subs
        s.cwds = Array(Set(s.cwds).union(subCwds)).sorted()

        for i in s.backgroundTasks.indices {
            // A task can be ended in another file than the one that started it: a subagent's task is
            // often noticed by the main thread too, and sometimes only there.
            // The first end at or after the start; one from before it (a kill of an id that was not
            // running yet) does not count.
            let started = s.backgroundTasks[i].startedAt ?? -.infinity
            if s.backgroundTasks[i].isOpen,
               let end = ends[s.backgroundTasks[i].id]?.filter({ ($0.at ?? .infinity) >= started })
                   .min(by: { ($0.at ?? .infinity) < ($1.at ?? .infinity) }) {
                s.backgroundTasks[i].endStatus = end.status
                s.backgroundTasks[i].endedAt = end.at
            }
            let t = s.backgroundTasks[i]
            // Only open tasks are ever shown, so only they are worth a read back.
            guard t.isOpen, let ref = refs[t.id] else { continue }
            let key = "\(t.id)@\(ref.ref.offset)" + (ref.file == url ? "" : "@\(ref.file.lastPathComponent)")
            if let known = e.labels[key] {
                s.backgroundTasks[i].label = known
            } else {
                let l = label(of: ref.ref, in: ref.file)
                e.labels[key] = l
                s.backgroundTasks[i].label = l
            }
        }
        return s
    }

    /// Reads a background task's label back from the tool_use line it was started by.
    /// Empty when that line no longer holds that tool call (file rewritten).
    static func label(of ref: ToolRef, in url: URL) -> String {
        autoreleasepool {
            Lines.line(in: url, at: ref.offset) { line -> String? in
                guard let o = line.json(), let msg = o["message"] as? [String: Any] else { return nil }
                for item in (msg["content"] as? [[String: Any]]) ?? []
                where item["type"] as? String == "tool_use" && item["id"] as? String == ref.toolUseId {
                    return label(tool: ref.name, input: item["input"] as? [String: Any] ?? [:])
                }
                return nil
            } ?? ""
        }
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
            if let id = tag("task-id", in: block), let st = tag("status", in: block) { out.append((id, keyword(st))) }
            rest = after[end...]
        }
        return out
    }

    /// Statuses are short keywords (completed, failed, killed...). Anything else is someone's
    /// text quoting a notification, which must not reach the report or the saved cache.
    static func keyword(_ s: String) -> String {
        let ok = s.count <= 32 && s.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || $0 == "_" || $0 == "-"
        }
        return ok ? s : "other"
    }

    static func tag(_ name: String, in s: Substring) -> String? {
        guard let a = s.range(of: "<\(name)>"), let b = s[a.upperBound...].range(of: "</\(name)>") else { return nil }
        let v = s[a.upperBound..<b.lowerBound]
        return v.isEmpty || v.contains("<") || v.contains("\\") ? nil : String(v)
    }
}
