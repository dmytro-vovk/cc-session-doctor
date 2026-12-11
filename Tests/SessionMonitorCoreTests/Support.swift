import Foundation
@testable import SessionMonitorCore

/// Temp directory that is removed when the test value goes away.
final class TempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccsd-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func path(_ rel: String) -> URL { url.appendingPathComponent(rel) }

    @discardableResult
    func write(_ rel: String, _ text: String) throws -> URL {
        let u = path(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    @discardableResult
    func writeJSONL(_ rel: String, _ entries: [[String: Any]]) throws -> URL {
        let lines = try entries.map { e -> String in
            let d = try JSONSerialization.data(withJSONObject: e, options: [.sortedKeys, .withoutEscapingSlashes])
            return String(decoding: d, as: UTF8.self)
        }
        return try write(rel, lines.joined(separator: "\n") + "\n")
    }
}

/// ISO timestamp `sec` seconds after 2026-12-01T12:00:00Z.
func ts(_ sec: Double) -> String {
    let base = 1_796_126_400.0 // 2026-12-01T12:00:00Z
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date(timeIntervalSince1970: base + sec))
}
let base: Double = 1_796_126_400.0

func userPrompt(_ t: Double, cwd: String = "/tmp/repo") -> [String: Any] {
    ["type": "user", "timestamp": ts(t), "cwd": cwd, "sessionId": "S1",
     "message": ["role": "user", "content": "hello"]]
}

func assistant(_ t: Double, id: String, input: Int = 2, cacheRead: Int = 0, cacheWrite: Int = 0,
               output: Int = 10, content: [[String: Any]] = []) -> [String: Any] {
    ["type": "assistant", "timestamp": ts(t), "sessionId": "S1",
     "message": ["id": id, "role": "assistant", "model": "claude-opus-5-5", "content": content,
                 "usage": ["input_tokens": input, "cache_read_input_tokens": cacheRead,
                           "cache_creation_input_tokens": cacheWrite, "output_tokens": output,
                           "future_field": ["x": 1]]]]
}

func bashToolUse(_ toolUseId: String, command: String) -> [String: Any] {
    ["type": "tool_use", "id": toolUseId, "name": "Bash",
     "input": ["command": command, "description": "d", "run_in_background": true]]
}

func bgResult(_ t: Double, toolUseId: String, taskId: String, outputPath: String? = nil) -> [String: Any] {
    var tr: [String: Any] = ["stdout": "", "stderr": "", "backgroundTaskId": taskId, "timedOutAfterMs": 60000]
    if let outputPath { tr["backgroundOutputPath"] = outputPath }
    return ["type": "user", "timestamp": ts(t), "sessionId": "S1",
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": toolUseId, "content": "started"]]],
            "toolUseResult": tr]
}

func notification(_ t: Double, taskId: String, status: String, kind: String = "queue-operation") -> [String: Any] {
    let body = "<task-notification>\n<task-id>\(taskId)</task-id>\n<tool-use-id>x</tool-use-id>\n<output-file>/tmp/o</output-file>\n<status>\(status)</status>\n<summary>s</summary></task-notification>"
    if kind == "attachment" { // the genuine shape: a queued task-notification command
        return ["type": "attachment", "timestamp": ts(t), "sessionId": "S1",
                "attachment": ["type": "queued_command", "commandMode": "task-notification", "prompt": body]]
    }
    return ["type": kind, "operation": "enqueue", "timestamp": ts(t), "sessionId": "S1", "content": body]
}
