import Foundation
import SessionMonitorCore

/// One item in the preview: every step, what is lost, where it goes.
public struct PreviewEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var steps: [String]
    public var loses: String
    public var ignored: IgnoredSummary?
}

public enum RemovalText {
    public static func name(_ item: RemovalItem) -> String {
        switch item {
        case let .worktree(path, _), let .goneFolder(path): (path as NSString).lastPathComponent
        case let .branch(_, name, _, _): name
        case let .transcript(id, _): "session \(id.prefix(8))"
        case let .leftover(kind, id, _): "\(kindName(kind)) of \(id.prefix(8))"
        }
    }

    static func kindName(_ k: SessionLeftover.Kind) -> String {
        switch k {
        case .fileHistory: "file history"
        case .sessionEnv: "session folder"
        case .taskOutput: "task output"
        }
    }

    public static func entry(id: String, _ item: RemovalItem, defaultName: String?, ignored: IgnoredSummary?) -> PreviewEntry {
        switch item {
        case let .worktree(path, _):
            return PreviewEntry(id: id, title: name(item),
                                steps: ["Move \(PathText.tilde(path)) to the Trash, with its ignored files",
                                        "Then `git worktree remove` drops git's record of it, only if nothing is left at the path"],
                                loses: "git's record of the worktree: putting the folder back from the Trash gives the files, not a worktree",
                                ignored: ignored)
        case let .branch(_, n, tip, after):
            var steps = ["Delete refs/heads/\(n) if it is still at \(tip.prefix(10)) and still merged",
                         "Remove its branch.\(n) settings, if any"]
            if let w = after { steps.insert("Only after its worktree \((w as NSString).lastPathComponent) is removed", at: 0) }
            return PreviewEntry(id: id, title: n, steps: steps,
                                loses: "its reflog and upstream setting; its commits are in \(defaultName ?? "the default branch")",
                                ignored: nil)
        case let .transcript(sid, paths):
            return PreviewEntry(id: id, title: name(item),
                                steps: paths.map { "Move \(PathText.tilde($0)) and its \(sid.prefix(8))/ folder to the Trash" },
                                loses: "`claude --resume` of this session, its entry in the desktop app's list, its history in this app",
                                ignored: nil)
        case let .goneFolder(path):
            return PreviewEntry(id: id, title: name(item), steps: ["Move \(PathText.tilde(path)) to the Trash"],
                                loses: "every session in it: resume, the desktop app's list, history in this app", ignored: nil)
        case let .leftover(kind, _, path):
            let loses = switch kind {
            case .fileHistory: "rewind of that session's edits"
            case .sessionEnv: "nothing"
            case .taskOutput: "the session's task output logs"
            }
            let step = kind == .taskOutput ? "Move the regular files in \(PathText.tilde(path)) to the Trash (links stay)"
                                           : "Move \(PathText.tilde(path)) to the Trash"
            return PreviewEntry(id: id, title: name(item), steps: [step], loses: loses, ignored: nil)
        }
    }

    public static let footer = "Restoring is from the Trash only. Transcripts work again only at their original path."

    public static func ignoredLines(_ s: IgnoredSummary) -> [String] {
        if s.failed { return ["Ignored files could not be listed"] }
        if s.top.isEmpty { return ["No ignored files"] }
        var lines = s.top.map { "\($0.path) · \($0.bytes.map(Fmt.bytes) ?? "?")" }
        if s.restCount > 0 { lines.append("+\(s.restCount) more · \(Fmt.bytes(s.restBytes))") }
        return lines
    }

    /// "Removed 5, skipped 1: vat-rates moved since the preview". A transcript that went to the Trash with its
    /// folder (removed, nothing of its own moved) is part of that folder, not one more item.
    public static func summary(_ results: [RemovalResult]) -> String {
        let removed = results.filter { r in
            guard r.outcome == .removed else { return false }
            if case .transcript = r.item { return !r.trashed.isEmpty }
            return true
        }
        var parts = ["Removed \(removed.count)"]
        let skipped = results.compactMap { r -> String? in
            if case .skipped(let why) = r.outcome { return "\(name(r.item)) \(why)" }
            return nil
        }
        let partial = results.compactMap { r -> String? in
            if case .partial(let why) = r.outcome { return "\(name(r.item)): \(why)" }
            return nil
        }
        if !skipped.isEmpty { parts.append("skipped \(skipped.count): " + skipped.joined(separator: "; ")) }
        if !partial.isEmpty { parts.append("partly done \(partial.count): " + partial.joined(separator: "; ")) }
        return parts.joined(separator: ", ")
    }
}
