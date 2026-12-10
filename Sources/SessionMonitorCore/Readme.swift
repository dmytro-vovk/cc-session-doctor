import Foundation

/// A project's README, read for the window's details pane. Held in memory only: never logged, never cached on disk.
public struct Readme: Sendable, Equatable {
    public var fileName: String
    public var text: String
    /// The file was longer than the cap; `text` ends at the last full line inside it.
    public var truncated: Bool

    public init(fileName: String, text: String, truncated: Bool) {
        self.fileName = fileName; self.text = text; self.truncated = truncated
    }

    public static let maxBytes = 256 * 1024
    /// Lower-cased names, in order of preference.
    static let names = ["readme.md", "readme", "readme.markdown"]

    /// The README directly in `dir` (not in subfolders), names matched ignoring case, in the order
    /// README.md, README, README.markdown. Only a regular file counts (a symlink to one does).
    public static func find(in dir: String) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        for want in names {
            for e in entries.sorted() where e.lowercased() == want {
                let url = base.appendingPathComponent(e)
                let real = url.resolvingSymlinksInPath()
                if (try? real.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return url }
            }
        }
        return nil
    }

    /// Reads at most `maxBytes`; nil when unreadable or blank. Invalid UTF-8 is replaced, not rejected.
    public static func load(at url: URL, maxBytes: Int = maxBytes) -> Readme? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var data: Data
        do { data = try h.read(upToCount: maxBytes + 1) ?? Data() } catch { return nil }
        let truncated = data.count > maxBytes
        if truncated {
            data = Data(data.prefix(maxBytes))
            if let nl = data.lastIndex(of: 0x0A) { data = Data(data[...nl]) }
        }
        let text = String(decoding: data, as: UTF8.self)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Readme(fileName: url.lastPathComponent, text: text, truncated: truncated)
    }

    /// The README of the project folder at `dir`, if it has one.
    public static func load(inProject dir: String) -> Readme? {
        find(in: dir).flatMap { load(at: $0) }
    }
}
