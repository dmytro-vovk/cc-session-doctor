import Foundation

/// The facts the "safe to remove" rule looks at, split out so the rule is testable without git.
public struct WorktreeFacts: Sendable {
    public var dirtyCount: Int
    public var headOnBranch: Bool
    public var upstream: String?
    public var ahead: Int?
    public var secretLikeIgnored: [String]
    public var liveSession: Bool
    public var gitError: Bool
}

public enum WorktreeSafety {
    /// Empty means safe: clean, HEAD reachable from a branch, nothing unpushed, no live session,
    /// no secret-like ignored files (Claude's own cleanup does not count `.env` as work).
    public static func blockers(_ f: WorktreeFacts) -> [String] {
        if f.gitError { return ["git_error"] }
        var b: [String] = []
        if f.dirtyCount > 0 { b.append("uncommitted_changes") }
        if !f.headOnBranch { b.append("head_not_on_any_branch") }
        if f.upstream != nil, (f.ahead ?? 1) > 0 { b.append("unpushed_commits") }
        if f.liveSession { b.append("live_session") }
        if !f.secretLikeIgnored.isEmpty { b.append("secret_like_ignored_files") }
        return b
    }
}

public struct WorktreeReport: Encodable, Sendable {
    public var path: String
    public var repo: String
    /// nil when HEAD is detached.
    public var branch: String?
    public var headOnBranch: Bool
    public var dirtyCount: Int
    public var upstream: String?
    public var ahead: Int?
    public var ignoredCount: Int
    /// Paths only, never contents.
    public var secretLikeIgnored: [String]
    public var sizeBytes: Int64
    public var ageDays: Int
    public var liveSession: Bool
    public var blockers: [String]
    public var safeToRemove: Bool { blockers.isEmpty }

    enum CodingKeys: String, CodingKey {
        case path, repo, branch, headOnBranch, dirtyCount, upstream, ahead, ignoredCount, secretLikeIgnored,
             sizeBytes, ageDays, liveSession, blockers, safeToRemove
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path); try c.encode(repo, forKey: .repo)
        try c.encode(branch, forKey: .branch); try c.encode(headOnBranch, forKey: .headOnBranch)
        try c.encode(dirtyCount, forKey: .dirtyCount); try c.encode(upstream, forKey: .upstream)
        try c.encode(ahead, forKey: .ahead); try c.encode(ignoredCount, forKey: .ignoredCount)
        try c.encode(secretLikeIgnored, forKey: .secretLikeIgnored); try c.encode(sizeBytes, forKey: .sizeBytes)
        try c.encode(ageDays, forKey: .ageDays); try c.encode(liveSession, forKey: .liveSession)
        try c.encode(blockers, forKey: .blockers); try c.encode(safeToRemove, forKey: .safeToRemove)
    }
}

enum Run {
    /// Collects pipe output from a readability handler (which runs on another queue).
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        let eof = DispatchSemaphore(value: 0)
        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
        var snapshot: Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    /// Runs a tool and returns stdout, or nil on a non-zero exit, launch failure or timeout.
    /// With `acceptFailure`, stdout is returned whatever the exit status (nil only on launch failure or timeout).
    /// A child still running after `timeout` seconds is terminated (SIGTERM; it is our own child).
    static func out(_ tool: String, _ args: [String], cwd: URL? = nil, timeout: TimeInterval = 30,
                    env extra: [String: String] = [:], acceptFailure: Bool = false) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0" // read-only: never take index.lock
        env["LC_ALL"] = "C"
        env.merge(extra) { _, new in new }
        p.environment = env
        let o = Pipe()
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        let sink = Sink()
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        o.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; sink.eof.signal() } else { sink.append(d) }
        }
        do { try p.run() } catch {
            o.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            // A child that ignores SIGTERM would linger: escalate (our own child only).
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            o.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // The child is gone; drain what is left. A grandchild holding the pipe open must not hang us.
        _ = sink.eof.wait(timeout: .now() + 2)
        o.fileHandleForReading.readabilityHandler = nil
        return (acceptFailure || p.terminationStatus == 0) ? String(decoding: sink.snapshot, as: UTF8.self) : nil
    }

    /// Never let an inspected repo's config run a command (`core.fsmonitor` is executed by `git status`).
    static let gitSafety = ["-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false"]

    /// Environment for every git call. In a partial clone git would lazy-fetch a missing object over the
    /// network, running `core.sshCommand`, `remote.*.uploadpack` etc. from the inspected repo's config.
    static let gitEnv = ["GIT_NO_LAZY_FETCH": "1"]

    static func git(_ dir: URL, _ args: String...) -> String? {
        out("/usr/bin/git", gitSafety + ["-C", dir.path] + args, env: gitEnv)
    }
}

