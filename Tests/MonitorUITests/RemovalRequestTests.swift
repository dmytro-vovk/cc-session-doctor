import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RemovalRequestTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    func row(_ id: String, _ title: String, children: [ProjectItemRow] = []) -> ProjectItemRow {
        ProjectItemRow(id: id, group: .transcripts, systemImage: "doc.text", iconHelp: "help \(title)", tone: .done, title: title,
                       children: children)
    }

    /// A ticked gone folder f covering transcript S1 (all its files in f) and partly S2 (one file in f, one elsewhere),
    /// a worktree never measured, and a branch.
    func fixture() -> (Set<String>, [String: Removable], [ProjectItemRow]) {
        let rem: [String: Removable] = [
            "p|folder:/c/f": Removable(item: .goneFolder(path: "/c/f"), bytes: 30, requires: ["p|session:S1", "p|session:S2"],
                                       safe: false, paths: ["/c/f"], covered: ["/c/f/S1.jsonl": 10, "/c/f/S2.jsonl": 5, "/c/f/S3.jsonl": 1]),
            "p|session:S1": Removable(item: .transcript(sessionId: "S1", paths: ["/c/f/S1.jsonl"]), bytes: 10, safe: false,
                                      paths: ["/c/f/S1.jsonl"]),
            "p|session:S2": Removable(item: .transcript(sessionId: "S2", paths: ["/c/f/S2.jsonl", "/c/g/S2.jsonl"]), bytes: 5 + 4,
                                      safe: false, paths: ["/c/f/S2.jsonl", "/c/g/S2.jsonl"]),
            "p|worktree:/r/w": Removable(item: .worktree(path: "/r/w", repo: "/r"), bytes: 0, safe: true, paths: ["/r/w"], sizeKnown: false),
            "p|branch:b": Removable(item: .branch(repo: "/r", name: "b", tip: "1", afterWorktree: nil), bytes: 0, safe: true),
        ]
        let rows = [row("p|worktree:/r/w", "w"), row("p|branch:b", "b"),
                    row("group", "Transcripts", children: [row("p|session:S1", "first"), row("p|session:S2", "second")]),
                    row("p|folder:/c/f", "f")]
        return (Set(rem.keys), rem, rows)
    }

    @Test func coveredTranscriptsFoldIntoTheirFolder() {
        let (sel, rem, rows) = fixture()
        let r = RemovalRequest.build(sel, rem, rows: rows, defaultName: "main")
        #expect(r.rows.map(\.id) == ["p|worktree:/r/w", "p|branch:b", "p|session:S2", "p|folder:/c/f"]) // page order, S1 folded
        #expect(r.count == RemovalSelection.count(sel, rem))
        #expect(r.items.count == 5) // the remover still gets S1, with its folder
        let f = r.rows.last!
        #expect(f.sessions == 3 && f.coveredTranscripts == 1)
    }

    @Test func rowSizesAddUpToTheTotal() {
        let (sel, rem, rows) = fixture()
        let r = RemovalRequest.build(sel, rem, rows: rows, defaultName: nil)
        #expect(r.bytes == RemovalSelection.bytes(sel, rem))
        #expect(r.rows.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) } == r.bytes)
        #expect(r.rows.first { $0.id == "p|session:S2" }?.bytes == 4) // its file in f is counted with f
        #expect(r.rows.first?.bytes == nil && r.sizeUnknown) // the unmeasured worktree
    }

    @Test func titleIconAndToneComeFromThePageRow() {
        let (sel, rem, rows) = fixture()
        let r = RemovalRequest.build(sel, rem, rows: rows, defaultName: nil)
        let s2 = r.rows.first { $0.id == "p|session:S2" }!
        #expect(s2.title == "second" && s2.systemImage == "doc.text" && s2.tone == .done && s2.iconHelp == "help second")
        // A ticked row the page did not pass in still gets a row, named by RemovalText.name.
        let r2 = RemovalRequest.build(["p|branch:b"], rem, rows: [], defaultName: nil)
        #expect(r2.rows.map(\.title) == ["b"])
    }

    @Test func unmeasuredWorktreeIsNotSizeKnown() {
        var inv = SampleProjects.inventory(now: now)
        let pi = inv.projects.firstIndex { $0.id == shop }!
        let wi = inv.projects[pi].worktrees.firstIndex(where: \.safeToRemove)!
        inv.projects[pi].worktrees[wi].sizeBytes = nil
        let rem = RemovalSelection.removables(shop, inv, report: nil) // a report would swap in its own, measured worktree
        #expect(rem["\(shop)|worktree:\(inv.projects[pi].worktrees[wi].path)"]?.sizeKnown == false)
    }
}
