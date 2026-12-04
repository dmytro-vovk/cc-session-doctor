import Foundation
import Testing
@testable import SessionMonitorCore

/// NOTES.md group B, core side.
@Suite struct NotesBCoreTests {
    /// A JSON boolean is not a time: `true` must not read as 1 ms after the epoch.
    @Test func timeFieldsRejectBooleans() {
        let s = LiveSession.decode(Data(#"{"pid":5,"sessionId":"S","startedAt":true,"updatedAt":false,"statusUpdatedAt":1000}"#.utf8))
        #expect(s?.startedAt == nil)
        #expect(s?.updatedAt == nil)
        #expect(s?.statusUpdatedAt == 1)
    }

    /// `du` failing (nothing to measure) is an unknown size, not an empty worktree.
    @Test func failedDiskUsageIsUnknown() throws {
        #expect(WorktreeInspector.diskUsage("/nonexistent-\(UUID().uuidString)") == nil)
        let d = try TempDir()
        defer { withExtendedLifetime(d) {} }
        let f = try d.write("w/a.txt", String(repeating: "x", count: 10_000))
        #expect((WorktreeInspector.diskUsage(f.deletingLastPathComponent().path) ?? 0) > 0)
    }

    @Test func unknownSizeEncodesAsNull() throws {
        let w = WorktreeReport(path: "/p/w", repo: "r", branch: "b", headOnBranch: true, dirtyCount: 0, upstream: nil,
                               ahead: nil, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: nil, ageDays: 1,
                               liveSession: false, blockers: [])
        let json = String(decoding: try JSONEncoder().encode(w), as: UTF8.self)
        #expect(json.contains(#""sizeBytes":null"#))
    }

    /// Safe first, then largest first; an unknown size goes after the known ones in its group.
    @Test func worktreeOrder() {
        func w(_ n: String, _ size: Int64?, safe: Bool) -> WorktreeReport {
            WorktreeReport(path: "/p/\(n)", repo: "r", branch: "b", headOnBranch: true, dirtyCount: 0, upstream: nil,
                           ahead: nil, ignoredCount: 0, secretLikeIgnored: [], sizeBytes: size, ageDays: 1,
                           liveSession: false, blockers: safe ? [] : ["live_session"])
        }
        let got = Leftovers.ordered([w("a", 100, safe: false), w("b", nil, safe: true), w("c", 50, safe: true),
                                     w("d", 200, safe: false), w("e", 0, safe: true)])
        #expect(got.map(\.path) == ["/p/c", "/p/e", "/p/b", "/p/d", "/p/a"])
    }
}
