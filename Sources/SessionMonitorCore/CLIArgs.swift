import Foundation

/// Argument rules shared by `ccsd` and its tests.
public enum CLIArgs {
    /// The app's scan window. A cache pruned to anything narrower would make the app's next scan cold.
    public static let appWindowDays = 14.0

    /// A `--days` value: a finite number above 0 and at most 3650, else nil.
    public static func parseDays(_ s: String) -> Double? {
        guard let d = Double(s), d.isFinite, d > 0, d <= 3650 else { return nil }
        return d
    }

    /// Whether a `--cache` run may drop entries that left its window from the shared cache.
    public static func shouldPrune(days: Double) -> Bool { days >= appWindowDays }
}
