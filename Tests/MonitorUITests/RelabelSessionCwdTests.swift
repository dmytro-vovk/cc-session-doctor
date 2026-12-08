import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct RelabelSessionCwdTests {
    @Test func subagentCwdFromFastScanBlocksTheWorktree() {
        let now = Date().timeIntervalSince1970
        var full: Report? = SampleReports.clear(now: now)
        let wt = full!.leftovers!.worktrees.first { $0.safeToRemove }!
        var fast = SampleReports.clear(now: now)
        fast.leftovers = nil
        fast.live[0].cwds = [wt.path + "/src"]
        let r = Merge.step(full: &full, fast: fast, resolve: { $0 })
        let after = r.leftovers!.worktrees.first { $0.path == wt.path }!
        #expect(after.blockers.contains("in_use_by_session"))
        #expect(!after.safeToRemove)
    }
}
