import Foundation

/// Short durations for tables and the CLI ("45s", "10m", "2.0h", "3d").
public enum DurationText {
    /// "–" when unknown, not a number or too large to show; negative (a clock that stepped back) is 0.
    public static func short(_ seconds: Double?) -> String {
        guard let seconds, !seconds.isNaN else { return "–" }
        let s = max(0, seconds)
        if s < 90 { return "\(Int(s))s" }
        if s < 5400 { return "\(Int(s / 60))m" }
        if s < 172_800 { return String(format: "%.1fh", s / 3600) }
        let days = s / 86400
        return days < 1e9 ? "\(Int(days))d" : "–" // infinite or absurd: Int(_:) would trap
    }
}

/// Paths for display with a leading home folder shown as `~`.
public enum PathText {
    /// "?" for a missing or empty path; only a leading home folder (not one inside the path) becomes `~`.
    public static func tilde(_ p: String?, home: String = NSHomeDirectory()) -> String {
        guard let p, !p.isEmpty else { return "?" }
        if p == home { return "~" }
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
}
