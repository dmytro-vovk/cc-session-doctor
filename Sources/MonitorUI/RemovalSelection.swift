import Foundation
import SessionMonitorCore

/// A page row that can be ticked, and what removing it means.
public struct Removable: Equatable, Sendable {
    public var item: RemovalItem
    public var bytes: Int64
    /// Rows ticked along with this one: a branch's worktree, a gone folder's transcript rows. Unticking any
    /// of them unticks this one.
    public var requires: [String] = []
    /// Ticked by "Select all safe".
    public var safe: Bool
    /// What it moves, to count each file once (a transcript inside a ticked folder).
    public var paths: [String] = []
    /// A gone folder's transcripts: file path → bytes (the file and its `<id>/` folder), so a session with one
    /// file in the folder and one elsewhere is counted once.
    public var covered: [String: Int64] = [:]
    /// false: a worktree whose size was never measured (`bytes` is then 0, not its size).
    public var sizeKnown = true
}

/// Spec "Selection and preview". Row ids are `ProjectRows`' ids.
public enum RemovalSelection {
    public static func removables(_ id: String, _ inv: ProjectInventory, report: Report?,
                                  resolve: (String) -> String = { $0 }) -> [String: Removable] {
        let live = ProjectRows.live(report)
        let projects: [Project] = id == ProjectRows.goneId
            ? inv.projects.filter { $0.kind == .gone }
            : inv.projects.filter { $0.id == id }.map { ProjectRows.current($0, report: report) }
        var out: [String: Removable] = [:]
        for p in projects {
            // The transcript rows the page shows (the gone page lists only sessions no removable folder covers).
            let inFolders = ProjectRows.coveredByFolders(p)
            let shown = p.kind == .gone ? p.sessions.filter { !inFolders.contains($0.id) } : p.sessions
            let safeWts = p.worktrees.filter(\.safeToRemove)
            for w in safeWts {
                out["\(p.id)|worktree:\(w.path)"] = Removable(item: .worktree(path: w.path, repo: w.repo), bytes: w.sizeBytes ?? 0,
                                                              safe: true, paths: [w.path], sizeKnown: w.sizeBytes != nil)
            }
            if p.kind == .repo, let repo = p.path {
                for b in p.branches where b.merged && !b.noOwnCommits && !b.isDefaultLocal && !b.isSymref {
                    var after: String?, requires: [String] = []
                    if let at = b.checkedOutAt {
                        // Checked out: only with its worktree, and only when that worktree is safe.
                        guard let w = safeWts.first(where: { resolve($0.path) == resolve(at) }) else { continue }
                        after = w.path
                        requires = ["\(p.id)|worktree:\(w.path)"]
                    }
                    out["\(p.id)|branch:\(b.name)"] = Removable(item: .branch(repo: repo, name: b.name, tip: b.tip, afterWorktree: after),
                                                                bytes: 0, requires: requires, safe: !b.upstreamExists)
                }
            }
            for s in shown where !live.inUse(s.id) {
                out["\(p.id)|session:\(s.id)"] = Removable(item: .transcript(sessionId: s.id, paths: s.paths), bytes: s.bytes,
                                                           safe: false, paths: s.paths)
            }
            for l in p.leftovers where !live.inUse(l.sessionId) {
                out["\(p.id)|leftover:\(l.kind.rawValue):\(l.path)"] = Removable(
                    item: .leftover(kind: l.kind, sessionId: l.sessionId, path: l.path), bytes: l.bytes, safe: true, paths: [l.path])
            }
            if p.kind != .noRepo {
                let shownIds = Set(shown.map(\.id))
                for f in p.folders where f.removableWhole && !f.sessions.contains(where: { live.inUse($0.id) }) {
                    out["\(p.id)|folder:\(f.path)"] = Removable(
                        item: .goneFolder(path: f.path), bytes: f.sizeBytes,
                        requires: f.sessions.filter { shownIds.contains($0.id) }.map { "\(p.id)|session:\($0.id)" },
                        safe: false, paths: [f.path],
                        covered: Dictionary(f.sessions.map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a }))
                }
            }
        }
        return out
    }

    public static func toggle(_ rowId: String, in sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        guard rem[rowId] != nil else { return sel }
        return sel.contains(rowId) ? untick([rowId], sel, rem) : tick([rowId], sel, rem)
    }

    /// A group row (leftover summary, "+ N more"): ticks all its tickable children, or unticks them all when
    /// every one is ticked.
    public static func toggleGroup(_ childIds: [String], in sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        let ids = childIds.filter { rem[$0] != nil }
        guard !ids.isEmpty else { return sel }
        return ids.allSatisfy(sel.contains) ? untick(ids, sel, rem) : tick(ids, sel, rem)
    }

    public static func allSafe(_ rem: [String: Removable]) -> Set<String> {
        tick(rem.filter(\.value.safe).map(\.key), [], rem)
    }

    static func tick(_ ids: [String], _ sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        var s = sel
        for id in ids {
            guard let r = rem[id] else { continue }
            s.insert(id)
            for q in r.requires where rem[q] != nil { s.insert(q) }
        }
        return s
    }

    static func untick(_ ids: [String], _ sel: Set<String>, _ rem: [String: Removable]) -> Set<String> {
        var s = sel.subtracting(ids)
        // A gone folder takes the transcript rows it needed along (a branch leaves its worktree).
        for id in ids {
            guard let r = rem[id], case .goneFolder = r.item else { continue }
            // ...unless another folder still ticked needs the same row.
            for q in r.requires where !rem.contains(where: { k, o in
                s.contains(k) && { if case .goneFolder = o.item { return true } else { return false } }() && o.requires.contains(q)
            }) { s.remove(q) }
        }
        // Whatever needs an unticked row goes too (requires are one level deep).
        for (id, r) in rem where s.contains(id) && r.requires.contains(where: { rem[$0] != nil && !s.contains($0) }) {
            s.remove(id)
        }
        return s
    }

    /// Each file once: a transcript's files inside a ticked folder are counted with the folder.
    public static func bytes(_ sel: Set<String>, _ rem: [String: Removable]) -> Int64 {
        let chosen = sel.compactMap { rem[$0] }
        let covered = chosen.reduce(into: [String: Int64]()) { $0.merge($1.covered) { a, _ in a } }
        return chosen.reduce(Int64(0)) { acc, r in
            guard case .transcript = r.item else { return acc + r.bytes }
            return acc + max(0, r.bytes - r.paths.reduce(Int64(0)) { $0 + (covered[$1] ?? 0) })
        }
    }

    /// How many items the user will see removed: a transcript whose files all go with a ticked folder is part
    /// of that folder, not one more item.
    public static func count(_ sel: Set<String>, _ rem: [String: Removable]) -> Int {
        let chosen = sel.compactMap { rem[$0] }
        let covered = Set(chosen.flatMap(\.covered.keys))
        return chosen.filter { r in
            guard case .transcript = r.item else { return true }
            return r.paths.isEmpty || !r.paths.allSatisfy(covered.contains)
        }.count
    }

    public static func items(_ sel: Set<String>, _ rem: [String: Removable]) -> [RemovalItem] {
        Remover.ordered(sel.sorted().compactMap { rem[$0]?.item })
    }
}
