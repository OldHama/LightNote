import XCTest
@testable import LightNoteCore

final class InkResizeTests: XCTestCase {
    private let line = InkStroke(color: .blue, width: 2, samples: [
        InkSample(x: 20, y: 40, time: 1, pressure: 0.25),
        InkSample(x: 80, y: 40, time: 2, pressure: 0.8)
    ])

    func testProportionalResizePreservesStyleAndScalesEraserHitArea() throws {
        let transform = CGAffineTransform(a: 3, b: 0, c: 0, d: 3, tx: -20, ty: -40)
        let enlarged = line.transformed(using: transform, resizing: true)
        XCTAssertEqual(enlarged.width, 6)
        XCTAssertEqual(enlarged.samples.map(\.point), [CGPoint(x: 40, y: 80), CGPoint(x: 220, y: 80)])
        let near = CGPoint(x: 100, y: 82.9), far = CGPoint(x: 100, y: 83.1)
        XCTAssertTrue(enlarged.intersectsEraser(from: near, to: near, radius: 0))
        XCTAssertFalse(enlarged.intersectsEraser(from: far, to: far, radius: 0))
        let saved = try NoteFile.decode(NoteFile(strokes: [enlarged]).encoded())
        XCTAssertEqual(saved.strokes, [enlarged])
        let smaller = enlarged.transformed(using: CGAffineTransform(scaleX: 0.5, y: 0.5), resizing: true)
        XCTAssertEqual(smaller.width, 3)
        XCTAssertEqual(smaller.id, line.id)
        XCTAssertEqual(smaller.color, line.color)
        XCTAssertEqual(smaller.samples.map(\.time), line.samples.map(\.time))
        XCTAssertEqual(smaller.samples.map(\.pressure), line.samples.map(\.pressure))
    }

    func testSideResizeUsesBothAxesAndRespectsFileLimits() throws {
        for (x, y, expected): (CGFloat, CGFloat, Double) in [
            (4, 1, 4), (1, 4, 4), (0.25, 1, 1), (1, 0.25, 1), (2, 0.5, 2),
            (0.001, 0.001, 0.1), (80, 80, 100)
        ] {
            let transform = CGAffineTransform(scaleX: x, y: y)
            let resized = line.transformed(using: transform, resizing: true)
            XCTAssertEqual(resized.width, expected, accuracy: 1e-9)
            XCTAssertEqual(resized.width, line.resizedWidth(using: transform))
            let preview = line.resizedBounds(line.bounds, using: transform)
            XCTAssertEqual(preview.minX, resized.bounds.minX, accuracy: 1e-8)
            XCTAssertEqual(preview.maxY, resized.bounds.maxY, accuracy: 1e-8)
            XCTAssertNoThrow(try NoteFile(strokes: [resized]).validate())
        }
        var image = line
        image.tool = "image"
        XCTAssertEqual(image.transformed(using: CGAffineTransform(scaleX: 8, y: 8), resizing: true).width, image.width)
    }

    func testFreeArrowWingsFollowResizeCopyRotationAndReopen() throws {
        var arrow = line
        arrow.tool = "freeArrow"
        arrow.samples.append(InkSample(x: 82, y: 43, time: 3))
        let head = arrow.freeArrowHead
        let resize = CGAffineTransform(a: 2, b: 0, c: 0, d: 0.5, tx: 70, ty: 50)
        let rotation = CGAffineTransform(rotationAngle: .pi / 3)
        let offset = CGSize(width: 7, height: 9)
        let changed = arrow.transformed(using: resize, resizing: true)
            .copied(offset: offset).transformed(using: rotation, resizing: false)
        let saved = try NoteFile.decode(NoteFile(strokes: [changed]).encoded()).strokes[0]
        XCTAssertEqual(saved.width, 2)
        XCTAssertEqual(saved.freeArrowHead.count, 3)
        for (point, wing) in zip(head, saved.freeArrowHead) {
            let p = point.applying(resize)
            let expected = CGPoint(x: p.x + offset.width, y: p.y + offset.height).applying(rotation)
            XCTAssertEqual(wing.x, expected.x, accuracy: 1e-8)
            XCTAssertEqual(wing.y, expected.y, accuracy: 1e-8)
        }
    }

    func testSideDragIncludesThickenedInkInPartialRedraw() {
        var thick = line
        thick.width = 8
        let index = StrokeSpatialIndex([thick])
        let transform = CGAffineTransform(scaleX: 9, y: 1)
        let newlyCovered = CGRect(x: 400, y: 50, width: 1, height: 1)
        XCTAssertTrue(thick.transformed(using: transform, resizing: true).bounds.intersects(newlyCovered))
        XCTAssertEqual(index.offsets(in: newlyCovered, selected: [thick.id], transform: transform,
                                     resizing: [thick]), [0])
    }
}