public enum WorktreeInspector {
    static let secretish = try! NSRegularExpression(
        pattern: #"(^|/)\.env|secret|\.pem$|\.key$|credentials|id_rsa|id_ed25519"#, options: [.caseInsensitive])

    /// `<projects>/*/.claude/worktrees/*` and one nested level (`a/b/.claude/worktrees/*`).
    public static func discover(projectsDir: URL) -> [URL] {
        let fm = FileManager.default
        func subdirs(_ u: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        var repos = subdirs(projectsDir)
        repos += repos.flatMap(subdirs)
        var out: [URL] = []
        for r in repos {
            let wtRoot = r.appendingPathComponent(".claude/worktrees")
            for w in subdirs(wtRoot) where fm.fileExists(atPath: w.appendingPathComponent(".git").path) {
                out.append(w)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    public static func inspect(_ dir: URL, liveCwds: [String], now: Double) -> WorktreeReport {
        let path = dir.standardizedFileURL.path
        let repo = path.components(separatedBy: "/.claude/worktrees/").first ?? path
        var gitError = false
        func g(_ args: [String]) -> String? {
            let r = Run.out("/usr/bin/git", Run.gitSafety + ["-C", path] + args, env: Run.gitEnv)
            if r == nil { gitError = true }
            return r
        }
        func g(_ args: String...) -> String? { g(args) }
        // One `git status` serves both counts: `!! ` lines are ignored, every other line is dirty.
        // `git status` runs a configured clean/process filter on a stat-dirty file, and that is arbitrary
        // code from the inspected repo's config. Blank every driver's clean/process and force
        // `required=false` (a required driver whose command is blank would make status exit 128), through
        // GIT_CONFIG_* env (`-c` splits at the first `=`, so a driver name containing `=` escapes it).
        // Blanked drivers make filtered files compare raw, so they may show as modified, which errs toward
        // "not safe". Reading config executes nothing. Fail closed: if the driver list cannot be read,
        // do not run `git status` at all.
        var statusLines: [Substring] = []
        if let cfg = Run.out("/usr/bin/git", Run.gitSafety + ["-C", path, "config", "--null", "--list"], env: Run.gitEnv) {
            let env = filterEnv(names: filterDriverNames(fromNullConfig: cfg)).merging(Run.gitEnv) { a, _ in a }
            // A `.gitmodules` file means status could descend into submodules and run git under their own
            // configs (not covered by our overrides): skip them and never report such a worktree as safe.
            let hasSubmodules = FileManager.default.fileExists(atPath: path + "/.gitmodules")
            if hasSubmodules { gitError = true }
            let args = ["status", "--porcelain", "--ignored=matching", "-unormal"] + (hasSubmodules ? ["--ignore-submodules=all"] : [])
            if let o = Run.out("/usr/bin/git", Run.gitSafety + ["-C", path] + args, env: env) {
                statusLines = o.split(separator: "\n")
            } else { gitError = true }
        } else { gitError = true }
        let ignored = statusLines.filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }
        let status = statusLines.filter { !$0.hasPrefix("!! ") }
        let head = g("rev-parse", "--abbrev-ref", "HEAD")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = (head == nil || head == "HEAD") ? nil : head
        // `rev-parse @{u}` exits non-zero both for "no upstream" and for a failure, so ask for-each-ref:
        // it succeeds with empty output when there is no upstream (and a failure sets gitError).
        // Detached HEAD has none. A configured upstream whose ref is gone is still reported (ahead is
        // then unknown, which blocks).
        var upstream: String?
        if let branch {
            let u = g("for-each-ref", "--format=%(upstream:short)", "refs/heads/" + branch)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            upstream = (u?.isEmpty ?? true) ? nil : u
        }
        var ahead: Int?
        if upstream != nil { ahead = g("rev-list", "--count", "@{u}..HEAD").flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        let containing = g("for-each-ref", "--contains", "HEAD", "--format=%(refname)", "refs/heads", "refs/remotes")?
            .split(separator: "\n").filter { !$0.hasSuffix("/HEAD") } ?? []
        // Every ignored file, not just top-level entries: `--ignored=matching` shows a wholly
        // ignored directory as `config/` and would hide `config/.env`. No directory is skipped:
        // a false positive only asks for a human look, a miss loses a secret.
        let allIgnored = (g("ls-files", "--others", "--ignored", "--exclude-standard", "-z") ?? "")
            .split(separator: "\0").map(String.init)
        let secrets = allIgnored.filter { p in
            secretish.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)) != nil
        }.sorted()
        let realPath = resolved(path)
        let live = liveCwds.contains { c in
            let rc = resolved(c)
            return rc == realPath || rc.hasPrefix(realPath + "/")
        }
        let facts = WorktreeFacts(dirtyCount: status.count, headOnBranch: !containing.isEmpty, upstream: upstream,
                                  ahead: ahead, secretLikeIgnored: secrets, liveSession: live, gitError: gitError)
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? now
        return WorktreeReport(path: path, repo: repo, branch: branch, headOnBranch: facts.headOnBranch,
                              dirtyCount: status.count, upstream: upstream, ahead: ahead,
                              ignoredCount: ignored.count, secretLikeIgnored: secrets,
                              sizeBytes: diskUsage(path), ageDays: max(0, Int((now - mtime) / 86400)),
                              liveSession: live, blockers: WorktreeSafety.blockers(facts))
    }

    /// `realpath`, resolving the deepest existing ancestor when the path itself is gone
    /// (a session's cwd may have been deleted); the standardized path if nothing resolves.
    public static func resolved(_ path: String) -> String {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        var head = std
        var tail: [String] = []
        while true {
            if let r = realpath(head, nil) {
                defer { free(r) }
                return ([String(cString: r)] + tail.reversed()).joined(separator: "/")
                    .replacingOccurrences(of: "//", with: "/")
            }
            if head == "/" || head.isEmpty { return std }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
    }

    /// Filter driver names from `git config --null --list` output (entries `key\nvalue\0`). A driver is any
    /// `filter.<name>.<clean|process|smudge|required>` key; the name may contain dots, `=` or spaces and is
    /// everything between `filter.` and the last `.`. Git lowercases the section and variable, not the name.
    static func filterDriverNames(fromNullConfig out: String) -> [String] {
        var names: [String] = []
        for entry in out.split(separator: "\0", omittingEmptySubsequences: true) {
            let key = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard key.hasPrefix("filter."), let dot = key.lastIndex(of: ".") else { continue }
            let start = key.index(key.startIndex, offsetBy: 7)
            guard dot > start else { continue }
            guard ["clean", "process", "smudge", "required"].contains(String(key[key.index(after: dot)...])) else { continue }
            let name = String(key[start..<dot])
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// `GIT_CONFIG_COUNT/KEY_i/VALUE_i` env blanking each driver's clean and process and setting `required=false`.
    /// An inherited `GIT_CONFIG_COUNT` is replaced by ours (inherited KEY_/VALUE_ pairs are overwritten too).
    static func filterEnv(names: [String]) -> [String: String] {
        var pairs: [(String, String)] = []
        for n in names {
            pairs.append(("filter.\(n).clean", ""))
            pairs.append(("filter.\(n).process", ""))
            pairs.append(("filter.\(n).required", "false"))
        }
        var env = ["GIT_CONFIG_COUNT": String(pairs.count)]
        for (i, kv) in pairs.enumerated() { env["GIT_CONFIG_KEY_\(i)"] = kv.0; env["GIT_CONFIG_VALUE_\(i)"] = kv.1 }
        return env
    }

    static func diskUsage(_ path: String) -> Int64 {
        guard let o = Run.out("/usr/bin/du", ["-sk", path], timeout: 300, acceptFailure: true),
              let kb = Int64(o.split(whereSeparator: { $0 == "\t" || $0 == " " }).first ?? "") else { return 0 }
        return kb * 1024
    }
}

public enum CwdState: String, Codable, Sendable { case exists, gone, undetermined }

public struct TranscriptFolder: Codable, Sendable {
    public var name: String
    public var path: String
    /// The cwd recorded inside the transcripts (the folder name encoding is lossy).
    public var cwd: String?
    public var cwdState: CwdState
    public var isWorktree: Bool
    public var sessionCount: Int
    public var sizeBytes: Int64
    public var lastModified: Double?
}

public enum TranscriptFolders {
    public static func index(projectsRoot: URL) -> [TranscriptFolder] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: projectsRoot.path)) ?? []).sorted()
        return names.compactMap { name in
            let dir = projectsRoot.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
                .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                .sorted { $0.1 > $1.1 }
            var cwd: String?
            for (f, _) in files.prefix(3) {
                cwd = firstCwd(f)
                if cwd != nil { break }
            }
            let state: CwdState = cwd.map(cwdState) ?? .undetermined
            return TranscriptFolder(name: name, path: dir.path, cwd: cwd, cwdState: state,
                                    isWorktree: name.contains("-claude-worktrees-") || (cwd?.contains("/.claude/worktrees/") ?? false),
                                    sessionCount: files.count, sizeBytes: state == .exists ? 0 : treeSize(dir),
                                    lastModified: files.first.map { $0.1.timeIntervalSince1970 })
        }
    }

    /// `gone` only when the path is really absent: an unmounted `/Volumes/<x>` or an ancestor we
    /// cannot search says nothing about the path, so it is `undetermined`.
    static func cwdState(_ path: String) -> CwdState {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { return .exists }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes", !fm.fileExists(atPath: "/Volumes/" + parts[1]) {
            return .undetermined
        }
        var ancestor = (path as NSString).deletingLastPathComponent
        while !ancestor.isEmpty, ancestor != "/", !fm.fileExists(atPath: ancestor) {
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }
        if ancestor.isEmpty { ancestor = "/" }
        return access(ancestor, X_OK) == 0 ? .gone : .undetermined
    }

    static func firstCwd(_ url: URL) -> String? {
        var found: String?
        _ = try? Lines.forEachLineWhile(url, maxBytes: 4 << 20) { line in
            if let c = line.rawString(after: "\"cwd\":\""), !c.isEmpty { found = c; return false }
            // Escapes or `"cwd": "` spacing defeat the raw scan; fall back to a full parse.
            if line.contains("\"cwd\""), let c = line.json()?["cwd"] as? String, !c.isEmpty { found = c; return false }
            return true
        }
        return found
    }

    static func treeSize(_ dir: URL) -> Int64 {
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileAllocatedSizeKey, .isRegularFileKey])
        while let u = e?.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: [.fileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileAllocatedSize ?? 0) }
        }
        return total
    }
}
