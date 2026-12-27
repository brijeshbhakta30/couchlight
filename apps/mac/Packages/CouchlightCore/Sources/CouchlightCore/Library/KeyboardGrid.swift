/// Moves a selection through rows of items with the arrow keys.
public struct KeyboardGrid<ID: Hashable & Sendable>: Equatable, Sendable {
    public enum Direction: Sendable { case up, down, left, right }

    public var rows: [[ID]]

    public init(rows: [[ID]] = []) { self.rows = rows.filter { !$0.isEmpty } }

    public func contains(_ id: ID) -> Bool { rows.contains { $0.contains(id) } }

    /// The next item, or the first one if nothing valid is selected. Stops at the edges.
    /// - Parameter column: where to land in a longer row, so passing a short row does not lose the
    ///   place. Updated by moving sideways.
    public func move(_ direction: Direction, from id: ID?, column: inout Int) -> ID? {
        guard let id, let row = rows.firstIndex(where: { $0.contains(id) }),
            let index = rows[row].firstIndex(of: id)
        else {
            column = 0
            return rows.first?.first
        }
        switch direction {
        case .left, .right:
            column = min(max(index + (direction == .left ? -1 : 1), 0), rows[row].count - 1)
            return rows[row][column]
        case .up, .down:
            let next = row + (direction == .up ? -1 : 1)
            guard rows.indices.contains(next) else { return id }
            return rows[next][min(max(column, 0), rows[next].count - 1)]
        }
    }
}
