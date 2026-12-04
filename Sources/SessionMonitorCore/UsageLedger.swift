import Foundation

/// Token usage of one transcript file, deduplicated by message id, kept small enough to save.
///
/// A message's usage repeats on adjacent lines while it streams (the last counts), and whole messages
/// sometimes come back much later (copied history: on the author's machine 1,460 of 195,000 ids came
/// back after more than 64 other ids). So every id is remembered, as a 64-bit hash, but usage values
/// only for the last `window` ids; older ones are folded into running totals. A folded message whose
/// usage differs on a later repeat keeps its first usage (2 of 195,000 messages measured).
struct UsageLedger: Equatable {
    static let window = 16
    /// Folded cache writes at least this large are kept one by one, so `cacheRebuilds(over:)` is exact
    /// for any threshold from here up (the default is 200K).
    static let bigWriteFloor = 100_000

    struct Recent: Equatable {
        var id: UInt64
        var usage: TokenTotals
    }

    /// Hash of every message id seen, the recent ones included.
    private(set) var seen: Set<UInt64> = []
    /// The last ids with their latest usage, oldest first.
    private(set) var recent: [Recent] = []
    /// Totals of everything not in `recent` (folded ids and usage without an id).
    private(set) var folded = TokenTotals()
    private(set) var foldedTurns = 0
    private(set) var foldedMaxContext = 0
    private(set) var foldedMaxCacheWrite = 0
    private(set) var foldedBigWrites: [Int] = []

    init() {}

    /// FNV-1a: stable across launches (Swift's `Hasher` is seeded per process).
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }

    mutating func add(id: String?, _ u: TokenTotals) {
        guard let id else { fold(u); return }
        let h = Self.hash(id)
        if let i = recent.lastIndex(where: { $0.id == h }) {
            recent[i].usage = u
            return
        }
        // Counted when it was folded.
        guard seen.insert(h).inserted else { return }
        recent.append(Recent(id: h, usage: u))
        if recent.count > Self.window { fold(recent.removeFirst().usage) }
    }

    private mutating func fold(_ u: TokenTotals) {
        folded = folded + u
        foldedTurns += 1
        foldedMaxContext = max(foldedMaxContext, u.context)
        foldedMaxCacheWrite = max(foldedMaxCacheWrite, u.cacheCreation)
        if u.cacheCreation >= Self.bigWriteFloor { foldedBigWrites.append(u.cacheCreation) }
    }

    var turns: Int { foldedTurns + recent.count }
    var tokens: TokenTotals { recent.reduce(folded) { $0 + $1.usage } }
    var maxContext: Int { recent.reduce(foldedMaxContext) { max($0, $1.usage.context) } }
    var maxCacheWrite: Int { recent.reduce(foldedMaxCacheWrite) { max($0, $1.usage.cacheCreation) } }

    /// Requests that wrote more than `threshold` to the cache. Exact for `threshold >= bigWriteFloor - 1`.
    func cacheRebuilds(over threshold: Int) -> Int {
        foldedBigWrites.filter { $0 > threshold }.count + recent.filter { $0.usage.cacheCreation > threshold }.count
    }
}

extension UsageLedger: Codable {
    // Saved packed: a property-list array of ~10^5 numbers is slow and large.
    enum CodingKeys: String, CodingKey { case seen, recentIds, recentUsage, folded, turns, maxContext, maxCacheWrite, bigWrites }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Pack.uints(Array(seen)), forKey: .seen)
        try c.encode(Pack.uints(recent.map(\.id)), forKey: .recentIds)
        try c.encode(Pack.tokens(recent.map(\.usage)), forKey: .recentUsage)
        try c.encode(Pack.tokens([folded]), forKey: .folded)
        try c.encode(foldedTurns, forKey: .turns)
        try c.encode(foldedMaxContext, forKey: .maxContext)
        try c.encode(foldedMaxCacheWrite, forKey: .maxCacheWrite)
        try c.encode(foldedBigWrites, forKey: .bigWrites)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ids = Pack.uints(try c.decode(Data.self, forKey: .recentIds))
        let usage = Pack.tokens(try c.decode(Data.self, forKey: .recentUsage))
        let f = Pack.tokens(try c.decode(Data.self, forKey: .folded))
        guard ids.count == usage.count, ids.count <= Self.window, f.count == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .recentUsage, in: c, debugDescription: "bad usage ledger")
        }
        seen = Set(Pack.uints(try c.decode(Data.self, forKey: .seen)))
        seen.formUnion(ids)
        recent = zip(ids, usage).map { Recent(id: $0, usage: $1) }
        folded = f[0]
        foldedTurns = try c.decode(Int.self, forKey: .turns)
        foldedMaxContext = try c.decode(Int.self, forKey: .maxContext)
        foldedMaxCacheWrite = try c.decode(Int.self, forKey: .maxCacheWrite)
        foldedBigWrites = try c.decode([Int].self, forKey: .bigWrites)
    }
}
