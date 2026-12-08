import Foundation

/// One entry of `git worktree list --porcelain -z`.
public struct WorktreeEntry: Equatable, Sendable {
    public var path: String
    public var head: String?
    /// Full ref (`refs/heads/x`); nil when detached or bare.
    public var branch: String?
    public var locked: Bool
    public var bare: Bool
}

/// Whether a worktree under `.claude/worktrees` is one of its repo's linked worktrees.
public enum WorktreeMembership: Sendable {
    /// Not checked (tests, old callers): no `not_a_worktree` / `locked` blocker.
    case unchecked
    /// `git worktree list` failed: fail closed (`not_a_worktree`).
    case failed
    case entries([WorktreeEntry])
}

public enum WorktreeList {
    /// Records are NUL-terminated lines; an empty line ends a worktree.
    public static func parse(_ z: String) -> [WorktreeEntry] {
        var out: [WorktreeEntry] = []
        var cur: WorktreeEntry?
        for line in z.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) {
            if line.isEmpty {
                if let c = cur { out.append(c) }
                cur = nil
                continue
            }
            if line.hasPrefix("worktree ") {
                if let c = cur { out.append(c) }
                cur = WorktreeEntry(path: String(line.dropFirst(9)), head: nil, branch: nil, locked: false, bare: false)
            } else if line.hasPrefix("HEAD ") {
                cur?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                cur?.branch = String(line.dropFirst(7))
            } else if line == "locked" || line.hasPrefix("locked ") {
                cur?.locked = true
            } else if line == "bare" {
                cur?.bare = true
            }
        }
        if let c = cur { out.append(c) }
        return out
    }

    /// nil when git fails.
    public static func list(repo: String) -> [WorktreeEntry]? {
        Run.gitOut(["-C", repo, "worktree", "list", "--porcelain", "-z"]).map(parse)
    }

    /// The admin dir named by the worktree's `.git` file (`gitdir: <path>`), relative paths resolved
    /// against the worktree folder. nil when `.git` is missing, not a regular file, or has no such line.
    public static func adminDir(worktree: String) -> String? {
        let gitFile = (worktree as NSString).appendingPathComponent(".git")
        var st = stat()
        guard lstat(gitFile, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              let text = try? String(contentsOfFile: gitFile, encoding: .utf8) else { return nil }
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("gitdir: ") }) else { return nil }
        let p = String(line.dropFirst("gitdir: ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let abs = p.hasPrefix("/") ? p : (worktree as NSString).appendingPathComponent(p)
        return URL(fileURLWithPath: abs).standardizedFileURL.path
    }
}
