import Foundation
import Testing
@testable import MonitorUI

@Suite struct MarkdownTests {
    func flat(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.map {
            switch $0 {
            case .heading(let l, let t): "h\(l):\(String(t.characters))"
            case .paragraph(let t): "p:\(String(t.characters))"
            case .item(let m, let d, let t): "i\(d)\(m):\(String(t.characters))"
            case .code(let s): "code:\(s)"
            case .quote(let t): "q:\(String(t.characters))"
            case .rule: "hr"
            }
        }
    }

    @Test func splitsAReadmeIntoBlocks() {
        let src = """
        <p align="center"><img src="https://x/logo.png"></p>

        # Title #

        Some **bold** text
        continues here.

        - one
        - two
          - nested
        1. first
        - [x] done
        - [ ] todo

        > quoted
        > more

        ```swift
        let x = 1

        ```
        ---
        Setext
        ======
        | a | b |
        |---|---|
        | 1 | 2 |
        """
        #expect(flat(MarkdownBlocks.parse(src)) == [
            "h1:Title", "p:Some bold text continues here.", "i0•:one", "i0•:two", "i1•:nested",
            "i01.:first", "i0☑:done", "i0☐:todo", "q:quoted more", "code:let x = 1", "hr", "h1:Setext",
            "code:| a | b |\n| 1 | 2 |",
        ])
    }

    @Test func aListItemTakesItsContinuationLines() {
        #expect(flat(MarkdownBlocks.parse("- first line\n  second line\n\nafter")) == ["i0•:first line second line", "p:after"])
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        #expect(flat(MarkdownBlocks.parse("```\nabc\n  def")) == ["code:abc\n  def"])
    }

    @Test func imagesBecomeAltTextAndOnlyWebAndMailLinksStayLive() throws {
        let blocks = MarkdownBlocks.parse("![Logo](https://x/l.png) see [docs](https://ex.com/d), [local](docs/x.md), [mail](mailto:a@b.c) <b>x</b> <https://auto.example>")
        guard case .paragraph(let t) = try #require(blocks.first) else { Issue.record("not a paragraph"); return }
        #expect(String(t.characters) == "Logo see docs, local, mail x https://auto.example")
        let links = t.runs.compactMap(\.link)
        #expect(links.contains(URL(string: "https://ex.com/d")!))
        #expect(links.contains(URL(string: "mailto:a@b.c")!))
        #expect(!links.contains { $0.scheme == nil })
        #expect(t.runs.allSatisfy { $0.imageURL == nil })
    }

    @Test func badInlineMarkdownFallsBackToPlainText() {
        #expect(flat(MarkdownBlocks.parse("a [b](")) == ["p:a [b]("])
    }
}

@Suite struct MarkdownReviewFixTests {
    func code(_ b: [MarkdownBlock]) -> [String] { b.compactMap { if case .code(let s) = $0 { s } else { nil } } }

    @Test func aLongerFenceIsClosedOnlyByALongEnoughOne() {
        let b = MarkdownBlocks.parse("````md\n```\ninner\n```\n````\nafter")
        #expect(code(b) == ["```\ninner\n```"])
        #expect(b.count == 2)
    }

    @Test func angleBracketsInsideInlineCodeAreKept() throws {
        guard case .paragraph(let t) = try #require(MarkdownBlocks.parse("use `Vec<T>` and <b>bold</b>").first) else {
            Issue.record("not a paragraph"); return
        }
        #expect(String(t.characters) == "use Vec<T> and bold")
    }
}
