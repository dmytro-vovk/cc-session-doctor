import Foundation

/// A session's files outside its transcript: listed and measured only, never opened.
public struct SessionLeftover: Sendable, Equatable {
    public enum Kind: String, Sendable { case fileHistory, sessionEnv, taskOutput }
    public var kind: Kind
    public var sessionId: String
    /// The session's folder (file history, session env) or its `tasks` folder (task output).
    public var path: String
    /// Regular files only; links are not followed or counted.
    public var bytes: Int64
    public var lastModified: Double?

    public init(kind: Kind, sessionId: String, path: String, bytes: Int64, lastModified: Double?) {
        self.kind = kind; self.sessionId = sessionId; self.path = path; self.bytes = bytes; self.lastModified = lastModified
    }
}

public enum SessionFiles {
    public static var defaultTmpRoot: URL { URL(fileURLWithPath: "/private/tmp/claude-\(getuid())") }

    /// The item is not a link and its parent, resolved, lies inside the resolved root.
    public static func isInside(_ path: String, root: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return false }
        let parent = WorktreeInspector.resolved((path as NSString).deletingLastPathComponent)
        let r = WorktreeInspector.resolved(root)
        return parent == r || parent.hasPrefix(r + "/")
    }

    public static func list(claudeDir: URL, tmpRoot: URL) -> [SessionLeftover] {
        var out: [SessionLeftover] = []
        for (kind, dir) in [(SessionLeftover.Kind.fileHistory, claudeDir.appendingPathComponent("file-history")),
                            (.sessionEnv, claudeDir.appendingPathComponent("session-env"))] {
            guard isDirectory(dir.path) else { continue } // a root that is itself a link is not followed
            for (name, path) in children(dir.path) where isDirectory(path) && isInside(path, root: dir.path) {
                out.append(SessionLeftover(kind: kind, sessionId: name, path: path, bytes: regularBytes(path),
                                           lastModified: mtime(path)))
            }
        }
        // <tmpRoot>/<folder>/<session id>/tasks/
        guard isDirectory(tmpRoot.path) else { return out }
        for (_, folder) in children(tmpRoot.path) where isDirectory(folder) {
            for (sid, sdir) in children(folder) where isDirectory(sdir) {
                let tasks = (sdir as NSString).appendingPathComponent("tasks")
                guard isDirectory(tasks), isInside(tasks, root: tmpRoot.path) else { continue }
                // Only links left (or nothing): removal would skip it, so it is not offered.
                guard !taskFiles(tasks, tmpRoot: tmpRoot.path).isEmpty else { continue }
                out.append(SessionLeftover(kind: .taskOutput, sessionId: sid, path: tasks, bytes: regularBytes(tasks),
                                           lastModified: mtime(tasks)))
            }
        }
        return out
    }

    /// The files removing a `tasks` folder moves: the regular files directly in it (links, to subagent
    /// transcripts, stay).
    static func taskFiles(_ tasks: String, tmpRoot: String) -> [String] {
        children(tasks).map(\.1).filter { RemovalGuard.refusal($0, root: tmpRoot, kind: .regularFile) == nil }
    }

    static func children(_ dir: String) -> [(String, String)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .map { ($0, (dir as NSString).appendingPathComponent($0)) }
    }

    /// A real directory (lstat: a link to one is not).
    static func isDirectory(_ p: String) -> Bool {
        var st = stat()
        return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func mtime(_ p: String) -> Double? {
        var st = stat()
        return lstat(p, &st) == 0 ? Double(st.st_mtimespec.tv_sec) : nil
    }

    /// Allocated size of regular files below `dir`; the enumerator does not descend into links.
    static func regularBytes(_ dir: String) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileAllocatedSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let e = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys)
        while let u = e?.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isSymbolicLink != true, v?.isRegularFile == true { total += Int64(v?.fileAllocatedSize ?? 0) }
        }
        return total
    }
}
