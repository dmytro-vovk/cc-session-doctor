import Foundation
@testable import SessionMonitorCore

/// Stands in for the user's Trash: moves items into a folder of the test's temp dir.
final class FakeTrash: @unchecked Sendable {
    let dir: URL
    private(set) var moved: [String] = []
    /// Paths whose move throws, like a volume without a Trash.
    var failing: Set<String> = []
    init(_ d: TempDir) throws {
        dir = d.path("Trash")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    func callAsFunction(_ u: URL) throws -> URL? {
        if failing.contains(u.path) { throw CocoaError(.featureUnsupported) }
        let to = dir.appendingPathComponent(UUID().uuidString + "-" + u.lastPathComponent)
        try FileManager.default.moveItem(at: u, to: to)
        moved.append(u.path)
        return to
    }
}

/// No live session, live list readable.
let idle = RecheckContext(live: LiveState(sessionIds: [], unknown: false), liveCwds: [], sessionCwds: [])

func remover(_ d: TempDir, _ trash: FakeTrash, ctx: RecheckContext = idle, later: Double = 0) -> Remover {
    var r = Remover(roots: RemovalRoots(claudeDir: d.path("claude"), tmpRoot: d.path("tmp")), recheck: { ctx },
                    trash: { try trash($0) })
    if later > 0 { r.now = { Date().timeIntervalSince1970 + later } }
    return r
}

func exists(_ u: URL) -> Bool { !RemovalGuard.isAbsent(u.path) }
