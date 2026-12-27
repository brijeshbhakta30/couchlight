import CouchlightCore
import Testing

@Test func movesThroughAGrid() {
    let grid = KeyboardGrid(rows: [[1, 2, 3], [], [4], [5, 6, 7]])
    var column = 0
    #expect(grid.move(.down, from: nil, column: &column) == 1)
    #expect(grid.move(.left, from: 1, column: &column) == 1)
    #expect(grid.move(.up, from: 1, column: &column) == 1)
    #expect(grid.move(.right, from: 1, column: &column) == 2)
    #expect(grid.move(.right, from: 2, column: &column) == 3)
    #expect(grid.move(.right, from: 3, column: &column) == 3)
    // Through the short row and back out in the same column.
    #expect(grid.move(.down, from: 3, column: &column) == 4)
    #expect(grid.move(.down, from: 4, column: &column) == 7)
    #expect(grid.move(.down, from: 7, column: &column) == 7)
    // Something that has gone from the library.
    #expect(grid.move(.down, from: 99, column: &column) == 1)
    #expect(KeyboardGrid<Int>().move(.down, from: nil, column: &column) == nil)
}
