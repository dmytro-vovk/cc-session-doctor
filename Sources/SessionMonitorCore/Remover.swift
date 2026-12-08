import Foundation

/// Runs removal steps one at a time. Each item is checked again right before its step with the listing's rules;
/// a changed item is skipped and nothing of it is touched. Files only go to the Trash (`trash`); nothing is
/// deleted outright.
public struct Remover {
    public var roots: RemovalRoots
    /// Called before every item: who is live now.
    public var recheck: () -> RecheckContext
    public var trash: (URL) throws -> URL?
    /// Clock for the worktree's `recently_active` check.
    public var now: () -> Double = { Date().timeIntervalSince1970 }

    public init(roots: RemovalRoots, recheck: @escaping () -> RecheckContext,
                trash: @escaping (URL) throws -> URL? = Trash.system) {
        self.roots = roots; self.recheck = recheck; self.trash = trash
    }

    /// Worktrees, then branches (a worktree's own branch after it), gone folders, transcripts (a transcript
    /// inside a gone folder is then already in the Trash), leftovers. Duplicates dropped.
    public static func ordered(_ items: [RemovalItem]) -> [RemovalItem] {
        func rank(_ i: RemovalItem) -> Int {
            switch i {
            case .worktree: 0
            case .branch: 1
            case .goneFolder: 2
            case .transcript: 3
            case .leftover: 4
            }
        }
        var seen = Set<RemovalItem>()
        return items.filter { seen.insert($0).inserted }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// `progress(done, total)` before each item.
    public func run(_ items: [RemovalItem], progress: (Int, Int) -> Void = { _, _ in }) -> [RemovalResult] {
        var batch = Batch()
        let list = Self.ordered(items)
        var out: [RemovalResult] = []
        for (n, item) in list.enumerated() {
            progress(n, list.count)
            let ctx = recheck()
            switch item {
            case let .worktree(path, repo): out.append(worktree(path, repo: repo, ctx, &batch))
            case let .branch(repo, name, tip, after): out.append(branch(repo: repo, name: name, tip: tip, after: after, &batch))
            case let .transcript(id, paths): out.append(transcript(id, paths, ctx, &batch))
            case let .goneFolder(path): out.append(goneFolder(path, ctx, &batch))
            case let .leftover(kind, id, path): out.append(leftover(kind, id, path, ctx, &batch))
            }
        }
        progress(list.count, list.count)
        return out
    }

    /// What earlier steps of this batch did.
    struct Batch {
        /// Resolved original paths now in the Trash (resolved before the move, so a listing that gave
        /// `/var/...` and one that gave `/private/var/...` still match).
        var trashed: [String] = []
        /// Resolved paths of worktrees removed (folder and git record).
        var removedWorktrees: Set<String> = []
        /// The path went to the Trash with an earlier item (itself or a folder holding it).
        func covers(_ p: String) -> Bool {
            let s = WorktreeInspector.resolved(p) // gone now: resolves its deepest existing ancestor, then appends the rest
            return trashed.contains { s == $0 || s.hasPrefix($0 + "/") }
        }
    }

    /// One path to move, with the guard it must pass again right before the move.
    struct Part {
        var path: String
        var root: String
        var kind: RemovalGuard.Kind
        var direct = false
        /// Real folders above the path (each with its root, direct children), re-checked before every move: an
        /// earlier move may have given someone time to swap one for a link.
        var ancestors: [(path: String, root: String)] = []
    }

    func inUse(_ id: String, _ ctx: RecheckContext) -> String? {
        if ctx.live.unknown { return "live sessions could not be read" }
        return ctx.live.sessionIds.contains(id) ? "is in use" : nil
    }

    /// Moves parts to the Trash in order, each re-checked by `RemovalGuard` immediately before its move (the
    /// item's own checks may have taken seconds); stops at the first refusal or failure.
    func moveAll(_ parts: [Part], _ item: RemovalItem, _ batch: inout Batch) -> RemovalResult {
        var out: [TrashedPath] = []
        for part in parts {
            let name = (part.path as NSString).lastPathComponent
            var why: String?
            if let bad = part.ancestors.compactMap({ a in RemovalGuard.refusal(a.path, root: a.root, kind: .directory, direct: true).map { (a.path, $0) } }).first {
                why = "\(name): \((bad.0 as NSString).lastPathComponent) \(bad.1)"
            } else if let refusal = RemovalGuard.refusal(part.path, root: part.root, kind: part.kind, direct: part.direct) {
                why = "\(name) \(refusal)"
            } else {
                let resolved = WorktreeInspector.resolved(part.path)
                do {
                    let to = try trash(URL(fileURLWithPath: part.path))
                    batch.trashed.append(resolved)
                    out.append(TrashedPath(original: part.path, inTrash: to?.path))
                } catch {
                    why = "could not move \(name) to the Trash (\(error.localizedDescription)); nothing deleted"
                }
            }
            if let why {
                return RemovalResult(item: item, outcome: out.isEmpty ? .skipped(why) : .partial("moved \(out.count) of \(parts.count); " + why),
                                     trashed: out)
            }
        }
        return RemovalResult(item: item, outcome: .removed, trashed: out)
    }

    // MARK: steps

    func transcript(_ id: String, _ paths: [String], _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.transcript(sessionId: id, paths: paths)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        guard !paths.isEmpty else { return skip("has no transcript file") }
        if let why = inUse(id, ctx) { return skip(why) }
        var todo: [Part] = []
        for p in paths {
            guard (p as NSString).lastPathComponent == id + ".jsonl" else { return skip("\(p) is not \(id).jsonl") }
            let folder = (p as NSString).deletingPathExtension
            for (path, kind) in [(p, RemovalGuard.Kind.regularFile), (folder, .directory)] {
                if RemovalGuard.isAbsent(path) {
                    if batch.covers(path) || kind == .directory { continue } // trashed with its folder; or no `<id>/` folder
                    return skip("\((path as NSString).lastPathComponent) is no longer there")
                }
                if let why = RemovalGuard.refusal(path, root: roots.projects, kind: kind) {
                    return skip("\((path as NSString).lastPathComponent) \(why)")
                }
                todo.append(Part(path: path, root: roots.projects, kind: kind))
            }
        }
        return moveAll(todo, item, &batch)
    }

    func goneFolder(_ path: String, _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.goneFolder(path: path)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        if let why = RemovalGuard.refusal(path, root: roots.projects, kind: .directory, direct: true) { return skip(why) }
        // The per-file cwd check again (first lines only), and the memory rule.
        let f = TranscriptFolders.folder(at: URL(fileURLWithPath: path), neverOpenLinks: true)
        if f.hasMemory { return skip("holds a memory folder") }
        guard f.removableWhole else { return skip("not every session's folder is known and gone") }
        if ctx.live.unknown { return skip("live sessions could not be read") }
        if let s = f.sessions.first(where: { ctx.live.sessionIds.contains($0.id) }) { return skip("has session \(s.id.prefix(8)) in use") }
        return moveAll([Part(path: path, root: roots.projects, kind: .directory, direct: true)], item, &batch)
    }

    func leftover(_ kind: SessionLeftover.Kind, _ id: String, _ path: String, _ ctx: RecheckContext,
                  _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.leftover(kind: kind, sessionId: id, path: path)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        if let why = inUse(id, ctx) { return skip(why) }
        switch kind {
        case .fileHistory, .sessionEnv:
            guard (path as NSString).lastPathComponent == id else { return skip("is not session \(id.prefix(8))'s folder") }
            let root = kind == .fileHistory ? roots.fileHistory : roots.sessionEnv
            if let why = RemovalGuard.refusal(path, root: root, kind: .directory, direct: true) { return skip(why) }
            return moveAll([Part(path: path, root: root, kind: .directory, direct: true)], item, &batch)
        case .taskOutput:
            // `<tmpRoot>/<folder>/<session id>/tasks/`: its regular files only; links (to subagent transcripts) stay.
            let sessionDir = (path as NSString).deletingLastPathComponent
            guard (path as NSString).lastPathComponent == "tasks", (sessionDir as NSString).lastPathComponent == id
            else { return skip("is not session \(id.prefix(8))'s tasks folder") }
            // Exactly `<root>/<folder>/<id>/tasks`, the two levels above it real folders (a link there could
            // lead to another session's folder while the checks of `tasks` itself still pass).
            let folderDir = (sessionDir as NSString).deletingLastPathComponent
            guard WorktreeInspector.resolved((folderDir as NSString).deletingLastPathComponent) == WorktreeInspector.resolved(roots.tmpRoot),
                  !(folderDir as NSString).lastPathComponent.isEmpty
            else { return skip("is not directly in a folder of \(roots.tmpRoot)") }
            if let why = RemovalGuard.refusal(folderDir, root: roots.tmpRoot, kind: .directory, direct: true) { return skip("its folder \(why)") }
            if let why = RemovalGuard.refusal(sessionDir, root: folderDir, kind: .directory, direct: true) { return skip("its session folder \(why)") }
            if let why = RemovalGuard.refusal(path, root: sessionDir, kind: .directory, direct: true) { return skip(why) }
            let files = SessionFiles.children(path).map(\.1)
                .filter { RemovalGuard.refusal($0, root: roots.tmpRoot, kind: .regularFile) == nil }
            if files.isEmpty { return skip("nothing to move") }
            let above = [(folderDir, roots.tmpRoot), (sessionDir, folderDir), (path, sessionDir)]
            return moveAll(files.map { Part(path: $0, root: roots.tmpRoot, kind: .regularFile, ancestors: above) }, item, &batch)
        }
    }

    func worktree(_ path: String, repo: String, _ ctx: RecheckContext, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.worktree(path: path, repo: repo)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        let root = (repo as NSString).appendingPathComponent(".claude/worktrees")
        if let why = RemovalGuard.refusal(path, root: root, kind: .directory) { return skip(why) }
        // The listing's rules again: fresh membership and live state, admin-file activity; no size needed.
        guard let entries = WorktreeList.list(repo: repo) else { return skip("git worktree list failed") }
        let real = WorktreeInspector.resolved(path)
        guard let entry = entries.first(where: { WorktreeInspector.resolved($0.path) == real }) else {
            return skip("not a worktree of \(repo)")
        }
        // A worktree registered inside this one (an ignored `.claude/` of its own) was never inspected.
        if let nested = entries.first(where: { WorktreeInspector.resolved($0.path).hasPrefix(real + "/") }) {
            return skip("holds another worktree, \((nested.path as NSString).lastPathComponent)")
        }
        let r = WorktreeInspector.inspect(URL(fileURLWithPath: path), liveCwds: ctx.liveCwds, liveUnknown: ctx.live.unknown,
                                          now: now(), sessionCwds: ctx.sessionCwds, membership: .entries(entries),
                                          activeWindow: 1800, measure: false)
        guard r.safeToRemove else { return skip("no longer safe: " + r.blockers.joined(separator: ", ")) }
        let moved = moveAll([Part(path: path, root: root, kind: .directory)], item, &batch)
        guard moved.outcome == .removed else { return moved }
        // Only with nothing at the path (in either spelling): `git worktree remove` on a present folder would
        // delete it outright.
        guard RemovalGuard.isAbsent(path), RemovalGuard.isAbsent(entry.path) else {
            return RemovalResult(item: item, outcome: .partial("folder moved to the Trash, but something is at its path again; git still lists the worktree"),
                                 trashed: moved.trashed)
        }
        guard Run.gitWrite(["-C", repo, "worktree", "remove", entry.path]) != nil else {
            return RemovalResult(item: item, outcome: .partial("folder moved to the Trash; git still lists the worktree"), trashed: moved.trashed)
        }
        batch.removedWorktrees.insert(real)
        return moved
    }

    /// Task 4.
    func branch(repo: String, name: String, tip: String, after: String?, _ batch: inout Batch) -> RemovalResult {
        let item = RemovalItem.branch(repo: repo, name: name, tip: tip, afterWorktree: after)
        func skip(_ s: String) -> RemovalResult { RemovalResult(item: item, outcome: .skipped(s)) }
        if let w = after, !batch.removedWorktrees.contains(WorktreeInspector.resolved(w)) {
            return skip("its worktree \((w as NSString).lastPathComponent) was not removed")
        }
        // The listing's rules, read again now.
        guard let wts = WorktreeList.list(repo: repo), let all = BranchInspector.list(repo: repo, worktrees: wts) else {
            return skip("git could not list the branches")
        }
        guard let b = all.first(where: { $0.name == name }) else { return skip("no longer exists") }
        if b.isSymref { return skip("is a symbolic ref") }
        guard b.tip == tip else { return skip("moved since the preview") }
        if let at = b.checkedOutAt { return skip("checked out in \((at as NSString).lastPathComponent)") }
        guard b.selectable else {
            return skip(!b.merged ? "is no longer merged" : b.isDefaultLocal ? "is the default branch" : "has no own commits")
        }
        // The sha pins the tip: a branch that moved since the check is not deleted.
        // `--no-deref`: never follow a symbolic ref to another branch (refused above; belt and braces).
        guard Run.gitWrite(["-C", repo, "update-ref", "--no-deref", "-d", "refs/heads/" + name, tip]) != nil else {
            return skip("git refused to delete it")
        }
        if BranchConfig.hasSection(repo: repo, branch: name),
           Run.gitWrite(["-C", repo, "config", "--local", "--remove-section", "branch." + name]) == nil {
            return RemovalResult(item: item, outcome: .partial("branch deleted; its branch.\(name) settings stay in the repo config"))
        }
        return RemovalResult(item: item, outcome: .removed)
    }
}

enum BranchConfig {
    /// The repo's own config has a `branch.<name>` section: a key `branch.<name>.<variable>` (the name may
    /// contain dots, a variable never does).
    static func hasSection(repo: String, branch name: String) -> Bool {
        let out = Run.gitOut(["-C", repo, "config", "--local", "--null", "--list"]) ?? ""
        let prefix = "branch.\(name)."
        return out.split(separator: "\0").contains { e in
            let key = e.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return key.hasPrefix(prefix) && !key.dropFirst(prefix.count).contains(".")
        }
    }
}
