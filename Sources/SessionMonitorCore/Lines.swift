import Foundation

/// A view of one line inside a read buffer. Valid only inside the callback it is passed to.
struct LineView {
    let base: UnsafePointer<UInt8>
    let count: Int
    /// Byte offset of the line's first byte in its file.
    var offset = 0

    func contains(_ needle: StaticString) -> Bool { find(needle, from: 0) != nil }

    /// Whether the line has exactly these bytes at `at`.
    func has(_ needle: StaticString, at: Int) -> Bool {
        let n = needle.utf8CodeUnitCount
        return at >= 0 && at + n <= count && memcmp(base + at, needle.utf8Start, n) == 0
    }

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
    /// Bytes read per `pread` (256 KB: measured as fast as 8 MB on a cold scan with far less memory). Files are read through a buffer, never memory-mapped: a mapped file
    /// that shrinks (Claude Code may rewrite a transcript) raises SIGBUS on the next page touch.
    static let defaultChunk = 256 << 10

    private static func openFile(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(errno == ENOENT ? .fileReadNoSuchFile : .fileReadUnknown) }
        return fd
    }

    /// `pread` retrying on EINTR. Returns bytes read, 0 at end of file, nil on an error.
    private static func readAt(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ n: Int, _ off: Int) -> Int? {
        while true {
            let r = pread(fd, buf, n, off_t(off))
            if r >= 0 { return r }
            if errno != EINTR { return nil }
        }
    }

    /// Streams `[from, limit)` of the file (the whole rest when limit is nil, and never past the
    /// file's end). Every non-empty newline-terminated line goes to `line` (stop by returning false).
    /// A final line without a newline goes to `tail`. Returns the offset just past the last newline
    /// seen and the offset reading stopped at (the file size, unless it shrank mid-read or `limit` cut it).
    @discardableResult
    private static func stream(_ url: URL, from: Int, limit: Int?, chunk: Int,
                               line: (LineView) -> Bool, tail: (LineView) -> Void) throws
        -> (committed: Int, end: Int, size: Int) {
        let fd = try openFile(url)
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw CocoaError(.fileReadUnknown) }
        let size = Int(st.st_size)
        var end = min(size, limit ?? size)
        var pos = min(max(from, 0), end)
        var committed = pos
        var cap = max(chunk, 1)
        var buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
        defer { buf.deallocate() }
        var filled = 0
        var bufStart = pos // file offset of buf[0]
        var readAny = false
        while pos < end {
            if filled == cap { // one line fills the buffer: grow it
                let bigger = UnsafeMutableRawPointer.allocate(byteCount: cap * 2, alignment: 16)
                bigger.copyMemory(from: buf, byteCount: filled)
                buf.deallocate(); buf = bigger; cap *= 2
            }
            let want = min(cap - filled, end - pos)
            guard let n = readAt(fd, buf + filled, want, pos) else {
                if !readAny { throw CocoaError(.fileReadUnknown) }
                end = pos; break
            }
            if n == 0 { end = pos; break } // shorter than it was: stop at what is there
            readAny = true
            filled += n; pos += n
            let p = UnsafePointer(buf.assumingMemoryBound(to: UInt8.self))
            var start = 0
            while start < filled, let nl = memchr(p + start, 0x0A, filled - start) {
                let e = UnsafePointer<UInt8>(nl.assumingMemoryBound(to: UInt8.self)) - p
                if e > start, !line(LineView(base: p + start, count: e - start, offset: bufStart + start)) {
                    return (bufStart + e + 1, pos, size)
                }
                start = e + 1
                committed = bufStart + start
            }
            if start > 0 {
                memmove(buf, buf + start, filled - start)
                filled -= start; bufStart += start
            }
        }
        if filled > 0 {
            tail(LineView(base: UnsafePointer(buf.assumingMemoryBound(to: UInt8.self)), count: filled, offset: bufStart))
        }
        return (committed, end, size)
    }

    /// The line starting at `offset`, or nil if the offset is past the end.
    static func line<T>(in url: URL, at offset: Int, chunk: Int = defaultChunk, _ body: (LineView) -> T?) -> T? {
        guard offset >= 0, let fd = try? openFile(url) else { return nil }
        defer { close(fd) }
        var cap = max(chunk, 1)
        var buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
        defer { buf.deallocate() }
        var filled = 0
        var pos = offset
        while true {
            if filled == cap {
                let bigger = UnsafeMutableRawPointer.allocate(byteCount: cap * 2, alignment: 16)
                bigger.copyMemory(from: buf, byteCount: filled)
                buf.deallocate(); buf = bigger; cap *= 2
            }
            let n = readAt(fd, buf + filled, cap - filled, pos) ?? 0
            let p = UnsafePointer(buf.assumingMemoryBound(to: UInt8.self))
            if n > 0, let nl = memchr(p + filled, 0x0A, n) {
                let e = UnsafePointer<UInt8>(nl.assumingMemoryBound(to: UInt8.self)) - p
                return body(LineView(base: p, count: e, offset: offset))
            }
            filled += n; pos += n
            if n == 0 { // end of file: the rest is the line, if there is any
                return filled > 0 ? body(LineView(base: p, count: filled, offset: offset)) : nil
            }
        }
    }

    /// Reads from byte `from` to the end. Every newline-terminated line goes to `line`; a final
    /// line without a newline (possibly still being written) goes to `tail`. Returns the offset
    /// just past the last newline (where the next read should start) and the file size
    /// (the bytes actually reached, if the file shrank while being read).
    static func read(_ url: URL, from: Int, chunk: Int = defaultChunk, line: (LineView) -> Void,
                     tail: (LineView) -> Void) throws -> (committed: Int, size: Int) {
        let r = try stream(url, from: from, limit: nil, chunk: chunk, line: { line($0); return true }, tail: tail)
        return (r.committed, r.end)
    }

    /// Calls `body` for every non-empty line of the file. Returns the byte count read.
    @discardableResult
    static func forEachLine(_ url: URL, maxBytes: Int? = nil, chunk: Int = defaultChunk,
                            _ body: (LineView) -> Void) throws -> Int {
        try forEachLineWhile(url, maxBytes: maxBytes, chunk: chunk) { body($0); return true }
    }

    /// Like `forEachLine`, but stops as soon as `body` returns false. A final line without a
    /// newline (or cut by `maxBytes`) counts as a line.
    @discardableResult
    static func forEachLineWhile(_ url: URL, maxBytes: Int? = nil, chunk: Int = defaultChunk,
                                 _ body: (LineView) -> Bool) throws -> Int {
        try stream(url, from: 0, limit: maxBytes, chunk: chunk, line: body, tail: { _ = body($0) }).end
    }
}
