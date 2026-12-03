import Foundation

/// A view of one line inside a memory-mapped file. Valid only inside `forEachLine`.
struct LineView {
    let base: UnsafePointer<UInt8>
    let count: Int
    /// Byte offset of the line's first byte in its file.
    var offset = 0

    func contains(_ needle: StaticString) -> Bool { find(needle, from: 0) != nil }

    func find(_ needle: StaticString, from: Int) -> Int? {
        guard from < count else { return nil }
        let r = memmem(base + from, count - from, needle.utf8Start, needle.utf8CodeUnitCount)
        guard let r else { return nil }
        return UnsafePointer<UInt8>(r.assumingMemoryBound(to: UInt8.self)) - base
    }

    /// The raw JSON string value following `key` (e.g. `"timestamp":"`), up to the next quote.
    /// Returns nil when the value contains an escape, so callers fall back to a full parse.
    func rawString(after key: StaticString, from: Int = 0) -> String? {
        guard let k = find(key, from: from) else { return nil }
        let start = k + key.utf8CodeUnitCount
        var i = start
        while i < count {
            let c = base[i]
            if c == UInt8(ascii: "\"") { break }
            if c == UInt8(ascii: "\\") { return nil }
            i += 1
        }
        guard i < count else { return nil }
        return String(decoding: UnsafeBufferPointer(start: base + start, count: i - start), as: UTF8.self)
    }

    func json() -> [String: Any]? {
        let d = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: count, deallocator: .none)
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    var string: String { String(decoding: UnsafeBufferPointer(start: base, count: count), as: UTF8.self) }
}

enum Lines {
    /// The line starting at `offset`, or nil if the offset is past the end.
    static func line<T>(in url: URL, at offset: Int, _ body: (LineView) -> T?) -> T? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), offset >= 0, offset < data.count else {
            return nil
        }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> T? in
            guard let p = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let rest = data.count - offset
            let end = memchr(p + offset, 0x0A, rest).map {
                UnsafePointer<UInt8>($0.assumingMemoryBound(to: UInt8.self)) - p
            } ?? data.count
            return body(LineView(base: p + offset, count: end - offset, offset: offset))
        }
    }

    /// Reads from byte `from` to the end. Every newline-terminated line goes to `line`; a final
    /// line without a newline (possibly still being written) goes to `tail`. Returns the offset
    /// just past the last newline (where the next read should start) and the file size.
    static func read(_ url: URL, from: Int, line: (LineView) -> Void, tail: (LineView) -> Void) throws
        -> (committed: Int, size: Int) {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let total = data.count
        var committed = min(from, total)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let p = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var start = committed
            while start < total {
                guard let nl = memchr(p + start, 0x0A, total - start) else {
                    tail(LineView(base: p + start, count: total - start, offset: start))
                    return
                }
                let end = UnsafePointer<UInt8>(nl.assumingMemoryBound(to: UInt8.self)) - p
                if end > start { line(LineView(base: p + start, count: end - start, offset: start)) }
                start = end + 1
                committed = start
            }
        }
        return (committed, total)
    }

    /// Calls `body` for every non-empty line of the file. Returns the byte count read.
    @discardableResult
    static func forEachLine(_ url: URL, maxBytes: Int? = nil, _ body: (LineView) -> Void) throws -> Int {
        try forEachLineWhile(url, maxBytes: maxBytes) { body($0); return true }
    }

    /// Like `forEachLine`, but stops as soon as `body` returns false.
    @discardableResult
    static func forEachLineWhile(_ url: URL, maxBytes: Int? = nil, _ body: (LineView) -> Bool) throws -> Int {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let total = min(data.count, maxBytes ?? data.count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let p = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var start = 0
            while start < total {
                let rest = total - start
                let nl = memchr(p + start, 0x0A, rest)
                let end = nl.map { UnsafePointer<UInt8>($0.assumingMemoryBound(to: UInt8.self)) - p } ?? total
                if end > start, !body(LineView(base: p + start, count: end - start, offset: start)) { return }
                start = end + 1
            }
        }
        return total
    }
}
