import Foundation
import SessionMonitorCore

/// The popover's first line. Counts only sessions waiting on you and stuck tasks (the same
/// two numbers as the menu bar badge); optional rows never change it.
public struct StatusLine: Equatable {
    public enum Level: Equatable { case loading, clear, waiting, stuck }
    public var level: Level
    public var title: String
    public var subtitle: String?

    public init(level: Level, title: String, subtitle: String?) {
        self.level = level; self.title = title; self.subtitle = subtitle
    }

    public init(_ r: Report?) {
        guard let r else {
            self.init(level: .loading, title: "Scanning transcripts…", subtitle: nil)
            return
        }
        let waiting = r.needsYou.filter { $0.status == "waiting" }.count
        let stuck = r.backgroundTasks.filter { $0.state == .stuck }.count
        let live = r.live.count
        let lives = Fmt.plural(live, "live session")
        if waiting == 0 && stuck == 0 {
            self.init(level: .clear, title: "All clear",
                      subtitle: live == 0 ? "No live sessions" : "\(lives), nothing needs you")
            return
        }
        let parts = [waiting > 0 ? "\(waiting) waiting" : nil, stuck > 0 ? "\(stuck) stuck" : nil].compactMap { $0 }
        self.init(level: stuck > 0 ? .stuck : .waiting, title: parts.joined(separator: " · "), subtitle: lives)
    }
}
