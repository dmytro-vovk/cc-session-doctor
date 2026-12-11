import Foundation
import Testing
@testable import SessionMonitorCore

final class ScanCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    func bump() { lock.lock(); n += 1; lock.unlock() }
}

@Suite struct MCPServerTests {
    func server(counter: ScanCounter = ScanCounter(), clock: @escaping () -> Double = { 0 }) -> MCPServer {
        MCPServer(scan: { counter.bump(); return AgentFixture.result() }, clock: clock)
    }

    func call(_ s: MCPServer, _ line: String) throws -> JSON {
        let reply = try #require(s.handle(line))
        return try #require(JSON.parse(reply))
    }

    func tool(_ s: MCPServer, _ name: String, _ args: String = "{}", id: Int = 1) throws -> JSON {
        let r = try call(s, #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)}}"#)
        return try #require(r["result"])
    }

    @Test func initializeEchoesKnownVersion() throws {
        let s = server()
        let r = try call(s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        #expect(r["result"]?["protocolVersion"]?.stringValue == "2025-03-26")
        #expect(r["result"]?["serverInfo"]?["name"]?.stringValue == "ccsd")
        #expect(r["result"]?["capabilities"]?["tools"] != nil)
        let u = try call(s, #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect(u["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
        #expect(r["id"]?.doubleValue == 1)
    }

    @Test func notificationGetsNoReply() {
        #expect(server().handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func toolsListHasFourReadOnlyTools() throws {
        let r = try call(server(), #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let tools = try #require(r["result"]?["tools"]?.arrayValue)
        #expect(tools.compactMap { $0["name"]?.stringValue }.sorted() ==
                ["abandoned_sessions", "get_item", "project_summary", "worktrees_at_risk"])
        for t in tools {
            #expect(t["annotations"]?["readOnlyHint"]?.boolValue == true)
            #expect(t["inputSchema"]?["type"]?.stringValue == "object")
            #expect(t["inputSchema"]?["additionalProperties"]?.boolValue == false)
            #expect(t["description"]?.stringValue?.isEmpty == false)
        }
    }

    @Test func callReturnsTextAndStructured() throws {
        let r = try tool(server(), "abandoned_sessions")
        #expect(r["isError"]?.boolValue == false)
        let text = try #require(r["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(JSON.parse(text) == r["structuredContent"])
        #expect(r["structuredContent"]?["schemaVersion"]?.doubleValue == 1)
    }

    @Test func badArgumentIsToolError() throws {
        let s = server()
        #expect(try tool(s, "abandoned_sessions", #"{"idle_hours":"x"}"#)["isError"]?.boolValue == true)
        #expect(try tool(s, "abandoned_sessions", #"{"idle_hours":-1}"#)["isError"]?.boolValue == true)
        #expect(try tool(s, "worktrees_at_risk", #"{"include_safe":"yes"}"#)["isError"]?.boolValue == true)
        #expect(try tool(s, "get_item")["isError"]?.boolValue == true)
        let e = try tool(s, "project_summary", #"{"project":"no-such-project"}"#)
        #expect(e["isError"]?.boolValue == true)
        #expect(e["structuredContent"]?["error"]?.stringValue?.isEmpty == false)
    }

    /// MCP: an unknown tool is a protocol error (invalid params), not a tool result.
    @Test func unknownToolIsInvalidParams() throws {
        let r = try call(server(), #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"nope"}}"#)
        #expect(r["error"]?["code"]?.doubleValue == -32602)
        #expect(r["id"]?.doubleValue == 7)
        #expect(r["result"] == nil)
    }

    /// A response the client sends back (it has an id but no method) gets no reply.
    @Test func clientResponsesGetNoReply() {
        #expect(server().handle(#"{"jsonrpc":"2.0","id":3,"result":{}}"#) == nil)
        #expect(server().handle(#"{"jsonrpc":"2.0","id":4,"error":{"code":-1,"message":"x"}}"#) == nil)
    }

    @Test func unknownMethodIsRpcError() throws {
        let r = try call(server(), #"{"jsonrpc":"2.0","id":7,"method":"resources/list"}"#)
        #expect(r["error"]?["code"]?.doubleValue == -32601)
        #expect(r["id"]?.doubleValue == 7)
    }

    @Test func pingReturnsEmptyObject() throws {
        let r = try call(server(), #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)
        #expect(r["result"] == .object([:]))
    }

    @Test func parseError() throws {
        let r = try call(server(), "not json")
        #expect(r["error"]?["code"]?.doubleValue == -32700)
        #expect(r["id"] == .null)
    }

    @Test func validJsonThatIsNotAnObjectIsInvalidRequest() throws {
        for line in ["[]", "1", #"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#] {
            let r = try call(server(), line)
            #expect(r["error"]?["code"]?.doubleValue == -32600)
            #expect(r["id"] == .null)
        }
    }

    @Test func nullArgumentsMeanNoArguments() throws {
        let r = try call(server(), #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"project_summary","arguments":null}}"#)
        #expect(r["result"]?["isError"] == .bool(false))
    }

    @Test func memoAgeCountsFromScanEnd() throws {
        final class Clock: @unchecked Sendable { var now = 0.0 }
        let clock = Clock()
        let counter = ScanCounter()
        // The scan itself takes 40 s of clock time.
        let s = MCPServer(scan: { counter.bump(); clock.now += 40; return AgentFixture.result() }, clock: { clock.now })
        _ = try tool(s, "project_summary")
        clock.now += 10
        _ = try tool(s, "project_summary")
        #expect(counter.count == 1)
    }

    func serveOutput(_ data: Data) throws -> [JSON] {
        let inPipe = Pipe(), outPipe = Pipe()
        inPipe.fileHandleForWriting.write(data)
        try inPipe.fileHandleForWriting.close()
        server().serve(input: inPipe.fileHandleForReading, output: outPipe.fileHandleForWriting)
        try outPipe.fileHandleForWriting.close()
        let out = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return out.split(separator: "\n").map { JSON.parse(String($0)) ?? .null }
    }

    @Test func serveSkipsCRLFBlankLines() throws {
        let replies = try serveOutput(Data("\r\n".utf8) + Data(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#.utf8) + Data("\r\n".utf8))
        #expect(replies.count == 1)
        #expect(replies.first?["id"]?.doubleValue == 2)
    }

    @Test func serveRepliesParseErrorToInvalidUTF8() throws {
        let replies = try serveOutput(Data([0xFF, 0xFE, 0x0A]))
        #expect(replies.count == 1)
        #expect(replies.first?["error"]?["code"]?.doubleValue == -32700)
    }

    @Test func serveRepliesParseErrorToInvalidUTF8InsideAString() throws {
        var line = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping","x":""#.utf8)
        line.append(0xFF)
        line.append(contentsOf: Data(#""}"#.utf8) + [0x0A])
        let replies = try serveOutput(line)
        #expect(replies.count == 1)
        #expect(replies.first?["error"]?["code"]?.doubleValue == -32700)
    }

    @Test func emptyStringPathsAreRejected() throws {
        let s = server()
        #expect(try tool(s, "project_summary", #"{"project":""}"#)["isError"] == .bool(true))
        #expect(try tool(s, "get_item", #"{"worktree_path":""}"#)["isError"] == .bool(true))
        #expect(try tool(s, "get_item", #"{"session_id":""}"#)["isError"] == .bool(true))
    }

    @Test func memoReusesScanWithin30s() throws {
        let counter = ScanCounter()
        final class Clock: @unchecked Sendable { var now = 0.0 }
        let clock = Clock()
        let s = MCPServer(scan: { counter.bump(); return AgentFixture.result() }, clock: { clock.now })
        _ = try tool(s, "project_summary")
        clock.now = 10
        _ = try tool(s, "project_summary")
        #expect(counter.count == 1)
        clock.now = 31
        _ = try tool(s, "project_summary")
        #expect(counter.count == 2)
    }

    @Test func serveLoopOverPipes() throws {
        let inPipe = Pipe(), outPipe = Pipe()
        let lines = [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                     #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#]
        inPipe.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try inPipe.fileHandleForWriting.close()
        server().serve(input: inPipe.fileHandleForReading, output: outPipe.fileHandleForWriting)
        try outPipe.fileHandleForWriting.close()
        let out = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let replies = out.split(separator: "\n").compactMap { JSON.parse(String($0)) }
        #expect(replies.count == 2)
        #expect(replies.map { $0["id"]?.doubleValue } == [1, 2])
    }

    @Test func endToEndRealScan() throws {
        let d = try TempDir()
        let repo = d.path("Projects/app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d.path("claude/sessions"), withIntermediateDirectories: true)
        _ = try sh(repo, "git", "init", "-q", "-b", "main")
        _ = try sh(repo, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "i")
        _ = try sh(repo, "git", "worktree", "add", "-q", ".claude/worktrees/wt", "-b", "feat")
        let wt = repo.appendingPathComponent(".claude/worktrees/wt")
        _ = try sh(wt, "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "work")
        let now = Date().timeIntervalSince1970
        try d.writeJSONL("claude/projects/-wt/S1.jsonl", [userPrompt(now - base - 3600, cwd: wt.path)])
        var o = ScanOptions(claudeDir: d.path("claude"), projectsDir: d.path("Projects"), days: 14,
                            now: now, includeLeftovers: true)
        o.includeProjects = true
        o.tmpRoot = d.path("tmp")
        let s = MCPServer(scan: { Scanner.scan(o) })
        let w = try tool(s, "worktrees_at_risk")["structuredContent"]
        let list = try #require(w?["worktrees"]?.arrayValue)
        #expect(list.count == 1)
        let blockers = (list[0]["blockers"]?.arrayValue ?? []).compactMap(\.stringValue)
        #expect(blockers.contains("unmerged_commits"))
        #expect(list[0]["unmergedCommits"]?.doubleValue == 1)
        let a = try tool(s, "abandoned_sessions")["structuredContent"]
        let s1 = try #require(a?["sessions"]?.arrayValue?.first { $0["sessionId"]?.stringValue == "S1" })
        let rs = reasons(s1)
        #expect(rs.contains("ended_work_left"))
    }
}
