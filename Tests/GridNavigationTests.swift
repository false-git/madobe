import Testing
@testable import Madobe

@Suite("Grid navigation")
struct GridNavigationTests {
    @Test("moves by one cell horizontally and by one row vertically")
    func movesInGrid() {
        #expect(GridNavigation.targetIndex(current: 4, itemCount: 10, columnCount: 3, direction: .left) == 3)
        #expect(GridNavigation.targetIndex(current: 4, itemCount: 10, columnCount: 3, direction: .right) == 5)
        #expect(GridNavigation.targetIndex(current: 4, itemCount: 10, columnCount: 3, direction: .up) == 1)
        #expect(GridNavigation.targetIndex(current: 4, itemCount: 10, columnCount: 3, direction: .down) == 7)
    }

    @Test("clamps at the grid edges")
    func clampsAtEdges() {
        #expect(GridNavigation.targetIndex(current: 0, itemCount: 10, columnCount: 3, direction: .left) == 0)
        #expect(GridNavigation.targetIndex(current: 0, itemCount: 10, columnCount: 3, direction: .up) == 0)
        #expect(GridNavigation.targetIndex(current: 9, itemCount: 10, columnCount: 3, direction: .right) == 9)
        #expect(GridNavigation.targetIndex(current: 9, itemCount: 10, columnCount: 3, direction: .down) == 9)
    }

    @Test("selects an edge when nothing is selected")
    func startsFromEdge() {
        #expect(GridNavigation.targetIndex(current: nil, itemCount: 10, columnCount: 3, direction: .right) == 0)
        #expect(GridNavigation.targetIndex(current: nil, itemCount: 10, columnCount: 3, direction: .down) == 0)
        #expect(GridNavigation.targetIndex(current: nil, itemCount: 10, columnCount: 3, direction: .left) == 9)
        #expect(GridNavigation.targetIndex(current: nil, itemCount: 10, columnCount: 3, direction: .up) == 9)
    }

    @Test("handles empty lists and invalid column counts")
    func handlesEmptyAndInvalidColumns() {
        #expect(GridNavigation.targetIndex(current: nil, itemCount: 0, columnCount: 3, direction: .right) == nil)
        #expect(GridNavigation.targetIndex(current: 2, itemCount: 10, columnCount: 0, direction: .up) == 1)
        #expect(GridNavigation.targetIndex(current: 2, itemCount: 10, columnCount: -5, direction: .down) == 3)
    }
}
