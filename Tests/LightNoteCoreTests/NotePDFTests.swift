import XCTest
import ImageIO
@testable import LightNoteCore

final class NotePDFTests: XCTestCase {
    private let paper = NotePaper(paper: .blue, grid: .black, spacing: 20)
    private func workFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func fixture(pages: Int = 3) throws -> Data {
        let bytes = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
        var box = CGRect(x: 7, y: 14, width: 400, height: 600)
        let output = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<pages {
            output.beginPDFPage(nil)
            output.setFillColor(InkColor.blue.cgColor)
            output.fill(CGRect(x: 27, y: 534, width: 40, height: 40))
            output.endPDFPage()
        }
        output.closePDF()
        return bytes as Data
    }

    private func pixel(_ page: CGPDFPage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 600, bitsPerComponent: 8, bytesPerRow: 1600,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.drawPDFPage(page)
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { data[(y*400+x)*4 + $0] }
    }

    func testEmbeddedBackgroundReopensWithoutSourceAndExportsInOrder() throws {
        let folder = try workFolder()
        let url = folder.appendingPathComponent("문제집.pdf")
        let bytes = try fixture()
        try bytes.write(to: url)
        var note = try NoteFile.importingPDF(at: url)
        XCTAssertEqual(note.version, 2)
        XCTAssertEqual(note.paperStyle, .blank)
        XCTAssertTrue(note.strokes.isEmpty)
        XCTAssertEqual(note.pdf?.sizes.count, 3)
        try FileManager.default.removeItem(at: url)
        let scale = 1123.0 / 600
        note.strokes = [InkStroke(color: .red, width: 18, samples: [
            InkSample(x: 170 * scale, y: note.pageHeight + 150 * scale, time: 1)
        ])]
        let reopened = try NoteFile.decode(note.encoded())
        XCTAssertEqual(reopened, note)
        XCTAssertEqual(reopened.pdf?.data, bytes)
        try reopened.exportPDF(to: url, style: paper)
        let output = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(output.numberOfPages, 3)
        for number in 1...3 {
            let page = try XCTUnwrap(output.page(at: number))
            XCTAssertEqual(page.getBoxRect(.mediaBox).size, CGSize(width: 400, height: 600))
            let sourceMark = try pixel(page, 40, 60)
            XCTAssertGreaterThan(sourceMark[2], 180)
            XCTAssertLessThan(sourceMark[0], 85)
            let dot = try pixel(page, 170, 150)
            if number == 2 { XCTAssertLessThan(dot[1], 90) }
            else { XCTAssertGreaterThan(dot[1], 245) }
        }
    }

    func testBlankGridCrossPageAndOverflow() throws {
        let url = try workFolder().appendingPathComponent("note.pdf")
        var note = NoteFile()
        note.pageWidth = 400
        note.pageHeight = 600
        try note.exportPDF(to: url, style: paper)
        let blank = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(blank.numberOfPages, 1)
        let background = try pixel(XCTUnwrap(blank.page(at: 1)), 55, 55)
        XCTAssertLessThan(background[0], 85)
        note.paperStyle = .blank
        note.strokes = [InkStroke(color: .red, width: 6, samples: [
            InkSample(x: 150, y: 560, time: 1), InkSample(x: 150, y: 650, time: 2)
        ]), InkStroke(width: 2, samples: [InkSample(x: 530, y: 700, time: 3)])]
        try note.exportPDF(to: url, style: paper)
        let written = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(written.numberOfPages, 2)
        let first = try XCTUnwrap(written.page(at: 1))
        let second = try XCTUnwrap(written.page(at: 2))
        XCTAssertLessThan(try pixel(first, 150, 595)[1], 90)
        XCTAssertLessThan(try pixel(second, 150, 5)[1], 90)
        XCTAssertGreaterThanOrEqual(second.getBoxRect(.mediaBox).width, 531)
    }

    func testLargeWorkbookAndRecovery() throws {
        let folder = try workFolder()
        let note = try NoteFile(importingPDF: fixture(pages: 120))
        let edited = InkStroke(width: 3, samples: [InkSample(x: 90, y: note.pageHeight * 119 + 80, time: 1)])
        let root = folder.appendingPathComponent("journals")
        let source = folder.appendingPathComponent("long.lightnote")
        let saved = try note.encoded()
        try saved.write(to: source)
        var journal: RecoveryJournal? = try RecoveryJournal(root: root, source: source, baseData: saved)
        try journal?.append(RecoveryDelta(puts: [.init(index: 0, stroke: edited)]))
        journal = nil
        let report = try RecoveryJournal.recoverPending(root: root, destination: folder)
        let recovered = try NoteFile.decode(Data(contentsOf: XCTUnwrap(report.recovered.first)))
        XCTAssertEqual(recovered.pdf, note.pdf)
        XCTAssertEqual(recovered.strokes, [edited])
    }

    func testPastedImageOrientationAndExtraInkPage() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 40,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(InkColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 5, width: 10, height: 5))
        context.setFillColor(InkColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 5))
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        var note = try NoteFile(importingPDF: fixture(pages: 1))
        let scale = note.pageHeight / 600
        var image = InkStroke(samples: [
            InkSample(x: 100 * scale, y: 200 * scale, time: 0),
            InkSample(x: 200 * scale, y: 300 * scale, time: 1)
        ])
        image.tool = "image"
        image.imagePNG = data as Data
        image.locked = true
        note.strokes = [image, InkStroke(samples: [InkSample(x: 100, y: note.pageHeight + 40, time: 1)])]
        let url = try workFolder().appendingPathComponent("pasted.pdf")
        try note.exportPDF(to: url, style: paper)
        let written = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(written.numberOfPages, 2)
        let page = try XCTUnwrap(written.page(at: 1))
        let top = try pixel(page, 150, 225), bottom = try pixel(page, 150, 275)
        XCTAssertGreaterThan(top[0], top[2])
        XCTAssertGreaterThan(bottom[2], bottom[0])
    }

    func testRejectBrokenSourceAndKeepExistingOutputOnFailure() throws {
        XCTAssertThrowsError(try NoteFile(importingPDF: Data("not a document".utf8)))
        var note = NoteFile()
        XCTAssertEqual(try NoteFile.decode(note.encoded()).version, 1)
        note.version = 2
        XCTAssertThrowsError(try note.validate())
        let url = try workFolder().appendingPathComponent("existing.pdf")
        let data = try fixture()
        try data.write(to: url)
        var image = InkStroke(samples: [InkSample(x: 20, y: 30, time: 0), InkSample(x: 80, y: 70, time: 1)])
        image.tool = "image"
        image.imagePNG = Data([137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertThrowsError(try NoteFile(strokes: [image]).exportPDF(to: url, style: paper))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}
