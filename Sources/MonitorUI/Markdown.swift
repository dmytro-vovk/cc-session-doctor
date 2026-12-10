import Foundation

/// One block of a README for the details pane.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: AttributedString)
    /// `marker` is "•", "☐", "☑" or the list number with its dot ("1."); `depth` counts nesting from 0.
    case item(marker: String, depth: Int, text: AttributedString)
    case paragraph(AttributedString)
    case code(String)
    case quote(AttributedString)
    case rule
}

/// A small block parser for READMEs, not full CommonMark: ATX and setext headings, paragraphs, bullet,
/// numbered and task lists, fenced code, quotes, rules; tables are kept as written in a code block.
/// Inline styling (bold, italic, code, links) comes from Foundation's inline-only Markdown. Images become
/// their alt text and HTML tags are dropped, so nothing is ever fetched.
public enum MarkdownBlocks {
    public static func parse(_ src: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var para: [String] = [], quote: [String] = [], table: [String] = []
        var item: (marker: String, depth: Int, lines: [String])?
        var code: [String]?
        var fence: Character = "`"
        var fenceLength = 3

        func flush() {
            if !para.isEmpty { out.append(.paragraph(inline(para.joined(separator: " ")))); para = [] }
            if !quote.isEmpty { out.append(.quote(inline(quote.joined(separator: " ")))); quote = [] }
            if !table.isEmpty { out.append(.code(table.joined(separator: "\n"))); table = [] }
            if let i = item { out.append(.item(marker: i.marker, depth: i.depth, text: inline(i.lines.joined(separator: " ")))); item = nil }
        }
        func endCode(_ lines: [String]) {
            var l = lines
            while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
            out.append(.code(l.joined(separator: "\n")))
        }

        for raw in src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if var c = code {
                if t.count >= fenceLength, t.allSatisfy({ $0 == fence }) { endCode(c); code = nil } else { c.append(raw); code = c }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush(); fence = t.first!; fenceLength = t.prefix { $0 == fence }.count; code = []; continue
            }
            if t.isEmpty { flush(); continue }
            if !quote.isEmpty, !t.hasPrefix(">") { flush() }
            if !table.isEmpty, !t.hasPrefix("|") { flush() }
            if isHTMLLine(t) { continue }
            if let h = atxHeading(t) { flush(); out.append(.heading(level: h.level, text: inline(h.text))); continue }
            if !para.isEmpty, t.allSatisfy({ $0 == "=" }) || t.allSatisfy({ $0 == "-" }) {
                let text = para.joined(separator: " "); para = []
                out.append(.heading(level: t.first == "=" ? 1 : 2, text: inline(text))); continue
            }
            if isRule(t) { flush(); out.append(.rule); continue }
            if t.hasPrefix(">") { if quote.isEmpty { flush() }; quote.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces)); continue }
            if t.hasPrefix("|") {
                if table.isEmpty { flush() }
                if !t.allSatisfy({ "|-: ".contains($0) }) { table.append(t) } // the |---|---| line goes
                continue
            }
            if let li = listItem(raw) { flush(); item = (li.marker, li.depth, [li.text]); continue }
            if item != nil { item!.lines.append(t) } else { para.append(t) }
        }
        if let c = code { endCode(c) }
        flush()
        return out
    }

    static func isHTMLLine(_ t: String) -> Bool {
        t.wholeMatch(of: /<\/?[A-Za-z][A-Za-z0-9]*(\s[^>]*)?\/?>.*/) != nil || t.hasPrefix("<!--")
    }

    static func atxHeading(_ t: String) -> (level: Int, text: String)? {
        guard let m = t.wholeMatch(of: /(#{1,6})\s+(.*?)(\s+#+)?\s*/) else { return nil }
        return (m.output.1.count, String(m.output.2))
    }

    static func isRule(_ t: String) -> Bool {
        let s = t.filter { $0 != " " }
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    static func listItem(_ raw: String) -> (marker: String, depth: Int, text: String)? {
        guard let m = raw.wholeMatch(of: /([ \t]*)([-*+]|\d{1,9}[.)])\s+(.*)/) else { return nil }
        let indent = m.output.1.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        var marker = String(m.output.2)
        var text = String(m.output.3)
        if "-*+".contains(marker) {
            marker = "•"
            if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) }
            else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4) }
        } else {
            marker = String(marker.dropLast()) + "."
        }
        return (marker, min(indent / 2, 4), text)
    }

    /// Inline Markdown of one block. Images become their alt text, HTML tags go, and only http, https and
    /// mailto links stay clickable (a relative link has nothing to open).
    public static func inline(_ s: String) -> AttributedString {
        // Only outside `code spans`: `Vec<T>` must keep its brackets. Odd pieces between backticks are code.
        let text = s.split(separator: "`", omittingEmptySubsequences: false).enumerated().map { i, part in
            guard i.isMultiple(of: 2) else { return String(part) }
            return String(part)
                .replacing(/!\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
                .replacing(/!\[([^\]]*)\]\[[^\]]*\]/) { String($0.output.1) }
                .replacing(/<\/?[A-Za-z][A-Za-z0-9]*(\s[^>]*)?\/?>/) { _ in "" }
        }.joined(separator: "`")
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var a = (try? AttributedString(markdown: text, options: opts)) ?? AttributedString(text)
        let dead = a.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link else { return nil }
            return ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? nil : run.range
        }
        for r in dead { a[r].link = nil }
        for run in a.runs where run.imageURL != nil { a[run.range].imageURL = nil }
        return a
    }
}
