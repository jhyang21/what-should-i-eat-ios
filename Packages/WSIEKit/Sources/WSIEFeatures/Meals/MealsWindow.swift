/// How many rows of one Meals list are built: one page when the sheet
/// opens, a page more each time the last built row comes on screen
/// (docs/app-spec.md, 2.2). The rows sit in a plain stack, since text in a
/// lazy one fails the tour's Dynamic Type audit (DesignDoc.md, section 6).
nonisolated struct MealsWindow {
    /// More than the tallest phone shows at once, so the last built row
    /// starts off screen (app-spec 2.2 has the sum).
    static let rowsPerPage = 20

    private var rowLimit = rowsPerPage

    func built<Row>(_ rows: [Row]) -> ArraySlice<Row> {
        rows.prefix(rowLimit)
    }

    /// Whether `row` is the last one built and more rows wait after it.
    func isCut<Row: Identifiable>(after row: Row, in rows: [Row]) -> Bool {
        rows.count > rowLimit && rows[rowLimit - 1].id == row.id
    }

    mutating func grow(toFit count: Int) {
        rowLimit += Self.rowsPerPage
        clamp(toFit: count)
    }

    /// Keeps the rows reached, and no more than there are; never under a
    /// page.
    mutating func clamp(toFit count: Int) {
        rowLimit = count < Self.rowsPerPage ? Self.rowsPerPage : min(rowLimit, count)
    }
}
