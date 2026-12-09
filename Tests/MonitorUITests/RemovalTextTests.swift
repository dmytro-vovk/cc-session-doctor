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

    let wt = RemovalItem.worktree(path: "/r/.claude/worktrees/a", repo: "/r")
    let branch = RemovalItem.branch(repo: "/r", name: "wa", tip: "0123", afterWorktree: nil)
    let transcript = RemovalItem.transcript(sessionId: "abcdef0123", paths: ["/c/p/abcdef0123.jsonl"])
    let folder = RemovalItem.goneFolder(path: "/c/projects/-x")
    let history = RemovalItem.leftover(kind: .fileHistory, sessionId: "s", path: "/h")

    @Test func messageSaysRemoveOnlyWithBranches() {
        #expect(RemovalText.message([wt], count: 1) == "Move 1 item to the Trash?")
        #expect(RemovalText.message([wt, branch], count: 2) == "Remove 2 items?")
    }

    @Test func informativeListsEachLossOnceInOrder() {
        let all = RemovalText.informative([history, transcript, branch, wt, folder, wt], bytes: 2048, sizeUnknown: false, defaultName: "main")
        #expect(all == "\(Fmt.bytes(2048)). Worktrees lose git's record of them; branches are deleted, their commits stay in main; "
                + "transcripts can no longer be resumed; file history loses rewind. The rest can be put back from the Trash.")
        #expect(RemovalText.informative([wt], bytes: 2048, sizeUnknown: true, defaultName: nil)
                == "At least \(Fmt.bytes(2048)). Worktrees lose git's record of them. Files can be put back from the Trash.")
        #expect(RemovalText.informative([branch], bytes: 0, sizeUnknown: false, defaultName: nil)
                == "Branches are deleted, their commits stay in the default branch.")
        #expect(RemovalText.informative([.leftover(kind: .sessionEnv, sessionId: "s", path: "/e")], bytes: 0, sizeUnknown: false,
                                        defaultName: nil) == "Files can be put back from the Trash.")
    }

    @Test func kindLabelsAndShortLosses() {
        #expect([wt, branch, transcript, folder, history].map(RemovalText.kindLabel)
                == ["Worktree", "Branch", "Transcript", "Gone folder", "File history"])
        #expect(RemovalText.kindLabel(.leftover(kind: .taskOutput, sessionId: "s", path: "/t")) == "Task output")
        #expect(RemovalText.kindLabel(.leftover(kind: .sessionEnv, sessionId: "s", path: "/e")) == "Session folder")
        #expect(RemovalText.shortLoss(wt, defaultName: "main") == "git record dropped")
        #expect(RemovalText.shortLoss(branch, defaultName: nil) == "merged into the default branch")
        #expect(RemovalText.shortLoss(transcript, defaultName: nil) == "can't be resumed")
        #expect(RemovalText.shortLoss(folder, defaultName: nil, sessions: 3) == "3 sessions can't be resumed")
        #expect(RemovalText.shortLoss(folder, defaultName: nil, sessions: 1, coveredTranscripts: 2)
                == "1 session can't be resumed · includes 2 transcripts")
        #expect(RemovalText.shortLoss(history, defaultName: nil) == "rewind lost")
        #expect(RemovalText.shortLoss(.leftover(kind: .taskOutput, sessionId: "s", path: "/t"), defaultName: nil) == "logs removed")
        #expect(RemovalText.shortLoss(.leftover(kind: .sessionEnv, sessionId: "s", path: "/e"), defaultName: nil) == "nothing lost")
    }

    @Test func secondaryLineOmitsBranchSizeAndSaysWhenUnknown() {
        #expect(RemovalText.secondaryLine(wt, bytes: 2048, defaultName: nil) == "Worktree · \(Fmt.bytes(2048)) · git record dropped")
        #expect(RemovalText.secondaryLine(wt, bytes: nil, defaultName: nil) == "Worktree · size unknown · git record dropped")
        #expect(RemovalText.secondaryLine(branch, bytes: 0, defaultName: "main") == "Branch · merged into main")
    }

    @Test func entriesHaveNoBackticksAndTranscriptsSayWhereTheyWork() {
        for item in [wt, branch, transcript, folder, history] {
            let e = RemovalText.entry(id: "x", item, defaultName: "main", ignored: nil)
            #expect(!(e.steps + [e.loses]).joined().contains("`"))
        }
        #expect(RemovalText.entry(id: "x", transcript, defaultName: nil, ignored: nil).loses.hasSuffix("it works again only at its original path"))
        #expect(RemovalText.entry(id: "x", folder, defaultName: nil, ignored: nil).loses.hasSuffix("its transcripts work again only at their original path"))
    }

    @Test func styledMarksCommandsMonospaced() {
        let s = RemovalText.styled("Then git worktree remove drops git's record")
        #expect(s.runs.count == 3)
        #expect(String(s.characters) == "Then git worktree remove drops git's record")
        #expect(RemovalText.styled("Move /a to the Trash").runs.count == 1)
    }

    @Test func listingFailedNamesEveryWorktree() {
        #expect(RemovalText.listingFailed([]) == nil)
        #expect(RemovalText.listingFailed(["a", "b"]) == "The ignored files of a, b could not be listed: untick them to remove the rest.")
    }

    /// A ticked folder skipped (it changed since the preview) while the transcripts folded into it were removed one
    /// by one: those transcripts count as items, so the count never reads "2 of 1".
    @Test func foldedTranscriptsRemovedOnTheirOwnRaiseTheCount() {
        let t2 = RemovalItem.transcript(sessionId: "fedcba9876", paths: ["/c/projects/-x/fedcba9876.jsonl"])
        let rs = [RemovalResult(item: folder, outcome: .skipped("changed since the preview")),
                  RemovalResult(item: transcript, outcome: .removed, trashed: [TrashedPath(original: "/c/p/abcdef0123.jsonl", inTrash: nil)]),
                  RemovalResult(item: t2, outcome: .removed, trashed: [TrashedPath(original: "/c/projects/-x/fedcba9876.jsonl", inTrash: nil)])]
        #expect(RemovalText.finishedMessage(rs, count: 1, folded: [transcript, t2]) == "2 of 3 items removed")
        // Skipped along with their folder, they stay part of it: one item, one skipped.
        let allSkipped = [RemovalResult(item: folder, outcome: .skipped("in use")),
                          RemovalResult(item: transcript, outcome: .skipped("in use")),
                          RemovalResult(item: t2, outcome: .skipped("in use"))]
        #expect(RemovalText.finishedMessage(allSkipped, count: 1, folded: [transcript, t2]) == "0 of 1 item removed")
        #expect(RemovalText.finishedDetail(allSkipped, folded: [transcript, t2]) == "1 skipped:")
        // Partly moved on its own (its file went, its folder did not): an item, shown with why.
        let part = [RemovalResult(item: folder, outcome: .skipped("in use")),
                    RemovalResult(item: transcript, outcome: .partial("its folder stayed"),
                                  trashed: [TrashedPath(original: "/c/p/abcdef0123.jsonl", inTrash: nil)])]
        #expect(RemovalText.finishedMessage(part, count: 1, folded: [transcript]) == "0 of 2 items removed")
        #expect(RemovalText.finishedDetail(part, folded: [transcript]) == "1 skipped, 1 partly done:")
    }

    @Test func finishedTextsCountAsThePreviewDid() {
        let done = [RemovalResult(item: wt, outcome: .removed, trashed: [TrashedPath(original: "/r/.claude/worktrees/a", inTrash: nil)]),
                    RemovalResult(item: folder, outcome: .removed, trashed: [TrashedPath(original: "/c/projects/-x", inTrash: nil)]),
                    RemovalResult(item: transcript, outcome: .removed)] // went with its folder: not an item
        #expect(RemovalText.allRemoved(done))
        #expect(RemovalText.finishedMessage(done, count: 2) == "2 items moved to the Trash")
        #expect(RemovalText.finishedMessage([RemovalResult(item: branch, outcome: .removed)], count: 1) == "1 item removed")
        let mixed = done + [RemovalResult(item: branch, outcome: .skipped("moved since the preview")),
                            RemovalResult(item: history, outcome: .partial("folder moved; its settings stay"))]
        #expect(!RemovalText.allRemoved(mixed))
        #expect(RemovalText.finishedMessage(mixed, count: 4) == "2 of 4 items removed")
        #expect(RemovalText.finishedDetail(mixed) == "1 skipped, 1 partly done:")
        #expect(RemovalText.finishedDetail(Array(mixed.prefix(4))) == "1 skipped:")
        #expect(RemovalText.reason(mixed[3]) == "Skipped: moved since the preview")
        #expect(RemovalText.reason(mixed[4]) == "Partly done: folder moved; its settings stay")
        #expect(RemovalText.reason(mixed[0]) == nil)
    }
}
