import Foundation

/// A worktree's gitignored files, which go to the Trash with it (HANDOFF: the preview must show them). An
/// ignored folder is one entry. Names and sizes only; nothing is opened.
public struct IgnoredSummary: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var path: String
        /// nil when `du` gave no size for it.
        public var bytes: Int64?
        public init(path: String, bytes: Int64?) { self.path = path; self.bytes = bytes }
    }
    /// The largest entries, largest first.
    public var top: [Entry]
    public var restCount: Int
    public var restBytes: Int64
    /// The listing failed: the preview says ignored files are unknown.
    public var failed: Bool

    public init(top: [Entry], restCount: Int, restBytes: Int64, failed: Bool) {
        self.top = top; self.restCount = restCount; self.restBytes = restBytes; self.failed = failed
    }

    public static func of(worktree: String, limit: Int = 10) -> IgnoredSummary {
        guard let out = Run.gitOut(["-C", worktree, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"]) else {
            return IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: true)
        }
        let paths = out.split(separator: "\0").map(String.init)
        var sizes: [String: Int64] = [:]
        var start = 0
        while start < paths.count {
            let batch = Array(paths[start..<min(start + 200, paths.count)])
            start += 200
            // `du` prints each argument as given; it does not follow links.
            let o = Run.out("/usr/bin/du", ["-sk", "--"] + batch, cwd: URL(fileURLWithPath: worktree), timeout: 300,
                            acceptFailure: true) ?? ""
            for line in o.split(separator: "\n") {
                guard let tab = line.firstIndex(of: "\t"), let kb = Int64(line[..<tab]) else { continue }
                sizes[String(line[line.index(after: tab)...])] = kb * 1024
            }
        }
        return summarize(paths.map { Entry(path: $0, bytes: sizes[$0]) }, limit: limit)
    }

    public static func summarize(_ entries: [Entry], limit: Int) -> IgnoredSummary {
        let sorted = entries.enumerated().sorted { (-($0.element.bytes ?? -1), $0.offset) < (-($1.element.bytes ?? -1), $1.offset) }
            .map(\.element)
        let rest = sorted.dropFirst(limit)
        return IgnoredSummary(top: Array(sorted.prefix(limit)), restCount: rest.count,
                              restBytes: rest.reduce(0) { $0 + ($1.bytes ?? 0) }, failed: false)
    }
}
