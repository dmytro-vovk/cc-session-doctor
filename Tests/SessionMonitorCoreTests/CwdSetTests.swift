import Foundation
import Testing
@testable import SessionMonitorCore

/// A session can work in several folders (a subagent in a worktree): all of them are kept.
@Suite struct CwdSetTests {
    @Test func mainAndSubagentCwdsAreCollected() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0, cwd: "/r"), userPrompt(1, cwd: "/r/sub")])
        try d.writeJSONL("p/S1/subagents/agent-a.jsonl", [userPrompt(2, cwd: "/r/.claude/worktrees/agent-a")])
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.cwd == "/r")
        #expect(s.cwds == ["/r", "/r/.claude/worktrees/agent-a", "/r/sub"])
    }

    @Test func nestedToolInputCwdIsNotTheLinesCwd() throws {
        let d = try TempDir()
        let line = #"{"type":"user","message":{"content":[{"type":"tool_use","input":{"cwd":"/nested"}}]},"cwd":"/top","sessionId":"S1","timestamp":"\#(ts(0))"}"#
        let f = try d.write("p/S1.jsonl", line + "\n")
        let s = try TranscriptScanner.scan(url: f)
        #expect(s.cwd == "/top")
        #expect(s.cwds == ["/top"])
    }

    @Test func everyDistinctCwdIsKeptOnce() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", (0..<100).map { userPrompt(Double($0), cwd: "/r/\($0 % 50)") })
        #expect(try TranscriptScanner.scan(url: f).cwds.count == 50)
    }

    @Test func cwdsSurviveSaveAndResume() throws {
        let d = try TempDir()
        let f = try d.writeJSONL("p/S1.jsonl", [userPrompt(0, cwd: "/a")])
        let file = d.path("c.plist")
        let c = TranscriptCache()
        _ = try c.summary(url: f)
        try c.save(to: file)
        let c2 = TranscriptCache()
        #expect(c2.load(from: file))
        try append(f, [userPrompt(1, cwd: "/b")])
        let s = try c2.summary(url: f)
        #expect(s.cwds == ["/a", "/b"])
        #expect(s.bytesRead < s.bytes) // resumed, not reread
    }

    @Test func cacheVersionIsSix() {
        #expect(TranscriptCache.fileVersion == 6)
    }
}

@Suite struct TopLevelCwdAnchorTests {
    func cwd(_ s: String) throws -> String? {
        let d = try TempDir()
        let f = try d.write("a.jsonl", s + "\n")
        var out: String?
        _ = try Lines.forEachLineWhile(f) { out = CwdSet.cwd(in: $0); return false }
        return out
    }

    @Test func toolInputNestedBeforeTopLevel() throws {
        #expect(try cwd(#"{"type":"user","message":{"content":[{"type":"tool_use","input":{"cwd":"/nested"}}]},"cwd":"/top","sessionId":"S1"}"#) == "/top")
    }

    @Test func attachmentNestedBeforeTopLevel() throws {
        #expect(try cwd(#"{"type":"attachment","attachment":{"cwd":"/nested"},"cwd":"/top","sessionId":"S1"}"#) == "/top")
    }

    @Test func spacedMessageKey() throws {
        #expect(try cwd(#"{"message" : {"input":{"cwd":"/nested"}},"cwd":"/top","sessionId":"S1"}"#) == "/top")
    }

    @Test func spacedCwdFallsBackToParse() throws {
        #expect(try cwd(#"{"type":"x","cwd": "/spaced"}"#) == "/spaced")
    }

    @Test func firstCwdUsesTheTopLevelOne() throws {
        let d = try TempDir()
        let f = try d.write("a.jsonl", #"{"type":"user","message":{"content":[{"type":"tool_use","input":{"cwd":"/nested"}}]},"cwd":"/top","sessionId":"S1"}"# + "\n")
        #expect(TranscriptFolders.firstCwd(f) == "/top")
    }
}
