import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct B1PidReuseTests {
    @Test func matchesTruthTable() {
        #expect(ProcessProbe.matches(processStart: nil, sessionStartedAt: 100))
        #expect(ProcessProbe.matches(processStart: 100, sessionStartedAt: nil))
        #expect(ProcessProbe.matches(processStart: nil, sessionStartedAt: nil))
        #expect(ProcessProbe.matches(processStart: 100, sessionStartedAt: 100))
        #expect(ProcessProbe.matches(processStart: 90, sessionStartedAt: 100))
        #expect(ProcessProbe.matches(processStart: 160, sessionStartedAt: 100))
        #expect(!ProcessProbe.matches(processStart: 160.5, sessionStartedAt: 100))
    }

    @Test func startTimeOfSelfAndMissing() throws {
        let p = try #require(ProcessProbe.startTime(pid: getpid()))
        #expect(p <= Date().timeIntervalSince1970 + 1)
        #expect(p > Date().timeIntervalSince1970 - 86_400)
        #expect(ProcessProbe.startTime(pid: 999_999) == nil)
    }

    @Test func reusedPidIsNotAlive() throws {
        let p = try #require(ProcessProbe.startTime(pid: getpid()))
        func s(_ started: Double?) -> LiveSession {
            LiveSession(pid: getpid(), sessionId: "S", startedAt: started)
        }
        #expect(!ProcessProbe.isAlive(s(p - 3600)))
        #expect(ProcessProbe.isAlive(s(p + 1)))
        #expect(ProcessProbe.isAlive(s(nil)))
    }
}

@Suite struct B2B3CliTests {
    @Test func parseDays() {
        #expect(CLIArgs.parseDays("14") == 14)
        #expect(CLIArgs.parseDays("0.5") == 0.5)
        #expect(CLIArgs.parseDays("3650") == 3650)
        for bad in ["0", "inf", "nan", "-1", "3651", "abc", "", "-inf", "1e400"] {
            #expect(CLIArgs.parseDays(bad) == nil, "\(bad)")
        }
    }

    @Test func pruneOnlyForTheAppsWindowOrWider() {
        #expect(CLIArgs.shouldPrune(days: 14))
        #expect(CLIArgs.shouldPrune(days: 30))
        #expect(!CLIArgs.shouldPrune(days: 13.9))
        #expect(!CLIArgs.shouldPrune(days: 1))
    }
}
