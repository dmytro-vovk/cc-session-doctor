import Foundation

/// What a finished removal batch took away, so listings made before it can drop those rows at once instead of
/// offering them again until the next full scan ends. Skipped items stay, and so do partly moved transcripts and
/// leftovers: the scan says what is left of them.
struct RemovedItems {
    struct Branch: Hashable { var repo: String, name: String }
    struct Leftover: Hashable { var kind: SessionLeftover.Kind, path: String }
    var worktrees: Set<String> = []
    var branches: Set<Branch> = []
    var folders: Set<String> = []
    var transcripts: Set<String> = []
    var leftovers: Set<Leftover> = []

    init(_ results: [RemovalResult]) {
        for r in results {
            let partial: Bool
            switch r.outcome {
            case .removed: partial = false
            case .partial: partial = true
            case .skipped: continue
            }
            switch r.item {
            // Partial: the folder is in the Trash (git's record stays), or the branch is deleted (its settings stay).
            case let .worktree(path, _): worktrees.insert(path)
            case let .branch(repo, name, _, _): branches.insert(Branch(repo: repo, name: name))
            case let .goneFolder(path): if !partial { folders.insert(path) }
            case let .transcript(_, paths): if !partial { transcripts.formUnion(paths) }
            case let .leftover(kind, _, path): if !partial { leftovers.insert(Leftover(kind: kind, path: path)) }
            }
        }
    }
}

extension ProjectInventory {
    /// The inventory without what `results` removed. Sizes are adjusted from the listing; nothing is read from disk.
    public func removing(_ results: [RemovalResult]) -> ProjectInventory {
        let gone = RemovedItems(results)
        // Transcript file → its bytes, for every file that went (on its own or with its folder).
        var files = Dictionary(gone.transcripts.map { ($0, Int64(0)) }, uniquingKeysWith: { a, _ in a })
        for f in projects.flatMap(\.folders) {
            for s in f.sessions where gone.folders.contains(f.path) || gone.transcripts.contains(s.path) { files[s.path] = s.bytes }
        }
        var out = self
        out.projects = projects.map { p in
            var p = p
            p.worktrees.removeAll { gone.worktrees.contains($0.path) }
            if let repo = p.path { p.branches.removeAll { gone.branches.contains(.init(repo: repo, name: $0.name)) } }
            p.leftovers.removeAll { gone.leftovers.contains(.init(kind: $0.kind, path: $0.path)) }
            p.sessions = p.sessions.compactMap { s in
                guard s.paths.contains(where: { files[$0] != nil }) else { return s }
                var s = s
                s.bytes = max(0, s.bytes - s.paths.reduce(Int64(0)) { $0 + (files[$1] ?? 0) })
                s.paths.removeAll { files[$0] != nil }
                return s.paths.isEmpty ? nil : s
            }
            p.folders = p.folders.compactMap { f in
                if gone.folders.contains(f.path) { return nil }
                let went = f.sessions.filter { files[$0.path] != nil }
                guard !went.isEmpty else { return f }
                var f = f
                f.sessions.removeAll { files[$0.path] != nil }
                f.sizeBytes = max(0, f.sizeBytes - went.reduce(Int64(0)) { $0 + $1.bytes })
                return f.sessions.isEmpty ? nil : f // a scan does not list a folder without transcripts
            }
            return p
        }.filter { !$0.isEmptyGone }
        return out
    }
}

extension Leftovers {
    /// The leftovers without the worktrees and gone transcript folders `results` removed.
    public func removing(_ results: [RemovalResult]) -> Leftovers {
        let gone = RemovedItems(results)
        var l = self
        l.worktrees.removeAll { gone.worktrees.contains($0.path) }
        l.worktreeBytes = l.worktrees.reduce(0) { $0 + ($1.sizeBytes ?? 0) }
        l.safeWorktreeBytes = l.worktrees.filter(\.safeToRemove).reduce(0) { $0 + ($1.sizeBytes ?? 0) }
        l.transcriptFolders.removeAll { gone.folders.contains($0.path) }
        l.goneFolderBytes = l.transcriptFolders.filter { $0.cwdState == .gone }.reduce(0) { $0 + $1.sizeBytes }
        return l
    }
}

extension Project {
    /// A gone project with nothing left: a scan would not list it.
    var isEmptyGone: Bool {
        kind == .gone && sessions.isEmpty && folders.isEmpty && leftovers.isEmpty && worktrees.isEmpty
    }
}
