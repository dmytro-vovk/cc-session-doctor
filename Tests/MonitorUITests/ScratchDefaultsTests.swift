import Foundation
import Testing
@testable import MonitorUI

/// `removePersistentDomain` clears a named suite's keys but leaves its `.plist` in
/// `~/Library/Preferences`, so every test run used to leave one file per suite there.
@Suite struct ScratchDefaultsTests {
    private let realPrefs = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences").path

    @Test func valuesWrittenAreReadBack() {
        let scratch = ScratchDefaults()
        defer { scratch.discard() }
        scratch.defaults.set(42, forKey: "k")
        #expect(UserDefaults(suiteName: scratch.suiteName)!.integer(forKey: "k") == 42)
    }

    @Test func nothingIsWrittenToTheRealPreferencesFolder() {
        let scratch = ScratchDefaults()
        scratch.defaults.set(1, forKey: "k")
        scratch.defaults.synchronize()
        #expect(!scratch.suiteName.hasPrefix(realPrefs))
        #expect(!scratch.suiteName.contains("/Library/Preferences"))
        let file = scratch.suiteName + ".plist"
        #expect(FileManager.default.fileExists(atPath: file))
        scratch.discard()
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(!FileManager.default.fileExists(atPath: (scratch.suiteName as NSString).deletingLastPathComponent))
    }

    @Test func discardTwiceIsHarmless() {
        let scratch = ScratchDefaults()
        scratch.defaults.set(1, forKey: "k")
        scratch.defaults.synchronize()
        scratch.discard()
        scratch.discard()
        Thread.sleep(forTimeInterval: 0.5)
        #expect(!FileManager.default.fileExists(atPath: (scratch.suiteName as NSString).deletingLastPathComponent))
    }
}
