import Foundation

/// One `~/.claude/sessions/<pid>.json` file (undocumented; read tolerantly).
/// Status seen in Claude Code 2.1.334: "idle", "busy", "waiting" (+ `waitingFor`).
public struct LiveSession: Codable, Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String?
    public var kind: String?
    public var entrypoint: String?
    public var status: String?
    public var waitingFor: String?
    public var name: String?
    /// Seconds since epoch (the file stores milliseconds).
    public var startedAt: Double?
    public var updatedAt: Double?
    public var statusUpdatedAt: Double?
    public var version: String?
    /// When the session file was last written (seconds since epoch); set by `list`, not read from JSON.
    public var fileModifiedAt: Double?

    public static func decode(_ data: Data) -> LiveSession? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pidN = o["pid"] as? NSNumber, CFGetTypeID(pidN) != CFBooleanGetTypeID(),
              let pid = Int32(exactly: pidN.doubleValue), pidN == NSNumber(value: pid), // no bool, fraction or wrap
              let sid = o["sessionId"] as? String else { return nil }
        func s(_ k: String) -> String? { o[k] as? String }
        func ms(_ k: String) -> Double? { // a JSON boolean also arrives as an NSNumber
            guard let n = o[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return n.doubleValue / 1000
        }
        return LiveSession(pid: pid, sessionId: sid, cwd: s("cwd"), kind: s("kind"),
                           entrypoint: s("entrypoint"), status: s("status"), waitingFor: s("waitingFor"),
                           name: s("name"), startedAt: ms("startedAt"), updatedAt: ms("updatedAt"),
                           statusUpdatedAt: ms("statusUpdatedAt"), version: s("version"))
    }

    /// Reads every `<pid>.json` in the sessions directory whose payload names that pid (canonical
    /// positive numbers only). Inconsistent files and unparseable ones of gone processes are skipped; one
    /// that cannot be read, or a running process's one that does not parse, is skipped and reported as the
    /// error, since the live list is then incomplete.
    public static func load(sessionsDir: URL) -> [LiveSession] { list(sessionsDir: sessionsDir).sessions }

    /// Like `load`, plus why the directory could not be listed or a session file in it could not be read
    /// (the sessions that were read are still returned). A directory that does not exist yet is not an
    /// error unless Claude Code has left transcripts beside it.
    public static func list(sessionsDir: URL) -> (sessions: [LiveSession], error: String?) {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: sessionsDir.path)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            // No session has run yet, unless Claude Code left transcripts: then the folder moved or
            // was removed, and who is live cannot be told.
            let projects = sessionsDir.deletingLastPathComponent().appendingPathComponent("projects").path
            return ([], FileManager.default.fileExists(atPath: projects) ? "no sessions folder at \(sessionsDir.path)" : nil)
        } catch let e as CocoaError {
            let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }
            return ([], posix.map { String(cString: strerror(Int32($0))) } ?? "cannot list \(sessionsDir.path)")
        } catch {
            return ([], "cannot list \(sessionsDir.path)")
        }
        // Claude Code writes `<its pid>.json` holding that pid. Only such files count: file names are
        // unique, so pids are. A copied or stale file whose payload names another pid would otherwise be a
        // second row with that pid, or a phantom session of whatever process now has the file-name pid.
        var unreadable: String?
        let sessions = names.sorted().compactMap { name -> LiveSession? in
            guard name.hasSuffix(".json"), let pid = Int32(name.dropLast(5)), "\(pid).json" == name, pid > 0
            else { return nil }
            let url = sessionsDir.appendingPathComponent(name)
            let d: Data
            do {
                d = try Data(contentsOf: url)
            } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
                return nil // the session ended between listing and reading
            } catch {
                let posix = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)
                    .flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }
                unreadable = unreadable ?? "cannot read \(name): " + (posix.map { String(cString: strerror(Int32($0))) } ?? "read failed")
                return nil
            }
            guard var s = decode(d) else {
                // A running process's file that does not decode (caught mid-write, or the format changed)
                // hides a live session: report it. A gone process's leftover is just stale, and so is one
                // last written before the pid's current process started (the pid was reused).
                let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate?.timeIntervalSince1970
                if ProcessProbe.isAlive(pid: pid),
                   ProcessProbe.matches(processStart: ProcessProbe.startTime(pid: pid), sessionStartedAt: written,
                                        slack: ProcessProbe.fileTimeSlack) {
                    unreadable = unreadable ?? "cannot read \(name): unrecognised contents"
                }
                return nil
            }
            guard s.pid == pid else { return nil }
            s.fileModifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970
            return s
        }
        return (sessions, unreadable)
    }
}

public enum ProcessProbe {
    /// True if a process with this PID exists (EPERM still means it exists).
    public static func isAlive(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// When the process started, in seconds since the epoch; nil if it does not exist or cannot be read.
    public static func startTime(pid: Int32) -> Double? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == pid else { return nil }
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }

    /// Slack between a session's `startedAt` and its process's start time.
    public static let startSlack = 60.0

    /// False when the process started more than a minute after the session did: the PID was reused.
    /// True when either time is unknown.
    public static func matches(processStart: Double?, sessionStartedAt: Double?, slack: Double = startSlack) -> Bool {
        guard let p = processStart, let s = sessionStartedAt else { return true }
        return p <= s + slack
    }

    /// Slack between a session file's last write and its process's start: both come from the kernel's
    /// clock and the process always starts before it writes, so only rounding is allowed for.
    static let fileTimeSlack = 1.0

    /// Whether this session's own process is still running (not just some process with the same PID).
    /// Without `startedAt` the file's last write stands in: the session's process wrote it, so it started
    /// before then; a process that took the pid over started after.
    public static func isAlive(_ s: LiveSession) -> Bool {
        guard isAlive(pid: s.pid) else { return false }
        let p = startTime(pid: s.pid)
        if let started = s.startedAt { return matches(processStart: p, sessionStartedAt: started) }
        return matches(processStart: p, sessionStartedAt: s.fileModifiedAt, slack: fileTimeSlack)
    }
}

public struct NeedsYouItem: Codable, Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    public var name: String?
    public var cwd: String?
    /// `waitingFor` when waiting, else the status ("idle").
    public var reason: String
    public var status: String
    public var waitSeconds: Double?
}

public enum NeedsYou {
    /// Live sessions that are waiting on the user, then idle ones; longest wait first in each group.
    public static func items(live: [LiveSession], isAlive: (Int32) -> Bool, now: Double) -> [NeedsYouItem] {
        let rows = live.compactMap { s -> NeedsYouItem? in
            guard let st = s.status, st == "waiting" || st == "idle", isAlive(s.pid) else { return nil }
            let wait = s.statusUpdatedAt.map { max(0, now - $0) }
            return NeedsYouItem(pid: s.pid, sessionId: s.sessionId, name: s.name, cwd: s.cwd,
                                reason: st == "waiting" ? (s.waitingFor ?? "waiting") : st,
                                status: st, waitSeconds: wait)
        }
        return rows.sorted {
            if ($0.status == "waiting") != ($1.status == "waiting") { return $0.status == "waiting" }
            return ($0.waitSeconds ?? -1) > ($1.waitSeconds ?? -1)
        }
    }
}
