import Foundation

public enum ISOTime {
    /// Parses ISO 8601 timestamps as written in transcripts ("2026-12-01T12:00:00.000Z").
    /// Fast path for UTC; anything else goes through ISO8601DateFormatter. Nil if unparseable.
    public static func parse(_ s: String) -> Double? {
        let u = Array(s.utf8)
        if u.count >= 20, u[4] == 45, u[7] == 45, u[10] == 84, u[13] == 58, u[16] == 58, u.last == 90 {
            func num(_ a: Int, _ n: Int) -> Int? {
                var v = 0
                for i in a..<(a + n) {
                    let c = Int(u[i]) - 48
                    guard (0...9).contains(c) else { return nil }
                    v = v * 10 + c
                }
                return v
            }
            if let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
               let h = num(11, 2), let mi = num(14, 2), let se = num(17, 2),
               (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, se < 61 {
                var frac = 0.0
                if u[19] == 46 {
                    var scale = 0.1
                    for i in 20..<(u.count - 1) {
                        let c = Int(u[i]) - 48
                        guard (0...9).contains(c) else { return slow(s) }
                        frac += Double(c) * scale
                        scale /= 10
                    }
                } else if u.count != 20 {
                    return slow(s)
                }
                return Double(daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se) + frac
            }
        }
        return slow(s)
    }

    private static func slow(_ s: String) -> Double? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)?.timeIntervalSince1970
    }

    /// Days since 1970-01-01 (Howard Hinnant's algorithm).
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    public static func format(_ t: Double) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}
