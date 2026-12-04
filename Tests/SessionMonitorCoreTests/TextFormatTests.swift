import Foundation
import Testing
@testable import SessionMonitorCore

/// Formatting shared by the app and the `ccsm` text output (NOTES.md group C).
@Suite struct TextFormatTests {
    @Test func durationIsSafeForAnyValue() {
        #expect(DurationText.short(nil) == "–")
        #expect(DurationText.short(-5) == "0s")
        #expect(DurationText.short(.nan) == "–")
        #expect(DurationText.short(.infinity) == "–")
        #expect(DurationText.short(1e300) == "–")
        #expect(DurationText.short(45) == "45s")
        #expect(DurationText.short(600) == "10m")
        #expect(DurationText.short(7200) == "2.0h")
        #expect(DurationText.short(3 * 86400) == "3d")
    }

    /// Only a leading home folder becomes `~`; an empty or missing path reads as unknown.
    @Test func tildeReplacesOnlyALeadingHome() {
        #expect(PathText.tilde("/Users/me/x", home: "/Users/me") == "~/x")
        #expect(PathText.tilde("/Users/me", home: "/Users/me") == "~")
        #expect(PathText.tilde("/Users/meow/x", home: "/Users/me") == "/Users/meow/x")
        #expect(PathText.tilde("/backup/Users/me/x", home: "/Users/me") == "/backup/Users/me/x")
        #expect(PathText.tilde("", home: "/Users/me") == "?")
        #expect(PathText.tilde(nil, home: "/Users/me") == "?")
    }
}
