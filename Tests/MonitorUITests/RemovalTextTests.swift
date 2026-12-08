import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RemovalTextTests {
    @Test func worktreeEntrySaysTrashThenRecordAndWhatIsLost() {
        let e = RemovalText.entry(id: "x", .worktree(path: "/r/.claude/worktrees/a", repo: "/r"), defaultName: "main",
                                  ignored: IgnoredSummary(top: [.init(path: ".env", bytes: 4096)], restCount: 0, restBytes: 0, failed: false))
        #expect(e.title == "a")
        #expect(e.steps.count == 2 && e.steps[0].contains("to the Trash") && e.steps[1].contains("git worktree remove"))
        #expect(e.loses.contains("not a worktree"))
        #expect(RemovalText.ignoredLines(e.ignored!) == [".env · \(Fmt.bytes(4096))"])
    }

    @Test func branchEntryPinsTheTipAndWaitsForItsWorktree() {
        let e = RemovalText.entry(id: "x", .branch(repo: "/r", name: "wa", tip: "0123456789abcdef", afterWorktree: "/r/.claude/worktrees/a"),
                                  defaultName: "main", ignored: nil)
        #expect(e.steps[0] == "Only after its worktree a is removed")
        #expect(e.steps.contains { $0.contains("0123456789") && !$0.contains("0123456789a") })
        #expect(e.loses.contains("in main"))
    }

    @Test func transcriptFolderAndLeftoverEntries() {
        let t = RemovalText.entry(id: "x", .transcript(sessionId: "abcdef0123", paths: ["/c/p/abcdef0123.jsonl"]), defaultName: nil, ignored: nil)
        #expect(t.title == "session abcdef01" && t.loses.contains("claude --resume"))
        let f = RemovalText.entry(id: "x", .goneFolder(path: "/c/projects/-x"), defaultName: nil, ignored: nil)
        #expect(f.title == "-x" && f.loses.contains("every session"))
        let o = RemovalText.entry(id: "x", .leftover(kind: .taskOutput, sessionId: "abcdef0123", path: "/tmp/c/x/abcdef0123/tasks"),
                                  defaultName: nil, ignored: nil)
        #expect(o.steps == ["Move the regular files in /tmp/c/x/abcdef0123/tasks to the Trash (links stay)"])
        #expect(RemovalText.entry(id: "x", .leftover(kind: .sessionEnv, sessionId: "s", path: "/p"), defaultName: nil, ignored: nil).loses == "nothing")
    }

    @Test func ignoredLinesFoldTheRestAndSayWhenUnknown() {
        let s = IgnoredSummary(top: [.init(path: "build/", bytes: 2048)], restCount: 3, restBytes: 1024, failed: false)
        #expect(RemovalText.ignoredLines(s) == ["build/ · \(Fmt.bytes(2048))", "+3 more · \(Fmt.bytes(1024))"])
        #expect(RemovalText.ignoredLines(IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: true)) == ["Ignored files could not be listed"])
        #expect(RemovalText.ignoredLines(IgnoredSummary(top: [], restCount: 0, restBytes: 0, failed: false)) == ["No ignored files"])
    }

    @Test func summaryNamesWhatWasSkipped() {
        let rs = [RemovalResult(item: .worktree(path: "/r/.claude/worktrees/a", repo: "/r"), outcome: .removed),
                  RemovalResult(item: .goneFolder(path: "/c/p/f"), outcome: .removed),
                  RemovalResult(item: .branch(repo: "/r", name: "vat-rates", tip: "1", afterWorktree: nil), outcome: .skipped("moved since the preview"))]
        #expect(RemovalText.summary(rs) == "Removed 2, skipped 1: vat-rates moved since the preview")
        let withFolder = [RemovalResult(item: .goneFolder(path: "/c/p/f"), outcome: .removed, trashed: [TrashedPath(original: "/c/p/f", inTrash: nil)]),
                          RemovalResult(item: .transcript(sessionId: "S1", paths: ["/c/p/f/S1.jsonl"]), outcome: .removed)]
        #expect(RemovalText.summary(withFolder) == "Removed 1") // the transcript went with its folder
        let part = [RemovalResult(item: .worktree(path: "/w/a", repo: "/w"), outcome: .partial("folder moved to the Trash; git still lists the worktree"))]
        #expect(RemovalText.summary(part) == "Removed 0, partly done 1: a: folder moved to the Trash; git still lists the worktree")
    }
}
