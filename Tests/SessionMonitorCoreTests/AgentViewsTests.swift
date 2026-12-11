import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct JSONValueTests {
    @Test func encodesCompactSortedUnescaped() {
        let j = JSON.object(["b": .number(3), "a": .null, "c": .string("x/y")])
        #expect(j.encoded() == #"{"a":null,"b":3,"c":"x/y"}"#)
    }
    @Test func encodesFractionsAndEscapes() {
        #expect(JSON.number(1.5).encoded() == "1.5")
        #expect(JSON.number(.nan).encoded() == "null")
        #expect(JSON.string("a\"b\\c\n\u{01}").encoded() == #""a\"b\\c\n\u0001""#)
    }
    @Test func parsesAndAccesses() {
        #expect(JSON.parse(#"{"id":1,"m":"x"}"#)?["m"]?.stringValue == "x")
        #expect(JSON.parse(#"{"id":1}"#)?["id"]?.doubleValue == 1)
        #expect(JSON.parse(#"{"t":true}"#)?["t"]?.boolValue == true)
        #expect(JSON.parse(#"{"n":1}"#)?["n"]?.boolValue == nil)
        #expect(JSON.parse("nope") == nil)
    }
    @Test func roundTripsNested() {
        let j = JSON.object(["a": .array([.number(1), .array([.string("x"), .null, .bool(false)]), .object(["k": .bool(true)])])])
        #expect(JSON.parse(j.encoded()) == j)
        let d = try? JSONEncoder().encode(j)
        #expect(d.flatMap { try? JSONDecoder().decode(JSON.self, from: $0) } == j)
    }
    @Test func optionalInitsMapNilToNull() {
        #expect(JSON(nil as String?) == .null)
        #expect(JSON(nil as Int?) == .null)
        #expect(JSON(nil as Int64?) == .null)
        #expect(JSON(nil as Double?) == .null)
        #expect(JSON(3 as Int?).encoded() == "3")
        #expect(JSON("s" as String?) == .string("s"))
    }
}
