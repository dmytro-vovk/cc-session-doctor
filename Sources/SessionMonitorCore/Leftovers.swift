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
    /// The index has gitlinks (embedded repos). We never run git inside them (their config could run
    /// commands), so their own uncommitted work is unknown: never safe.
    public var hasSubmodules = false
    /// The live sessions could not be read (`~/.claude/sessions` unreadable): one may be working here.
    public var liveSessionsUnknown = false
    /// A live session's transcript (or a subagent's) records a cwd inside the worktree.
    public var inUseBySession = false
    /// Git admin files (index, HEAD, logs/HEAD) changed recently, or could not be read.
    public var recentlyActive = false
    public var locked = false
    /// Not one of the repo's linked worktrees (or the list could not be read).
    public var notAWorktree = false
}

public enum WorktreeSafety {
    /// The order `blockers` lists them in; `ordered` puts a list into it (unknown names last, as given).
    static let order = ["uncommitted_changes", "head_not_on_any_branch", "unpushed_commits", "submodules_not_checked",
                        "live_session", "live_sessions_unknown", "secret_like_ignored_files",
                        "in_use_by_session", "recently_active", "locked", "not_a_worktree"]

    public static func ordered(_ blockers: [String]) -> [String] {
        let rank = { (b: String) in order.firstIndex(of: b) ?? order.count }
        return blockers.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// Blockers that do not depend on `git status` succeeding.
    static func sessionAndAdminBlockers(_ f: WorktreeFacts) -> [String] {
        var b: [String] = []
        if f.inUseBySession { b.append("in_use_by_session") }
        if f.recentlyActive { b.append("recently_active") }
        if f.locked { b.append("locked") }
        if f.notAWorktree { b.append("not_a_worktree") }
        return b
    }

    /// Empty means safe: clean, HEAD reachable from a branch, nothing unpushed, no live session,
    /// no secret-like ignored files (Claude's own cleanup does not count `.env` as work).
    public static func blockers(_ f: WorktreeFacts) -> [String] {
        if f.gitError { return ["git_error"] + sessionAndAdminBlockers(f) }
        var b: [String] = []
        if f.dirtyCount > 0 { b.append("uncommitted_changes") }
        if !f.headOnBranch { b.append("head_not_on_any_branch") }
        if f.upstream != nil, (f.ahead ?? 1) > 0 { b.append("unpushed_commits") }
        if f.hasSubmodules { b.append("submodules_not_checked") }
        if f.liveSession { b.append("live_session") }
        if f.liveSessionsUnknown { b.append("live_sessions_unknown") }
        if !f.secretLikeIgnored.isEmpty { b.append("secret_like_ignored_files") }
        b += sessionAndAdminBlockers(f)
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
    /// nil when `du` gave no total (did not run, timed out). Unreadable subfolders give the size of the
    /// readable part, as `du` prints it.
    public var sizeBytes: Int64?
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

extension Leftovers {
    /// Safe to remove first, then largest first; an unknown size after the known ones of its group.
    public static func ordered(_ w: [WorktreeReport]) -> [WorktreeReport] {
        w.enumerated().sorted {
            ($0.element.safeToRemove ? 0 : 1, -($0.element.sizeBytes ?? -1), $0.offset)
                < ($1.element.safeToRemove ? 0 : 1, -($1.element.sizeBytes ?? -1), $1.offset)
        }.map(\.element)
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

    /// Runs a tool and returns stdout, or nil on a non-zero exit, launch failure, timeout, or output that did
    /// not reach end of file within the drain wait (possibly cut). With `acceptFailure`, stdout is returned
    /// whatever the exit status (nil only in those other cases).
    /// A child still running after `timeout` seconds is terminated (SIGTERM; it is our own child).
    static func out(_ tool: String, _ args: [String], cwd: URL? = nil, timeout: TimeInterval = 30,
                    env extra: [String: String] = [:], acceptFailure: Bool = false,
                    scrubGit: Bool = false) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        p.environment = environment(inherited: ProcessInfo.processInfo.environment, extra: extra, scrubGit: scrubGit)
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
        // The child is gone; drain what is left. A grandchild holding the pipe open must not hang us, and
        // without end of file the output may be cut (even at a line boundary): fail rather than return it.
        let drained = sink.eof.wait(timeout: .now() + 2) == .success
        o.fileHandleForReading.readabilityHandler = nil
        guard drained else { return nil }
        return (acceptFailure || p.terminationStatus == 0) ? String(decoding: sink.snapshot, as: UTF8.self) : nil
    }

    /// The user's own config location (not repo-controlled; dropping it would change e.g. `core.excludesFile`).
    private static let userConfigLocation: Set<String> = ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM"]

    /// The child's environment. With `scrubGit`, every inherited `GIT_*` variable except the user's own config location is dropped first (ccsd may
    /// run from a shell or a git hook with `GIT_DIR`, `GIT_CONFIG*`, `GIT_INDEX_FILE` ... set), then ours apply.
    static func environment(inherited: [String: String], extra: [String: String], scrubGit: Bool) -> [String: String] {
        var env = scrubGit ? inherited.filter { !$0.key.hasPrefix("GIT_") || userConfigLocation.contains($0.key) } : inherited
        env["GIT_OPTIONAL_LOCKS"] = "0" // read-only: never take index.lock
        env["LC_ALL"] = "C"
        env.merge(extra) { _, new in new }
        return env
    }

    /// `git` with the safety overrides, a scrubbed environment and our `env`.
    static func gitOut(_ args: [String], env: [String: String] = gitEnv, acceptFailure: Bool = false) -> String? {
        out("/usr/bin/git", gitSafety + args, env: env, acceptFailure: acceptFailure, scrubGit: true)
    }

    /// A git write (removal only): `gitOut` plus `core.hooksPath=/dev/null`, so the inspected repo's hooks
    /// (e.g. `reference-transaction` on a ref delete) never run.
    static func gitWrite(_ args: [String]) -> String? {
        gitOut(["-c", "core.hooksPath=/dev/null"] + args)
    }

    /// Never let an inspected repo's config run a command (`core.fsmonitor` is executed by `git status`).
    static let gitSafety = ["-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false"]

    /// Environment for every git call. In a partial clone git would lazy-fetch a missing object over the
    /// network, running `core.sshCommand`, `remote.*.uploadpack` etc. from the inspected repo's config.
    static let gitEnv = ["GIT_NO_LAZY_FETCH": "1"]

    static func git(_ dir: URL, _ args: String...) -> String? {
        gitOut(["-C", dir.path] + args)
    }
}

public enum WorktreeInspector {
    static let secretish = try! NSRegularExpression(
        pattern: #"(^|/)\.env|secret|\.pem$|\.key$|credentials|id_rsa|id_ed25519"#, options: [.caseInsensitive])

    /// Folders holding other people's code or build output: dependencies, toolchain copies, test
    /// fixtures. Their test keys, `secret*.go` sources and `user-secret.svg` icons are not the
    /// worktree's own secrets.
    static let vendoredDirs: Set<Substring> = ["node_modules", "vendor", "testdata", "goroot", ".build", "dist"]

    /// `.env`, or `.env` followed by a separator (`.env.local`, `.env-prod`, `.env_test`); not `.envrc`.
    static func isEnvFile(_ name: String) -> Bool {
        let n = name.lowercased()
        guard n.hasPrefix(".env") else { return false }
        let rest = n.dropFirst(4)
        return rest.isEmpty || [".", "-", "_"].contains(rest.first!)
    }

    /// Whether an ignored file (path relative to the worktree) may hold a secret. Outside vendored trees
    /// any part of the path counts (`secrets/prod.yml`); inside one only an `.env` file does (see
    /// `isEnvFile`), since a real environment file can still sit in a package folder. Errs safe: a match
    /// only blocks removal.
    static func isSecretLike(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.dropLast().contains(where: vendoredDirs.contains) {
            return parts.last.map { isEnvFile(String($0)) } == true
        }
        return secretish.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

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

    /// `liveUnknown`: the live sessions could not be read, so any worktree may be in use.
    public static func inspect(_ dir: URL, liveCwds: [String], liveUnknown: Bool = false, now: Double,
                               sessionCwds: [String] = [], membership: WorktreeMembership = .unchecked,
                               activeWindow: Double? = nil, measure: Bool = true) -> WorktreeReport {
        let path = dir.standardizedFileURL.path
        let repo = path.components(separatedBy: "/.claude/worktrees/").first ?? path
        var gitError = false, hasSubmodules = false
        var env = Run.gitEnv
        func g(_ args: [String]) -> String? {
            let r = Run.gitOut(["-C", path] + args, env: env)
            if r == nil { gitError = true }
            return r
        }
        func g(_ args: String...) -> String? { g(args) }
        // Dirt is counted with plumbing that never runs a clean/smudge/process filter, and never `git status`:
        // status descends into embedded repos (gitlinks) and runs filters on stat-dirty files. As a second
        // layer, every driver's clean/process is blanked and `required=false` forced through GIT_CONFIG_*
        // env (`-c` splits at the first `=`, so a driver name containing `=` escapes it) on ALL calls: git's
        // racy-index check can hash content through filters. Reading config executes nothing. Fail closed:
        // if the driver list cannot be read, count nothing.
        var dirtyPaths = Set<String>()
        var ignoredCount = 0
        // Paths whose work-tree content differs from the given index sha, hashed without filters. Paths go as
        // arguments after `--` (`--stdin-paths` C-unquotes a path starting with `"` and strips a trailing CR),
        // in batches. A path with U+FFFD is a non-UTF-8 name that cannot be addressed: counted dirty unhashed.
        func hashMismatches(_ items: [(path: String, sha: String)]) -> [String] {
            var dirty: [String] = []
            var addressable: [(path: String, sha: String)] = []
            for it in items { if it.path.contains("\u{FFFD}") { dirty.append(it.path) } else { addressable.append(it) } }
            var start = 0
            while start < addressable.count {
                let batch = Array(addressable[start..<min(start + 200, addressable.count)])
                start += 200
                guard let h = Run.gitOut(["-C", path, "hash-object", "--no-filters", "--"] + batch.map(\.path), env: env) else {
                    gitError = true; continue
                }
                let shas = h.split(separator: "\n").map(String.init)
                guard shas.count == batch.count else { gitError = true; continue }
                for (n, v) in batch.enumerated() where shas[n] != v.sha { dirty.append(v.path) }
            }
            return dirty
        }
        func gz(_ args: [String]) -> [String]? {
            guard let o = Run.gitOut(["-C", path] + args, env: env) else { gitError = true; return nil }
            return o.split(separator: "\0").map(String.init)
        }
        if let cfg = Run.gitOut(["-C", path, "config", "--null", "--list"], env: Run.gitEnv) {
            let names = filterDriverNames(fromNullConfig: cfg)
            env = filterEnv(names: names).merging(Run.gitEnv) { a, _ in a }
            // Output is decoded lossily: a driver name with an invalid byte becomes U+FFFD and the blanking
            // above would target a different name. Fail closed: nothing that hashes work-tree content runs
            // (diff-files, hash-object); calls that only read the index/refs/directory listings still do.
            let canHash = !names.contains { $0.contains("\u{FFFD}") }
            // Effective booleans as git reads them (`yes`/`on`/`1`/bare key are true; the last value across
            // scopes wins). Exit 1 when neither is set; a failure means not sparse and fileMode on (both err dirty).
            let (sparse, fileMode) = coreBools(fromGetRegexp: Run.gitOut(
                ["-C", path, "config", "--type=bool", "--get-regexp", #"^core\.(sparsecheckout|filemode)$"#],
                env: Run.gitEnv, acceptFailure: true) ?? "")
            if !canHash { gitError = true }
            // 1. A gitlink (mode 160000) is an embedded repo: we never run git inside it (diff-files passes
            // --ignore-submodules=all; diff-index --cached compares index and HEAD only), and such a
            // worktree is never reported as safe.
            // `ls-files -v -s`: `<tag> <mode> <sha> <stage>\t<path>`; tag `H` is a plain entry, `S` has the
            // skip-worktree bit, a lowercase tag the assume-unchanged bit. `diff-files` skips both kinds, so
            // their content is compared here: hashed without filters against the index sha.
            if canHash, let entries = gz(["ls-files", "-v", "-s", "-z"]) {
                var hidden: [(path: String, sha: String)] = []
                for e in entries {
                    guard let tab = e.firstIndex(of: "\t") else { gitError = true; continue }
                    let hdr = e[..<tab].split(separator: " ").map(String.init), file = String(e[e.index(after: tab)...])
                    guard hdr.count >= 4 else { gitError = true; continue }
                    if hdr[1] == "160000" { hasSubmodules = true; continue }
                    // Both bits print as `s`.
                    let skipWorktree = hdr[0] == "S" || hdr[0] == "s"
                    let assumeUnchanged = hdr[0] != "H" && hdr[0] == hdr[0].lowercased()
                    guard skipWorktree || assumeUnchanged else { continue }
                    var st = stat()
                    let full = dir.appendingPathComponent(file, isDirectory: false).path
                    let (onDisk, err) = full.withCString { c -> (Bool, Int32) in
                        let rc = lstat(c, &st)
                        return (rc == 0, errno) // read at once, before anything else can touch errno
                    }
                    let absent = !onDisk && (err == ENOENT || err == ENOTDIR)
                    if absent {
                        // Only sparse checkout leaves skip-worktree files out on purpose; otherwise a missing
                        // hidden file is a deletion.
                        if !(skipWorktree && sparse) || file.contains("\u{FFFD}") { dirtyPaths.insert(file) }
                    } else if !onDisk {
                        dirtyPaths.insert(file) // cannot look (EACCES, EIO, ...): count it, never clean
                    } else if (st.st_mode & S_IFMT) == S_IFREG,
                              hdr[1] == "100644" || hdr[1] == "100755",
                              !fileMode || hdr[1] == ((st.st_mode & S_IXUSR) != 0 ? "100755" : "100644") {
                        hidden.append((file, hdr[2]))
                    } else {
                        dirtyPaths.insert(file) // symlink, directory or an exec-bit change: not comparable by hashing
                    }
                }
                for v in hashMismatches(hidden) { dirtyPaths.insert(v) }
            } else if !canHash {
                // A gitlink is still detected from the index, which hashes nothing.
                if let staged = gz(["ls-files", "--stage", "-z"]), staged.contains(where: { $0.hasPrefix("160000 ") }) { hasSubmodules = true }
            }
            // 2. Stat-dirty tracked paths (index not refreshed); verify content of plain M entries by hashing
            // the file without filters and comparing with the index sha.
            if canHash, let tokens = gz(["diff-files", "-z", "--ignore-submodules=all"]) {
                var toVerify: [(path: String, sha: String)] = []
                var i = 0
                while i + 1 < tokens.count {
                    let hdr = tokens[i].dropFirst().split(separator: " ").map(String.init), file = tokens[i + 1]
                    i += 2
                    guard hdr.count >= 5 else { gitError = true; continue }
                    let plain = hdr[0] == hdr[1] && (hdr[0] == "100644" || hdr[0] == "100755")
                    if hdr[4] == "M", plain { toVerify.append((file, hdr[2])) } else { dirtyPaths.insert(file) }
                }
                for v in hashMismatches(toVerify) { dirtyPaths.insert(v) }
            }
            // 3. Staged paths (fails on an unborn HEAD: gitError). 4. Untracked. 5. Ignored.
            // --ignore-submodules=none (overrides submodule.<name>.ignore / diff.ignoreSubmodules config): `diff-index
            // --cached` compares the index with HEAD only and never enters an embedded repo, so it is safe, and
            // it is the only call that shows a staged gitlink removal.
            for p in gz(["diff-index", "--cached", "-z", "--name-only", "--ignore-submodules=none", "HEAD"]) ?? [] { dirtyPaths.insert(p) }
            for p in gz(["ls-files", "--others", "--exclude-standard", "--directory", "--no-empty-directory", "-z"]) ?? [] { dirtyPaths.insert(p) }
            ignoredCount = gz(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"])?.count ?? 0
        } else { gitError = true }
        // `symbolic-ref -q HEAD` gives the full ref (`rev-parse --abbrev-ref` prints `heads/foo` when a tag
        // `foo` exists). It exits 1 with no output on a detached HEAD, which is not an error; the exit status
        // is not visible through `acceptFailure`, so empty output is read as detached (a real repo failure
        // shows up in the other calls, which do set gitError).
        let fullRef = Run.gitOut(["-C", path, "symbolic-ref", "-q", "HEAD"], env: env, acceptFailure: true)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if fullRef == nil { gitError = true }
        let branch: String? = (fullRef?.hasPrefix("refs/heads/") ?? false) ? String(fullRef!.dropFirst("refs/heads/".count)) : nil
        // `rev-parse @{u}` exits non-zero both for "no upstream" and for a failure, so ask for-each-ref:
        // it succeeds with empty output when there is no upstream (and a failure sets gitError).
        // Detached HEAD has none. A configured upstream whose ref is gone is still reported (ahead is
        // then unknown, which blocks).
        var upstream: String?, upstreamRef: String?
        if let fullRef, branch != nil {
            let u = g("for-each-ref", "--format=%(upstream:short)%00%(upstream)", fullRef)?
                .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\0", omittingEmptySubsequences: false)
            if let u, u.count == 2, !u[0].isEmpty { upstream = String(u[0]); upstreamRef = String(u[1]) }
        }
        var ahead: Int?
        // An upstream deleted on the remote leaves its ref missing: ahead stays unknown (blocks as
        // unpushed) without being a git failure. for-each-ref on the ref exits 0 either way.
        // for-each-ref also lists `<ref>/x`: only a line equal to the ref itself means it exists.
        if let upstreamRef, let found = g("for-each-ref", "--format=%(refname)", upstreamRef),
           found.split(separator: "\n").contains(where: { $0 == upstreamRef }) {
            ahead = g("rev-list", "--count", "@{u}..HEAD").flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let containing = g("for-each-ref", "--contains", "HEAD", "--format=%(refname)", "refs/heads", "refs/remotes")?
            .split(separator: "\n").filter { !$0.hasSuffix("/HEAD") } ?? []
        // Every ignored file, not just top-level entries: `--ignored=matching` shows a wholly
        // ignored directory as `config/` and would hide `config/.env`. No directory is skipped:
        // a false positive only asks for a human look, a miss loses a secret (see `isSecretLike`).
        let allIgnored = (g("ls-files", "--others", "--ignored", "--exclude-standard", "-z") ?? "")
            .split(separator: "\0").map(String.init)
        let secrets = allIgnored.filter(isSecretLike).sorted()
        let realPath = resolved(path)
        let live = liveCwds.contains { c in
            let rc = resolved(c)
            return rc == realPath || rc.hasPrefix(realPath + "/")
        }
        let inUse = !live && sessionCwds.contains { c in
            let rc = resolved(c)
            return rc == realPath || rc.hasPrefix(realPath + "/")
        }
        var locked = false, notMember = false
        switch membership {
        case .unchecked: break
        case .failed: notMember = true
        case .entries(let es):
            if let e = es.first(where: { resolved($0.path) == realPath }) { locked = e.locked } else { notMember = true }
        }
        var recent = false
        if let window = activeWindow {
            if let admin = WorktreeList.adminDir(worktree: path) {
                var newest: Double?
                for f in ["index", "HEAD", "logs/HEAD"] {
                    var st = stat()
                    if lstat((admin as NSString).appendingPathComponent(f), &st) == 0 {
                        newest = max(newest ?? 0, Double(st.st_mtimespec.tv_sec))
                    }
                }
                // No admin file readable: fail closed.
                recent = newest.map { now - $0 < window } ?? true
            } else {
                recent = true
            }
        }
        let facts = WorktreeFacts(dirtyCount: dirtyPaths.count, headOnBranch: !containing.isEmpty, upstream: upstream,
                                  ahead: ahead, secretLikeIgnored: secrets, liveSession: live, gitError: gitError,
                                  hasSubmodules: hasSubmodules, liveSessionsUnknown: liveUnknown,
                                  inUseBySession: inUse, recentlyActive: recent, locked: locked, notAWorktree: notMember)
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? now
        return WorktreeReport(path: path, repo: repo, branch: branch, headOnBranch: facts.headOnBranch,
                              dirtyCount: dirtyPaths.count, upstream: upstream, ahead: ahead,
                              ignoredCount: ignoredCount, secretLikeIgnored: secrets,
                              sizeBytes: measure ? diskUsage(path) : nil, ageDays: max(0, Int((now - mtime) / 86400)),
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

    /// `core.sparsecheckout` / `core.filemode` from `config --type=bool --get-regexp` output. Each
    /// defaults to the value that counts more as dirt: not sparse, fileMode on. Output that does not end
    /// in a newline was cut: its last line may have been a later scope's override, so both fall back to
    /// those defaults.
    static func coreBools(fromGetRegexp out: String) -> (sparse: Bool, fileMode: Bool) {
        if !out.isEmpty, !out.hasSuffix("\n") { return (false, true) }
        var sparse = false, fileMode = true
        for line in out.split(separator: "\n") {
            let kv = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            if kv[0] == "core.sparsecheckout" { sparse = kv[1] == "true" }
            if kv[0] == "core.filemode" { fileMode = kv[1] != "false" }
        }
        return (sparse, fileMode)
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
            guard dot >= start else { continue }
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

    static func diskUsage(_ path: String) -> Int64? {
        guard let o = Run.out("/usr/bin/du", ["-sk", path], timeout: 300, acceptFailure: true),
              let kb = Int64(o.split(whereSeparator: { $0 == "\t" || $0 == " " }).first ?? "") else { return nil }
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
            if let c = CwdSet.cwd(in: line) { found = c; return false }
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

/// One transcript of a folder, with the cwd it records.
public struct FolderSession: Sendable, Equatable {
    public var id: String
    public var path: String
    public var cwd: String?
    public var cwdState: CwdState
    /// The `.jsonl` and its `<id>/` folder (subagents, title).
    public var bytes: Int64
    public var lastModified: Double?

    public init(id: String, path: String, cwd: String?, cwdState: CwdState, bytes: Int64, lastModified: Double?) {
        self.id = id; self.path = path; self.cwd = cwd; self.cwdState = cwdState
        self.bytes = bytes; self.lastModified = lastModified
    }
}

/// Every transcript folder, for the Projects view (the report's `transcriptFolders` stays gone/undetermined only).
public struct FolderInventory: Sendable, Equatable {
    public var name: String
    public var path: String
    public var sessions: [FolderSession]
    /// Holds Claude Code's per-project `memory/` folder: never removed as a whole.
    public var hasMemory: Bool
    public var sizeBytes: Int64

    public init(name: String, path: String, sessions: [FolderSession], hasMemory: Bool, sizeBytes: Int64) {
        self.name = name; self.path = path; self.sessions = sessions; self.hasMemory = hasMemory; self.sizeBytes = sizeBytes
    }

    /// Every transcript's cwd is known and gone, there is at least one, and no `memory/`.
    public var removableWhole: Bool {
        !sessions.isEmpty && !hasMemory && sessions.allSatisfy { $0.cwd != nil && $0.cwdState == .gone }
    }
}

extension TranscriptFolders {
    /// `knownCwds`: transcript path → cwd already read by this scan (a session id may have files in two folders).
    public static func inventory(projectsRoot: URL, knownCwds: [String: String]) -> [FolderInventory] {
        let known = Dictionary(knownCwds.map { (URL(fileURLWithPath: $0.key).standardizedFileURL.path, $0.value) },
                               uniquingKeysWith: { a, _ in a })
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: projectsRoot.path)) ?? []).sorted()
        return names.compactMap { name in
            let dir = projectsRoot.appendingPathComponent(name)
            var st = stat()
            guard lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
            return folder(at: dir, knownCwds: known)
        }
    }

    /// One transcript folder, each transcript's cwd from `knownCwds` (standardized path → cwd) or its first
    /// lines. Also used by the removal step to check a gone folder again, with `neverOpenLinks`: a linked
    /// `.jsonl` is then not opened (its cwd stays unknown, so the folder is not removable whole).
    public static func folder(at dir: URL, knownCwds known: [String: String] = [:], neverOpenLinks: Bool = false) -> FolderInventory {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileAllocatedSizeKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        let sessions = files.map { f -> FolderSession in
            let id = f.deletingPathExtension().lastPathComponent
            let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileAllocatedSizeKey])
            var lst = stat()
            let isLink = neverOpenLinks && (lstat(f.path, &lst) != 0 || (lst.st_mode & S_IFMT) != S_IFREG)
            let cwd = isLink ? nil : (known[f.standardizedFileURL.path] ?? firstCwd(f))
            let sub = dir.appendingPathComponent(id)
            return FolderSession(id: id, path: f.path, cwd: cwd, cwdState: cwd.map(cwdState) ?? .undetermined,
                                 bytes: Int64(v?.fileAllocatedSize ?? 0) + treeSize(sub),
                                 lastModified: v?.contentModificationDate?.timeIntervalSince1970)
        }
        var isDir: ObjCBool = false
        let memory = fm.fileExists(atPath: dir.appendingPathComponent("memory").path, isDirectory: &isDir) && isDir.boolValue
        return FolderInventory(name: dir.lastPathComponent, path: dir.path, sessions: sessions, hasMemory: memory, sizeBytes: treeSize(dir))
    }
}
