import Foundation

public enum SortValue: Comparable, Sendable {
    case number(Double)
    case text(String)
}

/// A table row that can say what to sort by for each of its columns (nil = missing).
public protocol SortableRow {
    associatedtype Column: Hashable & Sendable
    func sortValue(_ column: Column) -> SortValue?
}

/// Sorts by one column. Missing values go last whichever way the column is sorted.
public struct ColumnComparator<Row: SortableRow>: SortComparator {
    public var column: Row.Column
    public var order: SortOrder

    public init(_ column: Row.Column, order: SortOrder = .forward) {
        self.column = column; self.order = order
    }

    public func compare(_ a: Row, _ b: Row) -> ComparisonResult {
        switch (a.sortValue(column), b.sortValue(column)) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (x?, y?):
            if x == y { return .orderedSame }
            let forward: ComparisonResult = x < y ? .orderedAscending : .orderedDescending
            if order == .forward { return forward }
            return forward == .orderedAscending ? .orderedDescending : .orderedAscending
        }
    }
}

/// A row whose displayed strings can be filtered.
public protocol FilterableRow {
    var searchText: [String] { get }
}

extension FilterableRow {
    /// Case-insensitive substring match against the row's displayed strings; "" matches all.
    public func matches(_ filter: String) -> Bool {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty || searchText.contains { $0.localizedCaseInsensitiveContains(f) }
    }
}

public struct Chip: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var count: Int
    public init(id: String, title: String, count: Int) { self.id = id; self.title = title; self.count = count }
}

/// A row that belongs to some chips. "all" holds every row.
public protocol ChipRow {
    func inChip(_ id: String) -> Bool
}

extension ChipRow {
    public func shown(in chip: String) -> Bool { chip == "all" || inChip(chip) }
}
