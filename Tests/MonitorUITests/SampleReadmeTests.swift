import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Snapshots of the Projects view render at once, so the sample project's README is handed to the store
/// instead of read from disk (the sample folders do not exist).
@MainActor @Suite struct SampleReadmeTests {
    let now = 1_796_400_000.0
    let shop = "repo:/Users/me/Projects/shop"

    @Test func aGivenReadmeShowsAtOnceWithoutAReadFromDisk() {
        let store = isolatedStore()
        store.readmeLoader = { _ in Issue.record("read from disk"); return nil }
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        store.showReadme(SampleProjects.readme, forProject: shop)
        #expect(store.readme(for: shop) == .loaded(ReadmeDoc(SampleProjects.readme)))
        #expect(store.readmeTask(forPath: "/Users/me/Projects/shop") == nil)
    }

    @Test func aGivenReadmeForAnUnknownProjectIsIgnored() {
        let store = isolatedStore()
        store.readmeLoader = { _ in nil }
        store.show(SampleReports.attention(now: now), inventory: SampleProjects.inventory(now: now))
        store.showReadme(SampleProjects.readme, forProject: "repo:/nope")
        #expect(store.readme(for: "repo:/nope") == nil)
    }

    @Test func theSampleReadmeHasAHeadingAndText() {
        let doc = ReadmeDoc(SampleProjects.readme)
        #expect(SampleProjects.readme.fileName == "README.md")
        #expect(doc.blocks.count >= 3)
        #expect(!SampleProjects.readme.text.contains("/Users/dv"))
    }
}
