import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

/// Every icon on the Projects page says what it means: the shape and colour alone were not clear.
@MainActor @Suite struct IconHelpTests {
    let now = 1_796_400_000.0

    func allRows(_ inv: ProjectInventory, _ r: Report) -> [ProjectItemRow] {
        let ids = ProjectRows.list(inv, report: r).map(\.id)
        return ids.flatMap { ProjectRows.page($0, inv, report: r, now: now) }.flatMap { [$0] + $0.children }
    }

    @Test(arguments: [false, true]) func everyIconHasHelp(quiet: Bool) {
        let inv = SampleProjects.inventory(now: now)
        let r = quiet ? SampleReports.clear(now: now) : SampleReports.attention(now: now)
        let list = ProjectRows.list(inv, report: r)
        #expect(!list.isEmpty)
        for row in list { #expect(!row.iconHelp.isEmpty, "list row \(row.id) (\(row.systemImage))") }
        let rows = allRows(inv, r)
        #expect(rows.count > 10)
        for row in rows { #expect(!row.iconHelp.isEmpty, "row \(row.id) (\(row.systemImage))") }
    }

    @Test func helpMatchesWhatTheIconShows() {
        let inv = SampleProjects.inventory(now: now)
        let r = SampleReports.attention(now: now)
        let rows = allRows(inv, r)
        // Each icon has one meaning: rows with the same icon in the same group never disagree on what it means
        // in a way that contradicts the icon (e.g. a merge icon described as not merged).
        for row in rows where row.systemImage == "arrow.triangle.merge" {
            #expect(row.iconHelp.localizedCaseInsensitiveContains("merged") || row.iconHelp.localizedCaseInsensitiveContains("safe"),
                    "\(row.id): \(row.iconHelp)")
            #expect(!row.iconHelp.localizedCaseInsensitiveContains("not merged"), "\(row.id): \(row.iconHelp)")
        }
        for row in rows where row.systemImage == "doc.badge.ellipsis" {
            #expect(row.iconHelp.localizedCaseInsensitiveContains("uncommitted"), "\(row.id): \(row.iconHelp)")
        }
        for row in rows where row.systemImage == "exclamationmark.bubble" {
            #expect(row.iconHelp.localizedCaseInsensitiveContains("waiting"), "\(row.id): \(row.iconHelp)")
        }
    }
}
