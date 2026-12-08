import Foundation

public struct BranchInfo: Sendable, Equatable {
    public var name: String
    public var tip: String
    /// Full upstream ref (`refs/remotes/origin/x`), when configured.
    public var upstream: String?
    public var upstreamExists: Bool
    /// The tip is in the default branch.
    public var merged: Bool
    /// Its reflog holds only the creation entry: never moved since it was made.
    public var noOwnCommits: Bool
    /// Commits not in the default branch (nil when merged or unknown).
    public var notInDefault: Int?
    /// Worktree path (main checkout included) that has it checked out.
    public var checkedOutAt: String?
    /// The local branch of the same short name as the default (e.g. `main`).
    public var isDefaultLocal: Bool
    public var lastCommitAt: Double?
    /// A symbolic ref (`alias -> main`): deleting it by sha would delete its target.
    public var isSymref: Bool

    public init(name: String, tip: String, upstream: String?, upstreamExists: Bool, merged: Bool, noOwnCommits: Bool,
                notInDefault: Int?, checkedOutAt: String?, isDefaultLocal: Bool, lastCommitAt: Double?, isSymref: Bool = false) {
        self.name = name; self.tip = tip; self.upstream = upstream; self.upstreamExists = upstreamExists
        self.merged = merged; self.noOwnCommits = noOwnCommits; self.notInDefault = notInDefault
        self.checkedOutAt = checkedOutAt; self.isDefaultLocal = isDefaultLocal; self.lastCommitAt = lastCommitAt
        self.isSymref = isSymref
    }

    /// Merged, has moved since it was made, not the default's local counterpart, not checked out.
    public var selectable: Bool { merged && !noOwnCommits && !isDefaultLocal && checkedOutAt == nil && !isSymref }
}

public enum BranchInspector {
    /// `refs/remotes/origin/HEAD`'s target, else local `main`, else local `master`, else nil.
    public static func defaultRef(repo: String) -> String? {
        if let t = Run.gitOut(["-C", repo, "symbolic-ref", "-q", "refs/remotes/origin/HEAD"], acceptFailure: true)?
            .trimmingCharacters(in: .whitespacesAndNewlines), t.hasPrefix("refs/") { return t }
        let heads = Set((Run.gitOut(["-C", repo, "for-each-ref", "--format=%(refname)", "refs/heads/main", "refs/heads/master"]) ?? "")
            .split(separator: "\n").map(String.init))
        return ["refs/heads/main", "refs/heads/master"].first(where: heads.contains)
    }

    /// `refs/heads/<name>` or `refs/remotes/<remote>/<name>` → `<name>` (which may contain '/').
    public static func shortName(ofRef d: String) -> String {
        let parts = d.split(separator: "/", omittingEmptySubsequences: false)
        return parts.dropFirst(d.hasPrefix("refs/remotes/") ? 3 : 2).joined(separator: "/")
    }

    /// nil when git fails.
    public static func list(repo: String, worktrees: [WorktreeEntry]) -> [BranchInfo]? {
        guard let out = Run.gitOut(["-C", repo, "for-each-ref",
                                    "--format=%(refname)%00%(objectname)%00%(upstream)%00%(committerdate:unix)%00%(symref)", "refs/heads"])
        else { return nil }
        let def = defaultRef(repo: repo)
        // refs/heads/<name> or refs/remotes/<remote>/<name>; <name> may contain '/'.
        let defShort = def.map(shortName(ofRef:))
        let remotes = Set((Run.gitOut(["-C", repo, "for-each-ref", "--format=%(refname)", "refs/remotes"]) ?? "")
            .split(separator: "\n").map(String.init))
        let merged: Set<String> = def.map { d in
            Set((Run.gitOut(["-C", repo, "for-each-ref", "--merged", d, "--format=%(refname)", "refs/heads"]) ?? "")
                .split(separator: "\n").map(String.init))
        } ?? []
        var checkedOut: [String: String] = [:]
        for w in worktrees { if let b = w.branch { checkedOut[b] = w.path } }
        return out.split(separator: "\n").compactMap { line -> BranchInfo? in
            let f = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 5, f[0].hasPrefix("refs/heads/") else { return nil }
            let ref = f[0], name = String(ref.dropFirst("refs/heads/".count))
            let isMerged = merged.contains(ref)
            var noOwn = false
            var notIn: Int?
            if isMerged {
                let log = Run.gitOut(["-C", repo, "reflog", "show", "--format=%gs", ref], acceptFailure: true) ?? ""
                let entries = log.split(separator: "\n")
                noOwn = entries.count == 1 && entries[0].hasPrefix("branch: Created from")
            } else if let d = def {
                notIn = Run.gitOut(["-C", repo, "rev-list", "--count", "\(d)..\(ref)"])
                    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            return BranchInfo(name: name, tip: f[1], upstream: f[2].isEmpty ? nil : f[2],
                              upstreamExists: !f[2].isEmpty && remotes.contains(f[2]), merged: isMerged,
                              noOwnCommits: noOwn, notInDefault: notIn, checkedOutAt: checkedOut[ref],
                              isDefaultLocal: name == defShort, lastCommitAt: Double(f[3]), isSymref: !f[4].isEmpty)
        }
    }
}
