import XCTest
@testable import LightNoteCore

final class StrokeSpatialIndexTests: XCTestCase {
    private func line(_ x: CGFloat, _ y: CGFloat, dx: CGFloat = 12, dy: CGFloat = 14) -> InkStroke {
        InkStroke(width: 2, samples: [InkSample(x: x, y: y, time: 0), InkSample(x: x+dx, y: y+dy, time: 1)])
    }

    func testQueriesMatchFullScanIncludingLongStrokesAndCellEdges() {
        var strokes = (0..<800).map { line(CGFloat($0 % 25) * 47 - 300, CGFloat($0 / 25) * 101 - 500) }
        strokes.append(line(-90_000, -80_000, dx: 180_000, dy: 170_000))
        strokes.append(line(128, 256, dx: 0, dy: 0))
        strokes.append(line(122, 222, dx: 800, dy: 25))
        var arrow = line(60, 130, dx: 100, dy: 0)
        arrow.tool = "freeArrow"
        strokes.append(arrow)
        let index = StrokeSpatialIndex(strokes)
        var regions = [CGRect(x: 152, y: 123, width: 1, height: 1),
                       CGRect(x: 128, y: 256, width: 0, height: 0),
                       CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)]
        for i in 0..<120 {
            regions.append(CGRect(x: (i*73)%1500-450, y: (i*83)%3500-600, width: i*3, height: 260))
        }
        for rect in regions {
            let expected = strokes.indices.filter { strokes[$0].bounds.intersects(rect) }
            XCTAssertEqual(index.offsets(in: rect), expected, "\(rect)")
        }
        XCTAssertEqual(index.offsets(in: .null), [])
    }

    func testPreviewCanEnterAndLeaveQueryWithoutChangingOrder() {
        var image = line(10, 10, dx: 90, dy: 130)
        image.tool = "image"
        image = image.imageWithExplicitCorners()
        let strokes = [line(990, 650), image, line(50, 20), line(1000, 650)]
        let index = StrokeSpatialIndex(strokes)
        let selected: Set<UUID> = [image.id, strokes[2].id]
        let from = CGRect(x: 0, y: 0, width: 200, height: 200)
        let to = CGRect(x: 800, y: 480, width: 400, height: 400)
        let transform = CGAffineTransform(translationX: 1000, y: 600).rotated(by: .pi / 4).scaledBy(x: 1.2, y: 0.5)
        XCTAssertEqual(index.offsets(in: from, selected: selected, transform: transform), [])
        XCTAssertEqual(index.offsets(in: to, selected: selected, transform: transform), [0, 1, 2, 3])
        XCTAssertEqual(index.offsets(in: from), [1, 2])
        XCTAssertEqual(index.offsets(in: to), [0, 3])
    }

    func testEditsUndoAndRedoKeepDocumentOffsets() {
        let initial = (0..<20).map { line(CGFloat($0)*140, 100) }
        var note = NoteFile(strokes: initial)
        var index = StrokeSpatialIndex(initial)
        func edit(_ delta: RecoveryDelta) {
            delta.apply(to: &note)
            index.apply(delta, strokes: note.strokes)
            for (offset, stroke) in note.strokes.enumerated() {
                XCTAssertEqual(index[stroke.id]?.offset, offset)
                XCTAssertEqual(index[stroke.id]?.bounds, stroke.bounds)
            }
            for x in stride(from: -100, through: 3500, by: 97) {
                let query = CGRect(x: x, y: 0, width: 210, height: 400)
                XCTAssertEqual(index.offsets(in: query), note.strokes.indices.filter { note.strokes[$0].bounds.intersects(query) })
            }
        }
        let added = line(3100, 125)
        edit(RecoveryDelta(puts: [.init(index: 20, stroke: added)]))
        let erased = [0, 8, 12, 19]
        edit(RecoveryDelta(removed: erased.map { initial[$0].id }))
        XCTAssertNil(index[initial[8].id])
        edit(RecoveryDelta(puts: erased.map { .init(index: $0, stroke: initial[$0]) }))
        var moved = line(3100, 125)
        moved.id = initial[2].id
        edit(RecoveryDelta(puts: [.init(index: 2, stroke: moved)]))
        edit(RecoveryDelta(puts: [.init(index: 2, stroke: initial[2])]))
        edit(RecoveryDelta(removed: [added.id]))
        edit(RecoveryDelta(paper: .blank))
        XCTAssertEqual(note.strokes, initial)
    }
}
