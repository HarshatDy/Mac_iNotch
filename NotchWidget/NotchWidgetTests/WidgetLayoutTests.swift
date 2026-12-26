import XCTest
@testable import Notcheee

final class WidgetLayoutTests: XCTestCase {
    private func assertValid(_ widgets: [PlacedWidget], file: StaticString = #filePath, line: UInt = #line) {
        let (frames, overflow) = WidgetLayout.place(widgets)
        XCTAssertTrue(overflow.isEmpty, "widgets don't fit", file: file, line: line)
        var seen = Set<Cell>()
        for f in frames {
            for r in f.row..<(f.row + f.rows) {
                for c in f.col..<(f.col + f.cols) {
                    XCTAssertTrue(c < WidgetLayout.columns && r < WidgetLayout.rows, "off the grid", file: file, line: line)
                    XCTAssertTrue(seen.insert(Cell(col: c, row: r)).inserted, "overlap at \(c),\(r)", file: file, line: line)
                }
            }
        }
    }

    func testDefaultLayoutFillsTheGrid() {
        assertValid(WidgetLayout.defaults)
        XCTAssertTrue(WidgetLayout.freeCells(WidgetLayout.place(WidgetLayout.defaults).frames).isEmpty)
    }

    func testOverfullLayoutReportsOverflowInsteadOfOverlapping() {
        let four = (0..<4).map { _ in PlacedWidget(kind: .today, size: .full) }
        let (frames, overflow) = WidgetLayout.place(four)
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(overflow.count, 1)
    }

    func testMovingOntoAnotherWidgetSwapsThem() throws {
        let widgets = WidgetLayout.pinned(WidgetLayout.defaults)
        let upNext = widgets[2], brainDump = widgets[3]
        let target = Cell(col: brainDump.col!, row: brainDump.row!)
        let moved = try XCTUnwrap(WidgetLayout.apply(widgets, upNext.id, at: target, size: .small))
        assertValid(moved)
        XCTAssertEqual(moved[2].col, brainDump.col)
        XCTAssertEqual(moved[3].col, upNext.col)
    }

    /// Every widget, to every cell, at every size: either refused or a valid layout.
    func testNoMoveOrResizeEverBreaksTheGrid() {
        let widgets = WidgetLayout.pinned(WidgetLayout.defaults)
        for w in widgets {
            for size in WidgetSize.allCases {
                for row in -1...WidgetLayout.rows {
                    for col in -1...WidgetLayout.columns {
                        guard let next = WidgetLayout.apply(widgets, w.id, at: Cell(col: col, row: row), size: size) else { continue }
                        XCTAssertEqual(next.count, widgets.count)
                        assertValid(next)
                    }
                }
            }
        }
    }

    func testEveryBasketWidgetFitsAnEmptyGrid() {
        for kind in WidgetKind.basket { XCTAssertNotNil(WidgetLayout.fit(kind, covering: nil, in: []), kind.title) }
    }
}
