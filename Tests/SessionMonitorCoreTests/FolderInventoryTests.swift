import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct FolderInventoryTests {
    @Test func everyFolderIsListedAndSized() throws {
        let d = try TempDir()
        let live = d.path("repo")
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        try d.writeJSONL("projects/-repo/S1.jsonl", [userPrompt(0, cwd: live.path)])
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])
        #expect(inv.count == 1)
        #expect(inv[0].sizeBytes > 0)
        #expect(inv[0].sessions.map(\.cwdState) == [.exists])
        #expect(!inv[0].removableWhole)
    }

    @Test func goneFolderIsRemovableOnlyWhenEveryFileIsGone() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-gone/S1.jsonl", [userPrompt(0, cwd: d.path("gone-a").path)])
        try d.writeJSONL("projects/-gone/S2.jsonl", [userPrompt(0, cwd: d.path("gone-b").path)])
        #expect(TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])[0].removableWhole)
        // One session in the same folder still points at an existing folder.
        try FileManager.default.createDirectory(at: d.path("here"), withIntermediateDirectories: true)
        try d.writeJSONL("projects/-gone/S3.jsonl", [userPrompt(0, cwd: d.path("here").path)])
        #expect(!TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])[0].removableWhole)
    }

    @Test func unknownCwdOrMemoryBlocksWholeRemoval() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-g1/S1.jsonl", [userPrompt(0, cwd: d.path("gone").path)])
        try d.writeJSONL("projects/-g1/S2.jsonl", [["type": "summary"]]) // no cwd anywhere
        try d.writeJSONL("projects/-g2/S3.jsonl", [userPrompt(0, cwd: d.path("gone2").path)])
        try d.write("projects/-g2/memory/MEMORY.md", "x")
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])
        #expect(inv.first { $0.name == "-g1" }?.removableWhole == false)
        let g2 = try #require(inv.first { $0.name == "-g2" })
        #expect(g2.hasMemory && !g2.removableWhole)
    }

    @Test func knownCwdIsUsedWithoutReading() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-x/S1.jsonl", [["type": "summary"]])
        let f = d.path("projects/-x/S1.jsonl").path
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [f: "/nowhere/at/all"])
        #expect(inv[0].sessions[0].cwd == "/nowhere/at/all")
    }

    @Test func sameIdInTwoFoldersKeepsEachFilesCwd() throws {
        let d = try TempDir()
        let here = d.path("here")
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
        try d.writeJSONL("projects/-a/S1.jsonl", [userPrompt(0, cwd: here.path)])
        try d.writeJSONL("projects/-b/S1.jsonl", [userPrompt(0, cwd: d.path("gone").path)])
        let known = [d.path("projects/-b/S1.jsonl").path: d.path("gone").path]
        let inv = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: known)
        let a = try #require(inv.first { $0.name == "-a" }), b = try #require(inv.first { $0.name == "-b" })
        #expect(a.sessions[0].cwd == here.path)
        #expect(b.sessions[0].cwd == d.path("gone").path)
        #expect(!a.removableWhole)
        #expect(b.removableWhole)
    }

    @Test func sessionBytesIncludeItsFolder() throws {
        let d = try TempDir()
        try d.writeJSONL("projects/-x/S1.jsonl", [userPrompt(0)])
        try d.write("projects/-x/S1/subagents/agent-a.jsonl", String(repeating: "x", count: 10_000))
        let s = TranscriptFolders.inventory(projectsRoot: d.path("projects"), knownCwds: [:])[0].sessions[0]
        #expect(s.bytes >= 10_000)
    }
}
