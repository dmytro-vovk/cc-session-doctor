import Foundation

/// Outbound links to the project's own pages.
enum AppLinks {
    /// The project site, whose download button points at the latest release.
    /// Everything that leads out of the update check opens this: the popover
    /// row and the notification. Never a URL taken from a response.
    nonisolated static let website = URL(string: "https://ccsessiondoctor.app")!
}
