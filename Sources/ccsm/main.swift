import Foundation
import SessionMonitorCore

let usage = """
usage: ccsm [--scan] [--json] [--days N] [--claude-dir DIR] [--projects-dir DIR] [--no-leftovers]

Read-only scan of Claude Code sessions: live sessions, sessions waiting on you,
open background tasks, session health flags, leftover worktrees and transcripts.

  --json             print the full report as JSON (schemaVersion 1)
  --days N           scan transcripts modified in the last N days (default 14)
  --claude-dir DIR   default ~/.claude
  --projects-dir DIR repos holding .claude/worktrees (default ~/Projects)
  --no-leftovers     skip the worktree and transcript-folder inventory (faster)
  --bench            scan twice with a transcript cache and print timings
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("ccsm: \(msg)\n\n\(usage)\n".utf8))
    exit(2)
}

let home = FileManager.default.homeDirectoryForCurrentUser
var json = false
var days = 14.0
var claudeDir = home.appendingPathComponent(".claude")
var projectsDir = home.appendingPathComponent("Projects")
var leftovers = true
var bench = false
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
        guard let d = Double(value(a)), d > 0 else { fail("--days must be a positive number") }
        days = d
    case "--claude-dir": claudeDir = URL(fileURLWithPath: (value(a) as NSString).expandingTildeInPath)
    case "--projects-dir": projectsDir = URL(fileURLWithPath: (value(a) as NSString).expandingTildeInPath)
    case "--no-leftovers": leftovers = false
    case "--bench": bench = true
    case "-h", "--help": print(usage); exit(0)
    default: fail("unknown argument \(a)")
    }
}
guard FileManager.default.fileExists(atPath: claudeDir.path) else { fail("no such directory: \(claudeDir.path)") }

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
    o.cache = TranscriptCache()
    for run in ["cold", "warm"] {
        o.now = Date().timeIntervalSince1970
        let r = Scanner.run(o)
        print("\(run): \(r.stats.transcriptsScanned) transcripts, read \(r.stats.bytesRead) of \(r.stats.bytesScanned) bytes in \(r.stats.durationMs) ms, footprint \(footprintMB()) MB")
    }
    exit(0)
}

let now = Date().timeIntervalSince1970
let report = Scanner.run(ScanOptions(claudeDir: claudeDir, projectsDir: projectsDir, days: days,
                                     now: now, includeLeftovers: leftovers))

if json {
    do {
        FileHandle.standardOutput.write(try ReportEncoder.json(report))
        print()
    } catch {
        fail("could not encode report: \(error)")
    }
    exit(0)
}

func dur(_ s: Double?) -> String {
    guard let s else { return "?" }
    if s < 90 { return "\(Int(s))s" }
    if s < 5400 { return "\(Int(s / 60))m" }
    if s < 172_800 { return String(format: "%.1fh", s / 3600) }
    return "\(Int(s / 86400))d"
}
func size(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}
func short(_ p: String?) -> String {
    guard let p else { return "?" }
    return p.replacingOccurrences(of: home.path, with: "~")
}

print("Live sessions: \(report.live.count)   stale session files: \(report.staleSessionFiles.count)   " +
      "scanned \(report.stats.transcriptsScanned) transcripts (\(size(Int64(report.stats.bytesScanned)))) in \(report.stats.durationMs) ms")

print("\nNeeds you")
if report.needsYou.isEmpty { print("  nothing") }
for n in report.needsYou {
    print("  \(dur(n.waitSeconds).padding(toLength: 6, withPad: " ", startingAt: 0)) \(n.reason.padding(toLength: 14, withPad: " ", startingAt: 0)) \(n.name ?? n.sessionId)  \(short(n.cwd))")
}

print("\nBackground tasks (live sessions)")
if report.backgroundTasks.isEmpty { print("  none open") }
for t in report.backgroundTasks {
    let idle = t.outputIdleSeconds.map { "output idle \(dur($0))" } ?? "no output file"
    print("  \(t.state.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) \(dur(t.ageSeconds).padding(toLength: 6, withPad: " ", startingAt: 0)) \(idle.padding(toLength: 22, withPad: " ", startingAt: 0)) \(t.sessionName ?? t.sessionId): \(t.label)")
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
        print("  \(size(w.sizeBytes).padding(toLength: 9, withPad: " ", startingAt: 0)) \(String(w.ageDays).padding(toLength: 4, withPad: " ", startingAt: 0))d \(short(w.path))  [\(why)]")
    }
    if l.worktrees.count > 20 { print("  ... \(l.worktrees.count - 20) more (see --json)") }
    let gone = l.transcriptFolders.filter { $0.cwdState == .gone }
    print("Transcript folders whose directory is gone: \(gone.count) (\(size(l.goneFolderBytes))); undetermined: \(l.transcriptFolders.count - gone.count)")
}
