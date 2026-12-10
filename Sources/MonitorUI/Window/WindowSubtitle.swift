/// The window's subtitle: the section summary, how old the shown full scan is while a new one runs, and when the
/// last fast scan finished. Status text, so it sits under the title rather than in the toolbar's glass controls.
enum WindowSubtitle {
    static func text(summary: String?, scanAge: String?, updatedAgo: String?) -> String {
        [summary.flatMap { $0.isEmpty ? nil : $0 },
         scanAge.map { "as of \($0) ago" },
         updatedAgo.map { "updated \($0) ago" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
