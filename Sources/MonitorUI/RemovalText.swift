import Foundation
import SessionMonitorCore
import SwiftUI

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
                                        "Then git worktree remove drops git's record of it, only if nothing is left at the path"],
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
                                loses: "claude --resume of this session, its entry in the desktop app's list, its history in this app; it works again only at its original path",
                                ignored: nil)
        case let .goneFolder(path):
            return PreviewEntry(id: id, title: name(item), steps: ["Move \(PathText.tilde(path)) to the Trash"],
                                loses: "every session in it: resume, the desktop app's list, history in this app; its transcripts work again only at their original path", ignored: nil)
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

    /// The word for an item's kind in the sheet's rows.
    public static func kindLabel(_ item: RemovalItem) -> String {
        switch item {
        case .worktree: "Worktree"
        case .branch: "Branch"
        case .transcript: "Transcript"
        case .goneFolder: "Gone folder"
        case let .leftover(kind, _, _):
            switch kind {
            case .fileHistory: "File history"
            case .taskOutput: "Task output"
            case .sessionEnv: "Session folder"
            }
        }
    }

    static func isBranch(_ i: RemovalItem) -> Bool { if case .branch = i { true } else { false } }

    /// A branch is deleted, not moved: with one, the sheet says "Remove".
    public static func message(_ items: [RemovalItem], count: Int) -> String {
        items.contains(where: isBranch) ? "Remove \(Fmt.plural(count, "item"))?" : "Move \(Fmt.plural(count, "item")) to the Trash?"
    }

    /// The header's sentences: total size, what is lost (each kind once, fixed order), where things can be put back.
    public static func informative(_ items: [RemovalItem], bytes: Int64, sizeUnknown: Bool, defaultName: String?) -> String {
        var sentences: [String] = []
        if bytes > 0 { sentences.append((sizeUnknown ? "At least " : "") + Fmt.bytes(bytes) + ".") }
        var clauses: [String] = []
        if items.contains(where: { if case .worktree = $0 { true } else { false } }) {
            clauses.append("worktrees lose git's record of them")
        }
        if items.contains(where: isBranch) {
            clauses.append("branches are deleted, their commits stay in \(defaultName ?? "the default branch")")
        }
        if items.contains(where: { switch $0 { case .transcript, .goneFolder: true; default: false } }) {
            clauses.append("transcripts can no longer be resumed")
        }
        if items.contains(where: { if case .leftover(.fileHistory, _, _) = $0 { true } else { false } }) {
            clauses.append("file history loses rewind")
        }
        if !clauses.isEmpty {
            let s = clauses.joined(separator: "; ")
            sentences.append(s.prefix(1).uppercased() + s.dropFirst() + ".")
        }
        if items.contains(where: { !isBranch($0) }) {
            sentences.append(items.contains(where: isBranch) ? "The rest can be put back from the Trash." : "Files can be put back from the Trash.")
        }
        return sentences.joined(separator: " ")
    }

    public static func shortLoss(_ item: RemovalItem, defaultName: String?, sessions: Int = 0, coveredTranscripts: Int = 0) -> String {
        switch item {
        case .worktree: return "git record dropped"
        case .branch: return "merged into \(defaultName ?? "the default branch")"
        case .transcript: return "can't be resumed"
        case .goneFolder:
            let s = "\(Fmt.plural(sessions, "session")) can't be resumed"
            return coveredTranscripts > 0 ? s + " · includes \(Fmt.plural(coveredTranscripts, "transcript"))" : s
        case let .leftover(kind, _, _):
            switch kind {
            case .fileHistory: return "rewind lost"
            case .taskOutput: return "logs removed"
            case .sessionEnv: return "nothing lost"
            }
        }
    }

    /// A row's second line: "<Kind> · <size> · <short loss>" (no size for a branch).
    public static func secondaryLine(_ item: RemovalItem, bytes: Int64?, defaultName: String?, sessions: Int = 0,
                                     coveredTranscripts: Int = 0) -> String {
        var parts = [kindLabel(item)]
        if !isBranch(item) { parts.append(bytes.map(Fmt.bytes) ?? "size unknown") }
        parts.append(shortLoss(item, defaultName: defaultName, sessions: sessions, coveredTranscripts: coveredTranscripts))
        return parts.joined(separator: " · ")
    }

    static let commands = ["git worktree remove", "claude --resume"]

    /// A step or loss with its commands in monospaced type (instead of backticks).
    public static func styled(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for c in commands {
            var from = a.startIndex
            while let r = a[from...].range(of: c) {
                a[r].swiftUI.font = Font.caption.monospaced() // the SwiftUI attribute, not AppKit's
                from = r.upperBound
            }
        }
        return a
    }

    public static func listingFailed(_ names: [String]) -> String? {
        names.isEmpty ? nil : "The ignored files of \(names.joined(separator: ", ")) could not be listed: untick them to remove the rest."
    }

    /// Items removed as the user counts them: a transcript that went with its folder (nothing of its own moved)
    /// is part of that folder.
    static func removedCount(_ results: [RemovalResult]) -> Int {
        results.filter { r in
            guard r.outcome == .removed else { return false }
            if case .transcript = r.item { return !r.trashed.isEmpty }
            return true
        }.count
    }

    /// `folded`: transcripts that had no row because a ticked folder covered them. They belong to that folder,
    /// except one removed on its own (its folder was skipped): that one is an item too.
    static func ownItems(_ results: [RemovalResult], folded: Set<RemovalItem>) -> [RemovalResult] {
        results.filter { !folded.contains($0.item) || ($0.outcome == .removed && !$0.trashed.isEmpty) }
    }

    public static func allRemoved(_ results: [RemovalResult], folded: Set<RemovalItem> = []) -> Bool {
        ownItems(results, folded: folded).allSatisfy { $0.outcome == .removed }
    }

    /// `count`: the preview's item count.
    public static func finishedMessage(_ results: [RemovalResult], count: Int, folded: Set<RemovalItem> = []) -> String {
        if allRemoved(results, folded: folded) {
            return results.contains(where: { isBranch($0.item) }) ? "\(Fmt.plural(count, "item")) removed"
                                                                 : "\(Fmt.plural(count, "item")) moved to the Trash"
        }
        let extra = results.filter { folded.contains($0.item) && $0.outcome == .removed && !$0.trashed.isEmpty }.count
        return "\(removedCount(results)) of \(Fmt.plural(count + extra, "item")) removed"
    }

    /// "1 skipped, 1 partly done:" above the list of what was not done.
    public static func finishedDetail(_ results: [RemovalResult], folded: Set<RemovalItem> = []) -> String {
        let own = ownItems(results, folded: folded)
        let skipped = own.filter { if case .skipped = $0.outcome { true } else { false } }.count
        let partial = own.filter { if case .partial = $0.outcome { true } else { false } }.count
        var parts: [String] = []
        if skipped > 0 { parts.append("\(skipped) skipped") }
        if partial > 0 { parts.append("\(partial) partly done") }
        return parts.joined(separator: ", ") + ":"
    }

    public static func reason(_ r: RemovalResult) -> String? {
        switch r.outcome {
        case .removed: nil
        case .skipped(let why): "Skipped: \(why)"
        case .partial(let why): "Partly done: \(why)"
        }
    }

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
        var parts = ["Removed \(removedCount(results))"]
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
