import XCTest
@testable import LightNoteCore

final class MoveAlignmentTests: XCTestCase {
    private let source = CGRect(x: 50, y: 50, width: 100, height: 50)
    private let minimum = CGSize(width: -50, height: -50)

    func testGridLineAxesAndShortSegments() throws {
        let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: 20, scale: 1))
        let (a, b) = grid.line(from: CGPoint(x: 23, y: 29), to: CGPoint(x: 97, y: 44))
        XCTAssertEqual(a, CGPoint(x: 20, y: 29))
        XCTAssertEqual(b, CGPoint(x: 100, y: 40))
        let start = CGPoint(x: 39, y: 39), end = CGPoint(x: 42, y: 41)
        let short = grid.line(from: start, to: end)
        XCTAssertEqual(short.0, start)
        XCTAssertEqual(short.1, end)
        XCTAssertNil(GridSnap(paper: .blank, spacing: 20, scale: 1))
        XCTAssertNil(GridSnap(paper: .grid, spacing: 0, scale: 1))
        XCTAssertNil(GridSnap(paper: .grid, spacing: 20, scale: 0))
    }

    func testRectangleSnapsAxesIndependentlyAndPreservesThinEdges() throws {
        let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: 20, scale: 1))
        let reverse = grid.rectangle(from: CGPoint(x: 163, y: 131), to: CGPoint(x: 71, y: 43), square: false)
        XCTAssertEqual(reverse.0, CGPoint(x: 160, y: 131))
        XCTAssertEqual(reverse.1, CGPoint(x: 71, y: 40))
        let narrow = grid.rectangle(from: CGPoint(x: 38, y: 22), to: CGPoint(x: 42, y: 83), square: false)
        XCTAssertEqual(narrow.0, CGPoint(x: 40, y: 20))
        XCTAssertEqual(narrow.1, CGPoint(x: 44, y: 80))
        let flat = grid.rectangle(from: CGPoint(x: 123, y: 81), to: CGPoint(x: 58, y: 78), square: false)
        XCTAssertEqual(flat.0, CGPoint(x: 120, y: 80))
        XCTAssertEqual(flat.1, CGPoint(x: 60, y: 77))
    }

    func testGridSquareKeepsDragDirectionAndScaledSnapRadius() throws {
        let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: 30, scale: 2))
        let square = grid.rectangle(from: CGPoint(x: 121, y: 121), to: CGPoint(x: 119, y: 62), square: true)
        XCTAssertEqual(square.0, CGPoint(x: 120, y: 120))
        XCTAssertEqual(square.1, CGPoint(x: 60, y: 60))
        let small = grid.rectangle(from: CGPoint(x: 59, y: 59), to: CGPoint(x: 61, y: 60), square: true)
        XCTAssertEqual(small.0, CGPoint(x: 60, y: 60))
        XCTAssertEqual(small.1, CGPoint(x: 62, y: 62))
        let free = grid.rectangle(from: CGPoint(x: 33, y: 33), to: CGPoint(x: 93, y: 123), square: false)
        XCTAssertEqual(free.0, CGPoint(x: 33, y: 33))
        XCTAssertEqual(free.1, CGPoint(x: 93, y: 123))
    }

    func testFirstCornerStaysAtPreviewFromPressThroughDirectionChanges() throws {
        let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: 20, scale: 1))
        let start = CGPoint(x: 38, y: 62)
        let preview = grid.snap(start)
        XCTAssertEqual(preview, CGPoint(x: 40, y: 60))
        for square in [false, true] {
            for end in [start, CGPoint(x: 39, y: 61), CGPoint(x: 40, y: 60),
                        CGPoint(x: 37, y: 63), CGPoint(x: 43, y: 162), CGPoint(x: 122, y: 59)] {
                let (a, b) = grid.rectangle(from: start, to: end, square: square)
                XCTAssertEqual(a, preview)
                if start == end {
                    XCTAssertEqual(b, preview)
                } else {
                    XCTAssertGreaterThan((b.x - a.x) * (end.x - start.x), 0)
                    XCTAssertGreaterThan((b.y - a.y) * (end.y - start.y), 0)
                    if square { XCTAssertEqual(abs(b.x - a.x), abs(b.y - a.y)) }
                }
            }
        }
    }

    func testGridSpacingZoomAndFreeSpace() throws {
        for spacing: CGFloat in [10, 15, 20, 25, 40] {
            for scale: CGFloat in [0.25, 0.5, 1, 2, 4] {
                let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: spacing, scale: scale))
                let line = spacing * 103
                let radius = min(5 / scale, spacing * 0.4)
                XCTAssertEqual(grid.coordinate(line + radius), line)
                XCTAssertEqual(grid.coordinate(-line - radius), -line)
                XCTAssertNil(grid.coordinate(line + radius + 0.1))
                XCTAssertNil(grid.coordinate(line + spacing / 2))
            }
        }
    }

    func testGridMoveAndIndependentObjectPriority() throws {
        let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: 20, scale: 1))
        let raw = CGSize(width: 103, height: 48)
        var alignment = MoveAlignment(targets: [])
        func drag(_ bypass: Bool = false) -> CGSize {
            alignment.offset(for: source, proposed: raw, minimum: minimum, scale: 1, bypass: bypass, grid: grid)
        }
        XCTAssertEqual(drag(), CGSize(width: 100, height: 50))
        XCTAssertEqual(alignment.guides.map(\.start), [CGPoint(x: 200, y: 100), CGPoint(x: 150, y: 100)])
        XCTAssertEqual(drag(true), raw)
        XCTAssertTrue(alignment.guides.isEmpty)
        alignment = MoveAlignment(targets: [CGRect(x: 182, y: 600, width: 50, height: 30)])
        XCTAssertEqual(drag(), CGSize(width: 107, height: 50))
        XCTAssertEqual(alignment.guides.first?.end, CGPoint(x: 207, y: 630))
        XCTAssertEqual(alignment.guides.last?.start.y, 100)
    }

    func testMoveOnGridUsesCenterlineOfThickInk() throws {
        let grid = try XCTUnwrap(GridSnap(paper: .grid, spacing: 20, scale: 1))
        var alignment = MoveAlignment(targets: [])
        let shaft = CGRect(x: 20, y: 40, width: 100, height: 0)
        let delta = alignment.offset(for: shaft.insetBy(dx: -4, dy: -4), proposed: CGSize(width: 43, height: 37),
                                     minimum: .zero, scale: 1, bypass: false, grid: grid, gridSource: shaft)
        XCTAssertEqual(delta, CGSize(width: 40, height: 40))
        XCTAssertEqual(alignment.guides.count, 2)
    }

    func testIndependentCenterAndCornerMatches() {
        var alignment = MoveAlignment(targets: [
            CGRect(x: 260, y: 500, width: 80, height: 80),
            CGRect(x: 0, y: 250, width: 70, height: 80)
        ])
        let delta = alignment.offset(for: source, proposed: CGSize(width: 204, height: 147),
                                     minimum: minimum, scale: 1, bypass: false)
        XCTAssertEqual(delta, CGSize(width: 200, height: 150))
        XCTAssertEqual(alignment.guides, [
            .init(start: CGPoint(x: 300, y: 200), end: CGPoint(x: 300, y: 580)),
            .init(start: CGPoint(x: 0, y: 250), end: CGPoint(x: 350, y: 250))
        ])
    }

    func testZoomAndReleaseDistance() {
        for scale in [CGFloat(0.25), 0.5, 1, 2, 4] {
            var alignment = MoveAlignment(targets: [CGRect(x: 500, y: 600, width: 300, height: 100)])
            func drag(_ distance: CGFloat, option: Bool = false) -> CGFloat {
                alignment.offset(for: source, proposed: CGSize(width: 450 + distance / scale, height: 0),
                                 minimum: minimum, scale: scale, bypass: option).width
            }
            XCTAssertEqual(drag(6), 450 + 6 / scale)
            XCTAssertEqual(drag(5), 450)
            XCTAssertEqual(drag(7), 450)
            XCTAssertEqual(drag(9), 450 + 9 / scale)
            XCTAssertTrue(alignment.guides.isEmpty)
            XCTAssertEqual(drag(3, option: true), 450 + 3 / scale)
            XCTAssertTrue(alignment.guides.isEmpty)
            XCTAssertEqual(drag(3), 450)
        }
    }

    func testClosestTargetAndNoMovementOnClick() {
        var alignment = MoveAlignment(targets: [
            CGRect(x: 454, y: 500, width: 70, height: 70),
            CGRect(x: 449, y: 250, width: 70, height: 70),
            CGRect(x: 449, y: 700, width: 70, height: 70),
            CGRect(x: 53, y: 1000, width: 10, height: 10)
        ])
        XCTAssertEqual(alignment.offset(for: source, proposed: .zero, minimum: minimum, scale: 1, bypass: false), .zero)
        XCTAssertTrue(alignment.guides.isEmpty)
        let delta = alignment.offset(for: source, proposed: CGSize(width: 400, height: 0),
                                     minimum: minimum, scale: 1, bypass: false)
        XCTAssertEqual(delta.width, 399)
        XCTAssertEqual(alignment.guides.first?.end, CGPoint(x: 449, y: 320))
    }

    func testBoundaryClampsWithAndWithoutOption() {
        for bypass in [true, false] {
            var alignment = MoveAlignment(targets: [CGRect(x: -2, y: -3, width: 10, height: 10)])
            let delta = alignment.offset(for: source, proposed: CGSize(width: -60, height: -60),
                                         minimum: minimum, scale: 1, bypass: bypass)
            XCTAssertEqual(delta, minimum)
            XCTAssertTrue(alignment.guides.isEmpty)
        }
    }
}
