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
}

/// Everything the scanner keeps about one main-thread transcript, resumable at a line boundary.
/// Holds metadata only, never message content (it is saved to disk by `TranscriptCache.save`).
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
    var toolUses: [String: ToolRef] = [:]
    var toolUseOrder: [String] = []
    /// Labels are always empty here; see `taskRefs`.
    var tasks: [String: BackgroundTask] = [:]
    var taskRefs: [String: ToolRef] = [:]
    var order: [String] = []

    init() {}

    mutating func close(_ id: String, status: String) {
        guard var t = tasks[id], t.isOpen else { return }
        t.endStatus = status
        t.endedAt = lastTs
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
        if cwd == nil {
            if let c = line.rawString(after: "\"cwd\":\""), !c.isEmpty {
                cwd = c
            } else if line.contains("\"cwd\""), let c = line.json()?["cwd"] as? String, !c.isEmpty {
                // Escapes (a quote or backslash in the path) defeat the raw scan.
                cwd = c
            }
        }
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
                    remember(ToolRef(toolUseId: id, name: name, offset: line.offset))
                }
            }
        }

        if line.contains("\"backgroundTaskId\""), let o = line.json(),
           let tr = o["toolUseResult"] as? [String: Any], let tid = tr["backgroundTaskId"] as? String,
           tasks[tid] == nil {
            var tool = "unknown"
            if let msg = o["message"] as? [String: Any], let content = msg["content"] as? [[String: Any]] {
                for c in content {
                    if let tu = c["tool_use_id"] as? String, let known = toolUses[tu] {
                        tool = known.name
                        taskRefs[tid] = known
                    }
                }
            }
            tasks[tid] = BackgroundTask(id: tid, label: "", tool: tool, startedAt: lastTs, endedAt: nil,
                                        endStatus: nil, outputPath: tr["backgroundOutputPath"] as? String,
                                        timedOutAfterMs: (tr["timedOutAfterMs"] as? NSNumber)?.intValue)
            order.append(tid)
        }

        // Only genuine notification entries close a task. The text also shows up quoted in tool output,
        // api-request blobs, prompt snapshots and pasted text, so the entry shape is checked (parsing the
        // line only when it mentions a notification, which is rare).
        if line.contains("<task-notification>"), let o = line.json(), Self.isGenuineNotification(o) {
            for (id, status) in TranscriptScanner.notifications(in: line.string) { close(id, status: status) }
        }
    }

    // Saved layout: the large arrays are packed into binary blobs (property-list arrays of
    // numbers are slow and large to encode for ~10^6 timestamps).
    enum CodingKeys: String, CodingKey {
        case cwd, times, lastTs, compactions, usageIds, usageValues, anonUsage, toolUses, toolUseOrder,
             tasks, taskRefs, order
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(cwd, forKey: .cwd)
        try c.encode(Pack.doubles(times), forKey: .times)
        try c.encodeIfPresent(lastTs, forKey: .lastTs)
        try c.encode(compactions, forKey: .compactions)
        let ids = Array(usageById.keys)
        try c.encode(ids, forKey: .usageIds)
        try c.encode(Pack.tokens(ids.map { usageById[$0]! }), forKey: .usageValues)
        try c.encode(Pack.tokens(anonUsage), forKey: .anonUsage)
        try c.encode(toolUses, forKey: .toolUses)
        try c.encode(toolUseOrder, forKey: .toolUseOrder)
        try c.encode(tasks, forKey: .tasks)
        try c.encode(taskRefs, forKey: .taskRefs)
        try c.encode(order, forKey: .order)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        times = Pack.doubles(try c.decode(Data.self, forKey: .times))
        lastTs = try c.decodeIfPresent(Double.self, forKey: .lastTs)
        compactions = try c.decode(Int.self, forKey: .compactions)
        let ids = try c.decode([String].self, forKey: .usageIds)
        let values = Pack.tokens(try c.decode(Data.self, forKey: .usageValues))
        guard ids.count == values.count else {
            throw DecodingError.dataCorruptedError(forKey: .usageValues, in: c, debugDescription: "count mismatch")
        }
        usageById = Dictionary(zip(ids, values), uniquingKeysWith: { _, b in b })
        anonUsage = Pack.tokens(try c.decode(Data.self, forKey: .anonUsage))
        toolUses = try c.decode([String: ToolRef].self, forKey: .toolUses)
        toolUseOrder = try c.decode([String].self, forKey: .toolUseOrder)
        tasks = try c.decode([String: BackgroundTask].self, forKey: .tasks)
        // Saves from before statuses were restricted to keywords may hold other text.
        for (id, t) in tasks { if let st = t.endStatus { tasks[id]?.endStatus = TranscriptScanner.keyword(st) } }
        taskRefs = try c.decode([String: ToolRef].self, forKey: .taskRefs)
        order = try c.decode([String].self, forKey: .order)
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
    static let fileVersion = 3

    struct SavedFile: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    /// `~/Library/Caches/cc-session-monitor/transcripts-v1.plist`. The name is fixed (it is the name the app
    /// has always used, not `fileVersion`): the version inside the file rejects an old layout and the next
    /// save overwrites it in place, so a bump never orphans a ~35 MB file (the tool deletes nothing).
    public static var defaultURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cc-session-monitor", isDirectory: true)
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
    /// is missing, unreadable, or from another version.
    @discardableResult
    public func load(from url: URL) -> Bool {
        let decoded: SavedFile? = autoreleasepool {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListDecoder().decode(SavedFile.self, from: data)
        }
        guard let file = decoded, file.version == Self.fileVersion else { return false }
        lock.lock()
        entries = file.entries
        dirty = false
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
        for i in s.backgroundTasks.indices {
            let t = s.backgroundTasks[i]
            // Only open tasks are ever shown, so only they are worth a read back.
            guard t.isOpen, let ref = main.view.taskRefs[t.id] else { continue }
            let key = "\(t.id)@\(ref.offset)"
            if let known = e.labels[key] {
                s.backgroundTasks[i].label = known
            } else {
                let l = label(of: ref, in: url)
                e.labels[key] = l
                s.backgroundTasks[i].label = l
            }
        }

        let subDir = url.deletingPathExtension().appendingPathComponent("subagents")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: subDir.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }
        var subs: [String: TranscriptCache.SubEntry] = [:]
        for name in names {
            var st = e.subs[name] ?? TranscriptCache.SubEntry()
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
