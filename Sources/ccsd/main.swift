import Foundation
import SessionMonitorCore

let usage = """
usage: ccsd [--scan] [--json] [--days N] [--claude-dir DIR] [--projects-dir DIR] [--no-leftovers] [--mcp-server]

Read-only scan of Claude Code sessions: live sessions, sessions waiting on you,
open background tasks, session health flags, leftover worktrees and transcripts.

  --json             print the full report as JSON (schemaVersion 1)
  --days N           scan transcripts modified in the last N days (default 14)
  --claude-dir DIR   default ~/.claude
  --projects-dir DIR repos holding .claude/worktrees (default ~/Projects)
  --no-leftovers     skip the worktree and transcript-folder inventory (faster)
  --cache            reuse and update the transcript cache the menu bar app keeps
                     (~/Library/Caches/cc-session-doctor; offsets and counters, no text)
  --mcp-server       run a read-only MCP server on stdin/stdout (see README)
  --bench            cold scan, warm scan, save, reload and scan again; print timings
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("ccsd: \(msg)\n\n\(usage)\n".utf8))
    exit(2)
}

let home = FileManager.default.homeDirectoryForCurrentUser
var json = false
var days = 14.0
var claudeDir = home.appendingPathComponent(".claude")
var projectsDir = home.appendingPathComponent("Projects")
var leftovers = true
var bench = false
var mcpServer = false
var useCache = false
var args = CommandLine.arguments.dropFirst()
@MainActor func value(_ flag: String) -> String {
    guard let v = args.popFirst() else { fail("\(flag) needs a value") }
    return v
}
while let a = args.popFirst() {
    switch a {
    case "--scan": break
    case "--json": json = true
    case "--days":
        guard let d = CLIArgs.parseDays(value(a)) else { fail("--days must be a number above 0 and at most 3650") }
        days = d
    case "--claude-dir": claudeDir = URL(fileURLWithPath: (value(a) as NSString).expandingTildeInPath)
    case "--projects-dir": projectsDir = URL(fileURLWithPath: (value(a) as NSString).expandingTildeInPath)
    case "--no-leftovers": leftovers = false
    case "--bench": bench = true
    case "--mcp-server": mcpServer = true
    case "--cache": useCache = true
    case "-h", "--help": print(usage); exit(0)
    default: fail("unknown argument \(a)")
    }
}
guard FileManager.default.fileExists(atPath: claudeDir.path) else { fail("no such directory: \(claudeDir.path)") }

if mcpServer {
    let cache = TranscriptCache()
    LegacyName.migrateCache() // the folder kept under the app's old name, if only that exists
    cache.load(from: TranscriptCache.defaultURL) // read only: never saved or pruned here
    let server = MCPServer(scan: {
        var o = ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: days,
                            now: Date().timeIntervalSince1970, includeLeftovers: true)
        o.includeProjects = true
        o.cache = cache
        return Scanner.scan(o)
    })
    server.serve(input: .standardInput, output: .standardOutput)
    exit(0)
}

/// Physical footprint in MB (what Activity Monitor shows as Memory).
func footprintMB() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
}

if bench {
    var o = ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: days,
                        now: Date().timeIntervalSince1970, includeLeftovers: false)
    func run(_ name: String) {
        o.now = Date().timeIntervalSince1970
        let r = Scanner.run(o)
        print("\(name): \(r.stats.transcriptsScanned) transcripts, read \(r.stats.bytesRead) of \(r.stats.bytesScanned) bytes in \(r.stats.durationMs) ms, footprint \(footprintMB()) MB")
    }
    o.cache = TranscriptCache()
    print("start: footprint \(footprintMB()) MB")
    run("cold")
    run("warm")
    let benchDir = FileManager.default.temporaryDirectory.appendingPathComponent("ccsd-bench-\(getpid())")
    let file = benchDir.appendingPathComponent("transcripts.plist")
    // Not `defer`: exit() and fail() below would skip it.
    func cleanUp() { try? FileManager.default.removeItem(at: benchDir) }
    var t = Date()
    do { try o.cache!.save(to: file) } catch { cleanUp(); fail("save failed: \(error)") }
    let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
    print("save: \(size / 1024) KB in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    // Drop the first cache so the numbers below are what a fresh launch holds.
    o.cache = nil
    print("released: footprint \(footprintMB()) MB")
    let reloaded = TranscriptCache()
    t = Date()
    guard reloaded.load(from: file) else { cleanUp(); fail("load failed") }
    print("load: \(reloaded.count) files in \(Int(Date().timeIntervalSince(t) * 1000)) ms, footprint \(footprintMB()) MB")
    o.cache = reloaded
    run("after reload")
    cleanUp()
    exit(0)
}

let now = Date().timeIntervalSince1970
var options = ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: days,
                          now: now, includeLeftovers: leftovers)
if useCache {
    let cache = TranscriptCache()
    LegacyName.migrateCache()
    cache.load(from: TranscriptCache.defaultURL)
    options.cache = cache
    // Same as the app's full scan, but only for a window at least as wide as the app's:
    // a narrower run must not shrink the cache the app relies on.
    options.pruneCache = CLIArgs.shouldPrune(days: days)
}
let report = Scanner.run(options)
if useCache, let cache = options.cache {
    do { try cache.saveIfDirty(to: TranscriptCache.defaultURL) } catch {
        FileHandle.standardError.write(Data("ccsd: could not save cache: \(error)\n".utf8))
    }
}

if json {
    do {
        FileHandle.standardOutput.write(try ReportEncoder.json(report))
        print()
    } catch {
        fail("could not encode report: \(error)")
    }
    exit(0)
}

func dur(_ s: Double?) -> String { DurationText.short(s) }
func size(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
func short(_ p: String?) -> String { PathText.tilde(p, home: home.path) }

print("Live sessions: \(report.live.count)   stale session files: \(report.staleSessionFiles.count)   " +
      "scanned \(report.stats.transcriptsScanned) transcripts (\(size(Int64(report.stats.bytesScanned)))) in \(report.stats.durationMs) ms")
if let e = report.stats.sessionsDirError {
    let dir = short(report.claudeDir + "/sessions")
    print(report.live.isEmpty
          ? "Can't read live sessions (\(dir): \(e)): live sessions and their tasks are unknown"
          : "Can't read all live sessions (\(dir): \(e)): the lists below may be incomplete")
}

print("\nNeeds you")
let liveUnknown = report.stats.sessionsDirError != nil && report.live.isEmpty
let liveIncomplete = report.stats.sessionsDirError != nil && !report.live.isEmpty
let unknownLine = "  unknown (can't read live sessions)"
if report.needsYou.isEmpty { print(liveUnknown ? unknownLine : liveIncomplete ? "  nothing in the sessions that could be read" : "  nothing") }
for n in report.needsYou {
    print("  \(dur(n.waitSeconds).padding(toLength: 6, withPad: " ", startingAt: 0)) \(n.reason.padding(toLength: 14, withPad: " ", startingAt: 0)) \(n.name ?? n.sessionId)  \(short(n.cwd))")
}

print("\nBackground tasks (live sessions)")
if report.backgroundTasks.isEmpty { print(liveUnknown ? unknownLine : liveIncomplete ? "  none open in the sessions that could be read" : "  none open") }
for t in report.backgroundTasks {
    let idle = t.outputIdleSeconds.map { "output idle \(dur($0))" } ?? "no output file"
    print("  \(t.state.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) \(dur(t.ageSeconds).padding(toLength: 6, withPad: " ", startingAt: 0)) \(idle.padding(toLength: 22, withPad: " ", startingAt: 0)) \(t.sessionName ?? t.sessionId)\(t.subagent == true ? " (subagent)" : ""): \(t.label)")
}
if report.stats.openTasksInEndedSessions > 0 {
    print("  (\(report.stats.openTasksInEndedSessions) tasks never closed in sessions that have ended)")
}

print("\nHealth flags (last \(Int(report.windowDays)) days)")
if report.health.isEmpty { print("  none") }
for h in report.health.prefix(15) {
    print("  \(h.live ? "LIVE " : "     ")\(short(h.cwd)) [\(h.sessionId.prefix(8))]: " + h.flags.map(\.detail).joined(separator: "; "))
}
if report.health.count > 15 { print("  ... \(report.health.count - 15) more (see --json)") }

if let l = report.leftovers {
    let safe = l.worktrees.filter(\.safeToRemove)
    print("\nLeftover worktrees: \(l.worktrees.count) (\(size(l.worktreeBytes))), safe to remove: \(safe.count) (\(size(l.safeWorktreeBytes)))")
    for w in l.worktrees.prefix(20) {
        let why = w.safeToRemove ? "safe" : w.blockers.joined(separator: ",")
        print("  \((w.sizeBytes.map(size) ?? "?").padding(toLength: 9, withPad: " ", startingAt: 0)) \(String(w.ageDays).padding(toLength: 4, withPad: " ", startingAt: 0))d \(short(w.path))  [\(why)]")
    }
    if l.worktrees.count > 20 { print("  ... \(l.worktrees.count - 20) more (see --json)") }
    let gone = l.transcriptFolders.filter { $0.cwdState == .gone }
    print("Transcript folders whose directory is gone: \(gone.count) (\(size(l.goneFolderBytes))); undetermined: \(l.transcriptFolders.count - gone.count)")
}
