import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct ReadmeTests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("readme-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func write(_ d: URL, _ name: String, _ s: String) throws {
        try s.write(to: d.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    @Test func prefersMarkdownThenPlainThenLongExtensionIgnoringCase() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.markdown", "c")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "README.markdown")
        try write(d, "Readme", "b")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "Readme")
        try write(d, "readme.MD", "a")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "readme.MD")
    }

    @Test func noReadmeAndADirectoryNamedLikeOneIsSkipped() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        #expect(Readme.find(in: d.path) == nil)
        try FileManager.default.createDirectory(at: d.appendingPathComponent("README.md"), withIntermediateDirectories: false)
        #expect(Readme.find(in: d.path) == nil)
        try write(d, "README", "x")
        #expect(Readme.find(in: d.path)?.lastPathComponent == "README")
    }

    @Test func aSymlinkToAFileCounts() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "intro.md", "# Hi\n")
        try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("README.md").path, withDestinationPath: "intro.md")
        #expect(Readme.load(inProject: d.path)?.text == "# Hi\n")
    }

    @Test func missingFolderGivesNothing() {
        #expect(Readme.load(inProject: "/nonexistent-\(UUID().uuidString)") == nil)
    }

    @Test func readsASmallFileWhole() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.md", "# Hi\n\ntext\n")
        #expect(Readme.load(inProject: d.path) == Readme(fileName: "README.md", text: "# Hi\n\ntext\n", truncated: false))
    }

    @Test func anEmptyReadmeCountsAsNone() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.md", "  \n\n")
        #expect(Readme.load(inProject: d.path) == nil)
    }

    @Test func cutsAtTheLastFullLineInsideTheCap() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try write(d, "README.md", "aaaa\nbbbb\ncccc\n")
        let r = try #require(Readme.load(at: d.appendingPathComponent("README.md"), maxBytes: 12))
        #expect(r.text == "aaaa\nbbbb\n")
        #expect(r.truncated)
    }

    @Test func invalidUTF8IsReplacedNotRejected() throws {
        let d = try tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try Data([0x41, 0xFF, 0x42, 0x0A]).write(to: d.appendingPathComponent("README"))
        #expect(Readme.load(inProject: d.path)?.text == "A\u{FFFD}B\n")
    }
}
