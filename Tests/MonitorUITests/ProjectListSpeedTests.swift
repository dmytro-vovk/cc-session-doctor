import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// The sidebar list is rebuilt on every live refresh (every 10 s) while Projects is shown. Its sort must
/// work out each project's totals once, not inside the comparator (that froze the window ~0.6 s each refresh).
/// Measured against the cost of working the totals out once per project, so it does not depend on the machine.
@MainActor @Suite struct ProjectListSpeedTests {
    let now = 1_796_400_000.0

    func inventory() -> ProjectInventory {
        let projects = (0..<200).map { p in // sizes in no particular order: a sorted input lets the sort skip most comparisons
            Project(id: "repo:/r/p\(p)", kind: .repo, name: "p\(p)", path: "/r/p\(p)",
                    sessions: (0..<200).map { s in
                        ProjectSession(id: "s-\(p)-\(s)", title: nil, cwd: "/r/p\(p)", paths: ["/t/s-\(p)-\(s).jsonl"],
                                       bytes: Int64((p * 7919) % 211 + s), subagentCount: 0, lastActivity: now, inWindow: true,
                                       worktree: nil, flags: [])
                    })
        }
        return ProjectInventory(projects: projects, generatedAt: now)
    }

    func best(_ f: () -> Void) -> Double {
        (0..<5).map { _ in let t = Date(); f(); return Date().timeIntervalSince(t) }.min()!
    }

    @Test func listWorksOutEachProjectsTotalsOnce() {
        let inv = inventory(), r = SampleReports.attention(now: now)
        let live = ProjectRows.live(r)
        let liveProject = ProjectRows.liveProjects(r, inv, resolve: { $0 })
        let once = best { for p in inv.projects { _ = p.removableBytes(live); _ = ProjectRows.needsYou(p, r, liveProject) } }
        let list = best { _ = ProjectRows.list(inv, report: r) }
        #expect(ProjectRows.list(inv, report: r).count == 200)
        #expect(list < once * 6, "totals once: \(once) s, list: \(list) s")
    }
}
