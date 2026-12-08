import Foundation

/// One thing the user ticked. Paths come from the scan's listings, never from transcript text.
public enum RemovalItem: Sendable, Hashable {
    /// A safe worktree under `<repo>/.claude/worktrees/`.
    case worktree(path: String, repo: String)
    /// A merged local branch, pinned to the tip the preview showed. `afterWorktree`: the worktree it is checked
    /// out in; the branch step runs only when that worktree was removed earlier in the same batch.
    case branch(repo: String, name: String, tip: String, afterWorktree: String?)
    /// A session's main transcript files (two when its id is in two folders); each one's `<id>/` folder goes too.
    case transcript(sessionId: String, paths: [String])
    /// A transcript folder in which every session's cwd is known and gone.
    case goneFolder(path: String)
    case leftover(kind: SessionLeftover.Kind, sessionId: String, path: String)
}

public enum RemovalOutcome: Sendable, Equatable {
    /// Every part is in the Trash (or went there with an earlier item of the same batch).
    case removed
    /// Checked again and left alone: nothing of it was touched.
    case skipped(String)
    /// Some parts done; the text says what is left.
    case partial(String)
}

public struct TrashedPath: Sendable, Equatable {
    public var original: String
    /// Where the system put it; nil when it did not say.
    public var inTrash: String?
    public init(original: String, inTrash: String?) { self.original = original; self.inTrash = inTrash }
}

public struct RemovalResult: Sendable, Equatable {
    public var item: RemovalItem
    public var outcome: RemovalOutcome
    public var trashed: [TrashedPath]
    public init(item: RemovalItem, outcome: RemovalOutcome, trashed: [TrashedPath] = []) {
        self.item = item; self.outcome = outcome; self.trashed = trashed
    }
}

/// The root each kind must lie under.
public struct RemovalRoots: Sendable {
    public var projects: String
    public var fileHistory: String
    public var sessionEnv: String
    public var tmpRoot: String
    public init(claudeDir: URL, tmpRoot: URL = SessionFiles.defaultTmpRoot) {
        projects = claudeDir.appendingPathComponent("projects").path
        fileHistory = claudeDir.appendingPathComponent("file-history").path
        sessionEnv = claudeDir.appendingPathComponent("session-env").path
        self.tmpRoot = tmpRoot.path
    }
}

/// Who is live at the moment a step runs.
public struct RecheckContext: Sendable {
    public var live: LiveState
    public var liveCwds: [String]
    /// Every cwd the live sessions' transcripts record (main and subagents).
    public var sessionCwds: [String]
    public init(live: LiveState, liveCwds: [String], sessionCwds: [String]) {
        self.live = live; self.liveCwds = liveCwds; self.sessionCwds = sessionCwds
    }

    /// From a fresh live-only scan, which re-reads `~/.claude/sessions` and `kill(pid, 0)`.
    public init(report: Report) {
        self.init(live: LiveState(sessionIds: Set(report.live.map(\.sessionId)), unknown: report.stats.sessionsDirError != nil),
                  liveCwds: report.live.compactMap(\.cwd), sessionCwds: report.live.flatMap { $0.cwds ?? [] })
    }
}

public enum RemovalGuard {
    public enum Kind: Sendable { case directory, regularFile }

    /// nil when `path` may be removed: the root is a real directory (not a link), the item exists, is not a
    /// link and has the expected type, and its parent, resolved, lies inside the resolved root (`direct`: is
    /// the root). Otherwise why not.
    public static func refusal(_ path: String, root: String, kind: Kind, direct: Bool = false) -> String? {
        guard SessionFiles.isDirectory(root) else { return "its root \(root) is missing or a link" }
        // `lstat("x/")` follows a link named x: a path must name the item itself.
        guard !path.hasSuffix("/"), !path.isEmpty else { return "is not a plain path" }
        // `.` and `..` name another item than the one the listing gave.
        guard !path.split(separator: "/", omittingEmptySubsequences: true).contains(where: { $0 == "." || $0 == ".." }) else {
            return "is not a plain path"
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return "no longer there" }
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK { return "is a symbolic link" }
        guard type == (kind == .directory ? S_IFDIR : S_IFREG) else { return kind == .directory ? "is not a folder" : "is not a file" }
        guard SessionFiles.isInside(path, root: root) else { return "is outside \(root)" }
        if direct, WorktreeInspector.resolved((path as NSString).deletingLastPathComponent) != WorktreeInspector.resolved(root) {
            return "is not directly in \(root)"
        }
        return nil
    }

    /// Nothing is at `path`, not even a dangling link.
    public static func isAbsent(_ path: String) -> Bool {
        var st = stat()
        let (rc, err) = path.withCString { c -> (Int32, Int32) in
            let r = lstat(c, &st)
            return (r, errno) // read at once
        }
        return rc != 0 && (err == ENOENT || err == ENOTDIR)
    }
}

public enum Trash {
    /// Moves to the user's Trash; throws on a volume without one (then nothing is deleted).
    public static let system: @Sendable (URL) throws -> URL? = { u in
        var out: NSURL?
        try FileManager.default.trashItem(at: u, resultingItemURL: &out)
        return out as URL?
    }
}
