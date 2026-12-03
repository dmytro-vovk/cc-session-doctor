import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct ReportPathTests {
    @Test func liveAndHealthEntriesCarryTheTranscriptPath() throws {
        let d = try TempDir()
        let now = base + 3 * 3600
        let pid = getpid()
        try d.write("claude/sessions/\(pid).json", """
        {"pid":\(pid),"sessionId":"S1","cwd":"/tmp/repo","status":"idle","statusUpdatedAt":\(Int((now - 600) * 1000))}
        """)
        let out = try d.write("out/b2.out", "line\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: now - 3000)],
                                              ofItemAtPath: out.path)
        let f = try d.writeJSONL("claude/projects/-tmp-repo/S1.jsonl", [
            userPrompt(0),
            assistant(4, id: "m2", content: [bashToolUse("tu2", command: "ssh staging e2e")]),
            bgResult(5, toolUseId: "tu2", taskId: "b2", outputPath: out.path),
        ])
        let r = Scanner.run(ScanOptions(claudeDir: d.path("claude"), projectsDir: nil, days: 14, now: now,
                                        includeLeftovers: false))
        // The scanner enumerates with symlinks resolved (/var -> /private/var on macOS).
        let expected = String(cString: realpath(f.path, nil))
        #expect(r.live.first?.transcriptPath == expected)
        #expect(r.health.first?.transcriptPath == expected) // flagged by its stuck task

        let obj = try #require(try JSONSerialization.jsonObject(with: ReportEncoder.json(r)) as? [String: Any])
        let live = try #require((obj["live"] as? [[String: Any]])?.first)
        for key in ["pid", "sessionId", "cwd", "status", "statusAgeSeconds", "transcriptFound",
                    "openBackgroundTasks", "flags", "transcriptPath"] {
            #expect(live[key] != nil, "missing \(key)")
        }
        #expect(obj["schemaVersion"] as? Int == 1)
    }

    @Test func sampleReportsHaveEveryKindOfRow() {
        let a = SampleReports.attention(now: 10_000)
        #expect(a.needsYou.contains { $0.status == "waiting" })
        #expect(a.backgroundTasks.contains { $0.state == .stuck })
        #expect(a.health.contains { $0.live } && a.health.contains { !$0.live })
        #expect(a.leftovers?.worktrees.contains { $0.safeToRemove } == true)
        #expect(a.leftovers?.transcriptFolders.contains { $0.cwdState == .undetermined } == true)
        let c = SampleReports.clear(now: 10_000)
        #expect(!c.needsYou.contains { $0.status == "waiting" })
        #expect(!c.backgroundTasks.contains { $0.state == .stuck })
        #expect(!c.live.isEmpty)
    }
}

@Suite struct SampleReportConsistencyTests {
    @Test func liveSessionsAgreeWithTheirTasksAndLifetime() {
        let now = 1_000_000.0
        for r in [SampleReports.attention(now: now), SampleReports.clear(now: now)] {
            for s in r.live {
                let n = r.backgroundTasks.filter { $0.sessionId == s.sessionId }.count
                #expect(s.openBackgroundTasks == n, "\(s.sessionId) open tasks")
                if let started = s.startedAt, let age = s.statusAgeSeconds {
                    #expect(started <= now - age, "\(s.sessionId) status age exceeds lifetime")
                }
            }
        }
    }
}
