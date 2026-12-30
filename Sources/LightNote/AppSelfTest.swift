import AppKit
import ImageIO
import SwiftUI
import os

/// In-process native event integration checks. These do not simulate Sidecar hardware.
@MainActor
enum AppSelfTest {
    struct Failure: Error { let message: String }
    /// Same first page at each size. Time actual bitmap drawing without display refresh or file I/O.
    static func benchmarkRendering() throws {
        func time(_ block: () -> Void) -> Double {
            let start = ProcessInfo.processInfo.systemUptime
            block()
            return (ProcessInfo.processInfo.systemUptime - start) * 1000
        }
        for count in [1_000, 50_000] {
            let doc = NoteDocument()
            doc.undoManager?.disableUndoRegistration()
            doc.state.note.strokes = (0..<count).map { i in
                let x = Double(i % 25) * 30 + 14
                let y = Double(i / 25) * 32 + 14
                let samples = (0..<8).map { j in
                    InkSample(x: x + Double(j) * 3, y: y + Double((i+j) % 5) * 2, time: Double(j))
                }
                return InkStroke(color: i.isMultiple(of: 2) ? .blue : .black, width: 2, samples: samples)
            }
            let viewport = CGRect(x: 0, y: 0, width: 760, height: 640)
            let patch = CGRect(x: 320, y: 256, width: 96, height: 96)
            guard let context = CGContext(data: nil, width: 760, height: 640, bitsPerComponent: 8, bytesPerRow: 3040,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure(message: "No bitmap context") }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            var canvas: InkCanvasView!
            func draw(_ rect: CGRect) {
                context.saveGState()
                context.clip(to: rect)
                canvas.draw(rect)
                context.restoreGState()
            }
            let first = time { canvas = InkCanvasView(state: doc.state); draw(viewport) }
            let digest = RecoveryJournal.digest(Data(bytes: context.data!, count: 3040 * 640))
            print("strokes=\(count) setup+first_ms=\(first) pixels=\(digest.base64EncodedString())")
            for (name, rect) in [("viewport", viewport), ("patch", patch)] {
                let times = (0..<41).map { _ in time { draw(rect) } }.sorted()
                print("\(name) median_ms=\(times[20]) p95_ms=\(times[38])")
            }
            doc.close()
        }
    }

    private static func testPartialRedraws() throws {
        let doc = NoteDocument()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.state.note.paperStyle = .blank
        let canvas = InkCanvasView(state: doc.state)
        doc.undoManager?.groupsByEvent = false
        func edit(_ block: () -> Void) {
            doc.undoManager?.beginUndoGrouping()
            block()
            doc.undoManager?.endUndoGrouping()
        }
        // Render two small regions in different cells, without any full redraw.
        func pixels(_ x: CGFloat) -> Data {
            let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let area = CGRect(x: x - 16, y: 112, width: 32, height: 32)
            context.translateBy(x: -area.minX, y: -area.minY)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            canvas.draw(area)
            return Data(bytes: context.data!, count: 128 * 32)
        }
        let blank = pixels(128)
        let dot = InkStroke(color: .blue, width: 8, samples: [InkSample(x: 128, y: 128, time: 0)])
        let line = InkStroke(color: .red, width: 3, samples: [
            InkSample(x: 115, y: 128, time: 0), InkSample(x: 141, y: 128, time: 1)])
        edit { doc.append(dot) }
        let blue = pixels(128)
        edit { doc.append(line) }
        let layered = pixels(128)
        guard blue != blank, layered != blue, pixels(640) == blank else {
            throw Failure(message: "Partial redraw lost inserted strokes")
        }
        edit { doc.moveStrokes(ids: [line.id], by: CGSize(width: 512, height: 0)) }
        guard pixels(128) == blue, pixels(640) != blank else {
            throw Failure(message: "Moved stroke left stale pixels or disappeared")
        }
        doc.undoInk(nil)
        guard pixels(128) == layered, pixels(640) == blank else {
            throw Failure(message: "Undo did not restore cached geometry")
        }
        edit { doc.eraseStrokes(ids: [dot.id]) }
        guard pixels(128) != layered else { throw Failure(message: "Erased dot still rendered") }
        doc.undoInk(nil)
        guard pixels(128) == layered else { throw Failure(message: "Restored object changed paint order") }
        var changed = line
        changed.samples[0].x += 512
        changed.samples[1].x += 512
        var replacement = NoteFile(strokes: [changed])
        replacement.paperStyle = .blank
        try doc.read(from: replacement.encoded(), ofType: "com.lightnote.note")
        guard pixels(128) == blank, pixels(640) != blank else {
            throw Failure(message: "Reload reused a stale path for the same stroke ID")
        }
        print("PARTIAL_REDRAW_TEST_PASSED")
    }

    private static func testPageLabelRedraws() throws {
        let state = NoteState()
        state.note.paperStyle = .blank
        let canvas = InkCanvasView(state: state)
        let scroll = InkScrollView(state: state)
        scroll.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        scroll.documentView = canvas
        canvas.expandWorkspace(to: NSSize(width: 4096, height: state.note.pageHeight * 4))
        let boundary = state.note.pageHeight * 3
        for scale: CGFloat in [0.25, 1, 2.5, 4] {
            scroll.magnification = scale
            let context = CGContext(data: nil, width: 640, height: 48, bitsPerComponent: 8, bytesPerRow: 2560,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.translateBy(x: 0, y: 40)
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: 0, y: -boundary)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            func redraw(_ x: CGFloat, _ width: CGFloat) {
                let region = CGRect(x: x / scale, y: boundary - 8 / scale, width: width / scale, height: 48 / scale)
                scroll.contentView.scroll(to: region.origin)
                context.saveGState()
                context.clip(to: region)
                canvas.draw(region)
                context.restoreGState()
            }
            redraw(0, 640)
            let full = Data(bytes: context.data!, count: context.bytesPerRow * context.height)
            guard full.contains(where: { $0 < 160 }) else { throw Failure(message: "Page label missing") }
            // Simulate newly exposed strips while scrolling back across page 4.
            redraw(560, 80)
            guard canvas.visibleRect.minX > 0, scroll.magnification == scale else {
                throw Failure(message: "Page label test did not scroll at \(scale)x")
            }
            for offset in stride(from: 480, through: 0, by: -80) { redraw(CGFloat(offset), 80) }
            guard canvas.visibleRect.minX == 0,
                  Data(bytes: context.data!, count: full.count) == full else {
                throw Failure(message: "Horizontal scrolling duplicated the page label at \(scale)x")
            }
        }
        print("PAGE_LABEL_REDRAW_PASSED")
    }

    private static func sendMouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat,
                                  _ flags: NSEvent.ModifierFlags, to canvas: InkCanvasView) {
        let point = canvas.convert(CGPoint(x: x, y: y), to: nil)
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
            timestamp: 1, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        switch type {
        case .mouseMoved: canvas.mouseMoved(with: event)
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    private static func sendOptionChange(_ flags: NSEvent.ModifierFlags, to canvas: InkCanvasView) {
        canvas.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero,
            modifierFlags: flags, timestamp: 1, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!)
    }

    private static func testMoveAlignment() throws {
        let doc = NoteDocument()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: InkColor) -> InkStroke {
            InkStroke.shape(.rectangle, from: CGPoint(x: x, y: y), to: CGPoint(x: x+w, y: y+h),
                            constrained: false, color: color, width: 2)!
        }
        var reference = box(230, 380, 140, 60, .black)
        reference.locked = true
        let original = [box(60, 60, 30, 60, .blue), box(110, 60, 30, 60, .blue),
                        reference, box(485, 180, 100, 110, .black)]
        doc.state.note.strokes = original
        let canvas = InkCanvasView(state: doc.state)
        doc.state.selectTool(.selection)
        doc.undoManager?.groupsByEvent = false
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            sendMouse(type, x, y, [], to: canvas)
        }
        mouse(.leftMouseDown, 45, 45)
        mouse(.leftMouseUp, 155, 135)
        mouse(.leftMouseDown, 100, 90)
        mouse(.leftMouseDragged, 297, 238)
        guard canvas.alignmentGuides.count == 2, doc.state.note.strokes == original,
              let lock = canvas.subviews.compactMap({ $0 as? NSButton }).first, lock.frame.midX == 300 else {
            throw Failure(message: "Group snap preview or lock position incorrect")
        }
        sendOptionChange(.option, to: canvas)
        guard canvas.alignmentGuides.isEmpty, lock.frame.midX == 297 else {
            throw Failure(message: "Option did not immediately release alignment")
        }
        sendOptionChange([], to: canvas)
        guard canvas.alignmentGuides.count == 2, lock.frame.midX == 300 else {
            throw Failure(message: "Option release did not restore alignment")
        }
        let area = CGRect(x: 0, y: 0, width: 660, height: 480)
        func snapshot() -> NSBitmapImageRep {
            let bitmap = canvas.bitmapImageRepForCachingDisplay(in: area)!
            canvas.cacheDisplay(in: area, to: bitmap)
            return bitmap
        }
        func pink(_ bitmap: NSBitmapImageRep) -> Bool {
            let x = Int(300 * CGFloat(bitmap.pixelsWide) / area.width)
            let y = Int(330 * CGFloat(bitmap.pixelsHigh) / area.height)
            return (x-2...x+2).contains { column in
                guard let pixel = bitmap.colorAt(x: column, y: y)?.usingColorSpace(.sRGB) else { return false }
                return pixel.redComponent - pixel.greenComponent > 0.3
            }
        }
        let preview = snapshot()
        guard pink(preview) else { throw Failure(message: "Alignment guide missing from canvas") }
        doc.undoManager?.beginUndoGrouping()
        mouse(.leftMouseUp, 297, 238)
        doc.undoManager?.endUndoGrouping()
        let moved = doc.state.note.strokes
        guard canvas.alignmentGuides.isEmpty, !pink(snapshot()), lock.frame.midX == 300,
              moved[0].pointBounds.minX == 260, moved[1].pointBounds.minX == 310,
              moved[0].pointBounds.midY == 235, moved.suffix(2) == original.suffix(2) else {
            throw Failure(message: "Snap commit moved a reference, changed spacing or left a guide")
        }
        doc.undoInk(nil)
        guard doc.state.note.strokes == original else { throw Failure(message: "Snap undo changed the group") }
        doc.redoInk(nil)
        guard doc.state.note.strokes == moved else { throw Failure(message: "Snap redo changed the group") }
        mouse(.leftMouseDown, 300, 235)
        mouse(.leftMouseDragged, 298, 237)
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 2, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 53)!)
        guard canvas.alignmentGuides.isEmpty, doc.state.note.strokes == moved else {
            throw Failure(message: "Cancelled alignment left guides or modified the note")
        }
        print("MOVE_ALIGNMENT_TEST_PASSED")
    }

    private static func testGridSnap() throws {
        let doc = NoteDocument()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.undoManager?.disableUndoRegistration()
        doc.state.note.paperStyle = .grid
        doc.state.width = 3
        let canvas = InkCanvasView(state: doc.state)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) {
            sendMouse(type, x, y, flags, to: canvas)
        }
        let raw = [CGPoint(x: 123, y: 78), CGPoint(x: 297, y: 203)]
        let snapped = [CGPoint(x: 120, y: 80), CGPoint(x: 300, y: 200)]
        mouse(.leftMouseDown, 123, 78, .shift)
        mouse(.leftMouseDragged, 297, 203, .shift)
        guard canvas.alignmentGuides.count == 4, canvas.displayedStroke?.samples.map(\.point) == snapped else {
            throw Failure(message: "Grid line preview missed an intersection")
        }
        sendOptionChange([.shift, .option], to: canvas)
        guard canvas.alignmentGuides.isEmpty, canvas.displayedStroke?.samples.map(\.point) == raw else {
            throw Failure(message: "Option did not restore raw line endpoints")
        }
        sendOptionChange(.shift, to: canvas)
        guard canvas.alignmentGuides.count == 4 else { throw Failure(message: "Missing restored grid marks") }
        mouse(.leftMouseUp, 297, 203, .shift)
        guard canvas.alignmentGuides.isEmpty, doc.state.note.strokes.last?.samples.map(\.point) == snapped else {
            throw Failure(message: "Saved line differs from grid preview")
        }
        doc.state.selectTool(.selection)
        mouse(.leftMouseDown, 100, 60)
        mouse(.leftMouseUp, 320, 220)
        mouse(.leftMouseDown, 210, 140)
        mouse(.leftMouseDragged, 251, 179)
        guard canvas.alignmentGuides.count == 2 else { throw Failure(message: "Missing grid move guides") }
        mouse(.leftMouseUp, 251, 179)
        guard canvas.alignmentGuides.isEmpty, doc.state.note.strokes.first?.samples.map(\.point)
            == [CGPoint(x: 160, y: 120), CGPoint(x: 340, y: 240)] else {
            throw Failure(message: "Moving a thick line changed its endpoints relative to the grid")
        }
        doc.state.selectTool(.arrow)
        mouse(.leftMouseDown, 43, 39)
        mouse(.leftMouseDragged, 177, 81)
        sendOptionChange(.option, to: canvas)
        guard canvas.alignmentGuides.isEmpty else { throw Failure(message: "Arrow ignored Option") }
        sendOptionChange([], to: canvas)
        guard canvas.alignmentGuides.count == 4 else { throw Failure(message: "Arrow grid marks missing") }
        mouse(.leftMouseUp, 177, 81)
        let arrow = InkStroke.shape(.arrow, from: CGPoint(x: 40, y: 40), to: CGPoint(x: 180, y: 80),
                                    constrained: false, color: doc.state.color, width: doc.state.width)
        guard canvas.alignmentGuides.isEmpty, doc.state.note.strokes.last?.samples.map(\.point) == arrow?.samples.map(\.point) else {
            throw Failure(message: "Arrowhead does not match snapped shaft")
        }
        doc.state.selectTool(.rectangle)
        let countBeforeHover = doc.state.note.strokes.count
        mouse(.mouseMoved, 38, 62)
        let marks = canvas.alignmentGuides
        guard marks == [
            MoveAlignment.Guide(start: CGPoint(x: 40, y: 58), end: CGPoint(x: 40, y: 62)),
            MoveAlignment.Guide(start: CGPoint(x: 38, y: 60), end: CGPoint(x: 42, y: 60))
        ] else { throw Failure(message: "Rectangle did not preview its starting intersection") }
        sendOptionChange(.option, to: canvas)
        guard canvas.alignmentGuides.isEmpty else { throw Failure(message: "Option kept hover marks") }
        sendOptionChange([], to: canvas)
        guard canvas.alignmentGuides == marks, doc.state.note.strokes.count == countBeforeHover else {
            throw Failure(message: "Hover changed the note or lost its starting point")
        }
        mouse(.leftMouseDown, 38, 62)
        guard canvas.alignmentGuides == marks else { throw Failure(message: "First press moved the preview") }
        mouse(.leftMouseDragged, 42, 63)
        guard canvas.alignmentGuides == marks else { throw Failure(message: "First small drag displaced the anchor") }
        mouse(.leftMouseDragged, 42, 119)
        guard canvas.alignmentGuides.starts(with: marks) else { throw Failure(message: "Narrow drag displaced the anchor") }
        mouse(.leftMouseUp, 42, 119)
        guard canvas.alignmentGuides.isEmpty,
              doc.state.note.strokes.last?.pointBounds == CGRect(x: 40, y: 60, width: 4, height: 60) else {
            throw Failure(message: "Narrow rectangle lost its start or width on release")
        }
        mouse(.mouseMoved, 38, 62)
        mouse(.mouseMoved, 50, 70)
        guard canvas.alignmentGuides.isEmpty else { throw Failure(message: "Stale rectangle hover marks") }
        print("RECTANGLE_START_SNAP_TEST_PASSED")
        mouse(.leftMouseDown, 123, 78)
        guard canvas.alignmentGuides.count == 2 else { throw Failure(message: "Missing first rectangle corner") }
        mouse(.leftMouseDragged, 297, 203)
        guard canvas.alignmentGuides.count == 4 else { throw Failure(message: "Missing rectangle corner marks") }
        sendOptionChange(.option, to: canvas)
        guard canvas.alignmentGuides.isEmpty else { throw Failure(message: "Option kept rectangle marks") }
        sendOptionChange([], to: canvas)
        guard canvas.alignmentGuides.count == 4 else { throw Failure(message: "Rectangle marks did not return") }
        mouse(.leftMouseUp, 297, 203)
        guard canvas.alignmentGuides.isEmpty, doc.state.note.strokes.last?.tool == "rectangle",
              doc.state.note.strokes.last?.pointBounds == CGRect(x: 120, y: 80, width: 180, height: 120) else {
            throw Failure(message: "Saved rectangle missed snapped edges")
        }
        mouse(.leftMouseDown, 298, 203)
        mouse(.leftMouseDragged, 177, 159)
        sendOptionChange(.command, to: canvas)
        let corner = MoveAlignment.Guide(start: CGPoint(x: 180, y: 78), end: CGPoint(x: 180, y: 82))
        guard canvas.alignmentGuides.contains(corner) else { throw Failure(message: "Square marks missed visible corner") }
        mouse(.leftMouseUp, 177, 159, .command)
        guard canvas.alignmentGuides.isEmpty,
              doc.state.note.strokes.last?.pointBounds == CGRect(x: 180, y: 80, width: 120, height: 120) else {
            throw Failure(message: "Reverse grid square lost its proportions")
        }
        for (paper, flags): (PaperStyle, NSEvent.ModifierFlags) in [(.grid, .option), (.blank, [])] {
            doc.state.note.paperStyle = paper
            mouse(.leftMouseDown, 123, 78, flags)
            mouse(.leftMouseDragged, 297, 203, flags)
            guard canvas.alignmentGuides.isEmpty else { throw Failure(message: "Unexpected rectangle snapping") }
            mouse(.leftMouseUp, 297, 203, flags)
            guard doc.state.note.strokes.last?.pointBounds == CGRect(x: 123, y: 78, width: 174, height: 125) else {
                throw Failure(message: "Free rectangle changed dimensions")
            }
        }
        print("RECTANGLE_GRID_SNAP_TEST_PASSED")
        doc.state.selectTool(.pen)
        for (paper, flags): (PaperStyle, NSEvent.ModifierFlags) in [(.grid, []), (.grid, [.option, .shift]), (.blank, .shift)] {
            doc.state.note.paperStyle = paper
            mouse(.leftMouseDown, 123, 78, flags)
            mouse(.leftMouseUp, 297, 203, flags)
            guard doc.state.note.strokes.last?.samples.map(\.point) == raw else {
                throw Failure(message: "Unexpected grid snap for free ink, Option or plain paper")
            }
        }
        print("GRID_SNAP_TEST_PASSED")
    }

    private static func testResizeWidths() throws {
        let doc = NoteDocument()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.undoManager?.groupsByEvent = false
        doc.state.note.paperStyle = .blank
        let box = InkStroke.shape(.rectangle, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 240, y: 160),
                                  constrained: false, color: .blue, width: 2)!
        let line = InkStroke(width: 4, samples: [
            InkSample(x: 80, y: 100, time: 0), InkSample(x: 140, y: 100, time: 1)
        ])
        let dot = InkStroke(width: 6, samples: [InkSample(x: 195, y: 100, time: 0)])
        var arrow = InkStroke(color: .red, width: 1.5, samples: [
            InkSample(x: 80, y: 138, time: 0), InkSample(x: 120, y: 125, time: 1),
            InkSample(x: 160, y: 138, time: 2)
        ])
        arrow.tool = "freeArrow"
        let original = [box, line, dot, arrow]
        doc.state.note.strokes = original
        let canvas = InkCanvasView(state: doc.state)
        doc.state.selectTool(.selection)
        let penWidth = doc.state.width
        func checkPixels() throws {
            let area = CGRect(x: 0, y: 0, width: 500, height: 320)
            let bitmap = canvas.bitmapImageRepForCachingDisplay(in: area)!
            canvas.cacheDisplay(in: area, to: bitmap)
            let scale = CGFloat(bitmap.pixelsHigh) / area.height
            // Both centers lie at y=148 after a 2x drag about (52,52).
            for (x, width): (CGFloat, CGFloat) in [(168, 8), (338, 12)] {
                let column = Int(x * scale)
                let dark = (Int(138 * scale)..<Int(158 * scale)).filter { row in
                    guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                    return color.greenComponent < 0.5
                }
                guard abs(CGFloat(dark.count) / scale - width) <= 0.5 else {
                    throw Failure(message: "Resize pixels at x=\(x) expected \(width) pt, got \(dark.count) px at \(scale)x")
                }
            }
        }
        sendMouse(.leftMouseDown, 40, 40, [], to: canvas)
        sendMouse(.leftMouseUp, 270, 180, [], to: canvas)
        sendMouse(.leftMouseDown, 248, 168, [], to: canvas)
        sendMouse(.leftMouseDragged, 346, 226, [], to: canvas)
        sendMouse(.leftMouseDragged, 444, 284, [], to: canvas)
        try checkPixels()
        guard doc.state.note.strokes == original,
              let lock = canvas.subviews.compactMap({ $0 as? NSButton }).first else {
            throw Failure(message: "Resize preview mutated the note or lost the selection")
        }
        let previewFrame = lock.frame
        doc.undoManager?.beginUndoGrouping()
        sendMouse(.leftMouseUp, 444, 284, [], to: canvas)
        doc.undoManager?.endUndoGrouping()
        try checkPixels()
        guard lock.frame == previewFrame else { throw Failure(message: "Selection jumped on resize release") }
        let enlarged = doc.state.note.strokes
        let reopened = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        guard enlarged.map(\.width) == [4, 8, 12, 3], reopened.strokes == enlarged, doc.state.width == penWidth else {
            throw Failure(message: "Group resize lost relative widths, persisted geometry or active pen setting")
        }
        doc.undoInk(nil)
        guard doc.state.note.strokes == original else { throw Failure(message: "Resize width undo failed") }
        doc.redoInk(nil)
        guard doc.state.note.strokes == enlarged else { throw Failure(message: "Resize width redo failed") }
        print("RESIZE_WIDTH_TEST_PASSED")
    }

    private static func writeWorkbook(to url: URL) throws {
        var note = NoteFile()
        note.paperStyle = .blank
        note.pageWidth = 400
        note.pageHeight = 600
        for page in 0..<2 {
            note.strokes.append(InkStroke(color: page == 0 ? .blue : .red, width: 22, samples: [
                InkSample(x: 80, y: 120 + Double(page) * 600, time: 1)
            ]))
        }
        try note.exportPDF(to: url, style: AppPreferences.shared.notePaper)
    }

    private static func testPDFCanvas() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeWorkbook(to: file)
        let doc = NoteDocument()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.state.note = try NoteFile.importingPDF(at: file)
        try FileManager.default.removeItem(at: file)
        let canvas = InkCanvasView(state: doc.state)
        let h = doc.state.note.pageHeight
        guard doc.state.workspacePageCount == 2, canvas.frame.height == h * 2,
              doc.state.note.strokes.isEmpty else { throw Failure(message: "PDF canvas page layout failed") }
        func checkBackground(_ view: InkCanvasView) throws {
            for index in 0..<2 {
                let area = CGRect(x: 100, y: CGFloat(index)*h + h/5 - 50, width: 100, height: 100)
                let bitmap = view.bitmapImageRepForCachingDisplay(in: area)!
                view.cacheDisplay(in: area, to: bitmap)
                guard let color = bitmap.colorAt(x: bitmap.pixelsWide/2, y: bitmap.pixelsHigh/2)?.usingColorSpace(.sRGB),
                      index == 0 ? color.blueComponent - color.redComponent > 0.4 : color.redComponent - color.blueComponent > 0.4
                else { throw Failure(message: "Incorrect background position or page \(index + 1)") }
            }
        }
        try checkBackground(canvas)
        doc.state.selectTool(.selection)
        sendMouse(.leftMouseDown, 90, 160, [], to: canvas)
        sendMouse(.leftMouseUp, 210, 300, [], to: canvas)
        guard !doc.state.hasSelection else { throw Failure(message: "PDF selected as ink") }
        doc.state.selectTool(.pen)
        doc.undoManager?.groupsByEvent = false
        doc.undoManager?.beginUndoGrouping()
        sendMouse(.leftMouseDown, 100, h+310, [], to: canvas)
        sendMouse(.leftMouseUp, 280, h+310, [], to: canvas)
        doc.undoManager?.endUndoGrouping()
        let saved = try doc.data(ofType: "com.lightnote.note")
        doc.state.selectTool(.eraser)
        doc.undoManager?.beginUndoGrouping()
        sendMouse(.leftMouseDown, 170, h+310, [], to: canvas)
        sendMouse(.leftMouseUp, 170, h+310, [], to: canvas)
        doc.undoManager?.endUndoGrouping()
        guard doc.state.note.strokes.isEmpty else { throw Failure(message: "Ink over PDF could not be erased") }
        try checkBackground(canvas)
        doc.undoInk(nil)
        let reopened = try NoteFile.decode(saved)
        guard doc.state.note == reopened, reopened.strokes.count == 1 else { throw Failure(message: "PDF undo or reopen failed") }
        try reopened.exportPDF(to: file, style: AppPreferences.shared.notePaper)
        guard CGPDFDocument(file as CFURL)?.numberOfPages == 2 else { throw Failure(message: "PDF export lost pages") }
        print("PDF_CANVAS_TEST_PASSED")
    }

    // Build both forms AppKit can deliver, including a tablet point without any mouse event.
    private static func penEvent(_ type: NSEvent.EventType, at point: CGPoint, pressure: Double,
                                 time: TimeInterval, in canvas: InkCanvasView) -> NSEvent {
        let seed = NSEvent.mouseEvent(with: type == .tabletPoint ? .leftMouseDragged : type,
            location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: time,
            windowNumber: canvas.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        let raw = seed.cgEvent!.copy()!
        if type == .tabletPoint { raw.type = .tabletPointer }
        raw.setIntegerValueField(.mouseEventSubtype, value: 1)
        raw.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        return NSEvent(cgEvent: raw)!
    }

    // AppKit has no public change-mode event constructor. Model the event
    // properties read by the window without posting any system input.
    private final class PencilDoubleTap: NSEvent {
        override var type: NSEvent.EventType { .changeMode }
        override var window: NSWindow? { nil }
        override var windowNumber: Int { 0 }
    }

    private static func testPencilEraser() throws {
        let doc = NoteDocument()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.undoManager?.disableUndoRegistration()
        let canvas = InkCanvasView(state: doc.state)
        let state = doc.state
        state.color = .blue
        state.width = 3
        for tool: InkTool in [.pen, .freeArrow, .arrow, .laser, .rectangle, .ellipse, .selection] {
            state.selectTool(tool)
            canvas.togglePencilEraser()
            guard state.tool == .eraser else { throw Failure(message: "Pencil did not select eraser") }
            canvas.togglePencilEraser()
            guard state.tool == tool else { throw Failure(message: "Pencil forgot the previous tool") }
        }
        state.selectTool(.freeArrow)
        state.selectTool(.eraser)
        state.selectTool(.eraser)
        func command(_ held: Bool) {
            canvas.flagsChanged(with: NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                modifierFlags: held ? .command : [], timestamp: 1, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!)
        }
        command(true)
        command(false)
        canvas.togglePencilEraser()
        guard state.tool == .freeArrow else { throw Failure(message: "Command replaced eraser history") }
        state.selectTool(.pen)
        sendMouse(.leftMouseDown, 90, 70, [], to: canvas)
        sendMouse(.leftMouseDragged, 120, 70, [], to: canvas)
        canvas.togglePencilEraser()
        sendMouse(.leftMouseUp, 120, 70, [], to: canvas)
        guard state.note.strokes.count == 1, state.note.strokes.first?.samples.count == 2 else {
            throw Failure(message: "Switching to eraser lost or extended a pen stroke")
        }
        sendMouse(.leftMouseDown, 100, 70, [], to: canvas)
        sendMouse(.leftMouseUp, 100, 70, [], to: canvas)
        canvas.togglePencilEraser()
        guard state.note.strokes.isEmpty, state.tool == .pen, state.color == .blue, state.width == 3 else {
            throw Failure(message: "Pencil eraser failed to erase or restore pen style")
        }
        print("PENCIL_ERASER_PASSED")
    }

    private static func testPenContactRecovery() throws {
        let doc = NoteDocument()
        doc.makeWindowControllers()
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.undoManager?.disableUndoRegistration()
        let window = doc.windowControllers[0].window as! NoteEditorWindow
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        guard let canvas = window.drawingCanvas else { throw Failure(message: "No pen test canvas") }
        var time = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ pressure: Double, y: CGFloat = 120) {
            time += 0.008
            window.sendEvent(penEvent(type, at: CGPoint(x: x, y: y), pressure: pressure, time: time, in: canvas))
        }
        func check(_ count: Int, _ xs: [CGFloat], _ phase: String) throws {
            guard canvas.displayedStroke == nil, doc.state.note.strokes.count == count,
                  doc.state.note.strokes.last?.samples.map({ $0.point.x }) == xs else {
                throw Failure(message: "Lost, split or extended pen stroke during " + phase)
            }
        }
        send(.tabletPoint, 40, 0)
        send(.tabletPoint, 50, 0.6)
        send(.tabletPoint, 65, 0.7)
        send(.tabletPoint, 90, 0)
        try check(1, [50, 65], "pressure-only contact")
        send(.tabletPoint, 300, 0.5)
        send(.tabletPoint, 310, 0)
        try check(2, [300], "separate tap")
        send(.leftMouseDragged, 100, 0.6)
        send(.leftMouseDragged, 120, 0.5)
        send(.leftMouseUp, 130, 0)
        try check(3, [100, 120], "missing down")
        send(.tabletPoint, 140, 0.4)
        send(.leftMouseDown, 140, 0.4)
        send(.leftMouseDragged, 160, 0.6)
        send(.leftMouseUp, 180, 0)
        try check(4, [140, 160], "delayed down")
        send(.tabletPoint, 190, 0.7)
        canvas.finishStroke(reason: "test-disconnect")
        send(.tabletPoint, 420, 0.6)
        send(.tabletPoint, 450, 0)
        try check(6, [420], "reconnected pen")
        send(.tabletPoint, 50, 0.5, y: -15)
        send(.tabletPoint, 50, 0, y: -15)
        doc.state.selectTool(.eraser)
        send(.tabletPoint, 420, 0.6)
        send(.tabletPoint, 450, 0)
        doc.state.selectTool(.pen)
        try check(6, [420], "non-canvas or other tool")
        send(.leftMouseDown, 170, 0.5)
        send(.tabletPoint, 185, 0.7)
        send(.tabletPoint, 210, 0)
        try check(7, [170, 185], "missing mouse up")
        send(.tabletPoint, 375, 0.4)
        send(.tabletPoint, 380, 0)
        try check(8, [375], "next contact after missing up")
        // Sidecar may lose a standalone lift just before a click on a control.
        // That control must receive the entire sequence, even over the paper.
        final class ControlProbe: NSView {
            var released = false
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) {}
            override func mouseUp(with event: NSEvent) { released = true }
        }
        let control = ControlProbe(frame: NSRect(x: 10, y: 90, width: 50, height: 50))
        canvas.addSubview(control)
        send(.tabletPoint, 180, 0.6)
        send(.leftMouseDown, 30, 0.5)
        send(.leftMouseDragged, 320, 0.7)
        send(.leftMouseUp, 340, 0)
        try check(9, [180], "toolbar click after missing lift")
        guard control.released else { throw Failure(message: "Canvas swallowed control release") }
        control.removeFromSuperview()
        send(.tabletPoint, 215, 0.7)
        send(.tabletPoint, 220, 0)
        try check(10, [215], "writing after control interaction")
        if #available(macOS 26.0, *) {
            send(.leftMouseDown, 240, 0.6)
            canvas.mouseCancelled(with: penEvent(.leftMouseDragged, at: CGPoint(x: 350, y: 120),
                                                 pressure: 0, time: time, in: canvas))
            try check(11, [240], "cancelled input")
            send(.tabletPoint, 380, 0.5)
            send(.tabletPoint, 395, 0)
            try check(12, [380], "writing after cancellation")
        }
        let saved = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        guard saved.strokes.count == doc.state.note.strokes.count, saved.strokes.first?.samples.first?.pressure ?? 0 > 0 else {
            throw Failure(message: "Recovered contact was not saved")
        }
        print("PEN_CONTACT_RECOVERY_PASSED")
    }

    static func run() throws {
        try testPencilEraser()
        try testPenContactRecovery()
        try testPartialRedraws()
        try testPageLabelRedraws()
        try testMoveAlignment()
        try testGridSnap()
        try testResizeWidths()
        try testPDFCanvas()
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure(message: message) }
        }
        let doc = NoteDocument()
        NSDocumentController.shared.addDocument(doc)
        try expect(doc.state.note.paperStyle == .grid, "New note should default to grid")
        doc.state.note.paperStyle = .blank // Fixture for paper switching undo checks below.
        doc.makeWindowControllers()
        let window = doc.windowControllers[0].window!
        window.makeKeyAndOrderFront(nil)
        let canvas = InkCanvasView(state: doc.state)
        window.contentView = canvas
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ time: Double, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            let location = canvas.convert(CGPoint(x: x, y: y), to: nil)
            return NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers, timestamp: time,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        }
        doc.undoManager?.groupsByEvent = false
        func begin() { doc.undoManager?.beginUndoGrouping() }
        func end() { doc.undoManager?.endUndoGrouping(); doc.state.refresh() }
        // 100 taps, including identical down/up coordinates, must remain separate visible dots.
        for i in 0..<100 {
            begin()
            canvas.mouseDown(with: event(.leftMouseDown, Double(30 + i % 20 * 20), Double(30 + i / 20 * 20), Double(i)))
            canvas.mouseUp(with: event(.leftMouseUp, Double(30 + i % 20 * 20), Double(30 + i / 20 * 20), Double(i) + 0.01))
            end()
        }
        try expect(doc.state.note.strokes.count == 100, "Lost taps")
        doc.state.width = 3
        doc.state.color = .blue
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 40, 200, 200))
        for i in 1...2000 {
            if i == 1000 {
                let snapshot = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
                try expect(snapshot.strokes.count == 100, "Save should snapshot completed strokes")
            }
            canvas.mouseDragged(with: event(.leftMouseDragged, 40 + Double(i % 600),
                220 + sin(Double(i) / 20) * 40, 200 + Double(i) / 10000))
        }
        canvas.mouseUp(with: event(.leftMouseUp, 300, 220, 201))
        end()
        try expect(doc.state.note.strokes.last?.samples.count == 2002, "Lost drag samples")
        try expect(doc.state.note.strokes.last?.width == 3 && doc.state.note.strokes.last?.color == .blue, "Style lost")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes.count == 100, "Undo failed")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes.count == 101, "Redo failed")
        // Interrupted input is committed, and orphan drags must not reconnect it.
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 50, 400, 300))
        canvas.finishStroke(reason: "test-disconnect")
        end()
        canvas.mouseDragged(with: event(.leftMouseDragged, 600, 700, 301))
        try expect(doc.state.note.strokes.last?.samples.count == 1, "Disconnected stroke connected")
        let image = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        let pixelX = Int(30 * Double(image.pixelsWide) / canvas.bounds.width)
        let pixelY = Int(30 * Double(image.pixelsHigh) / canvas.bounds.height)
        let dot = image.colorAt(x: pixelX, y: pixelY)!.usingColorSpace(.sRGB)!
        try expect(dot.redComponent < 0.9, "Dot not rendered")
        let strokesBeforePaperChange = doc.state.note.strokes
        begin()
        doc.setPaperStyle(.grid)
        end()
        try expect(doc.state.note.strokes == strokesBeforePaperChange, "Paper change modified ink")
        doc.undoInk(nil)
        try expect(doc.state.note.paperStyle == .blank, "Paper undo failed")
        doc.redoInk(nil)
        try expect(doc.state.note.paperStyle == .grid, "Paper redo failed")
        canvas.cacheDisplay(in: canvas.bounds, to: image)
        let gridX = Int(20 * Double(image.pixelsWide) / canvas.bounds.width)
        let gridY = Int(180 * Double(image.pixelsHigh) / canvas.bounds.height)
        let gridPixel = image.colorAt(x: gridX, y: gridY)!.usingColorSpace(.sRGB)!
        try expect(gridPixel.redComponent < 0.99, "Grid not rendered")
        let originalStrokes = doc.state.note.strokes
        let eraserKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 400, windowNumber: window.windowNumber, context: nil,
            characters: "e", charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14)!
        canvas.keyDown(with: eraserKey)
        try expect(doc.state.tool == .eraser, "E did not select eraser")
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 30, 30, 401))
        canvas.mouseUp(with: event(.leftMouseUp, 30, 30, 402))
        end()
        try expect(doc.state.note.strokes.count == originalStrokes.count - 1, "Dot erase failed")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == originalStrokes, "Erase undo changed order or data")
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 10, 30, 403))
        canvas.mouseDragged(with: event(.leftMouseDragged, 450, 30, 404))
        canvas.mouseUp(with: event(.leftMouseUp, 450, 30, 405))
        end()
        try expect(doc.state.note.strokes.count == originalStrokes.count - 20, "Fast swept erase missed dots")
        let erasedSnapshot = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        try expect(erasedSnapshot.strokes == doc.state.note.strokes, "Erased strokes persisted")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == originalStrokes, "Gesture undo failed")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes.count == originalStrokes.count - 20, "Erase redo failed")
        doc.undoInk(nil)
        let penKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 406, windowNumber: window.windowNumber, context: nil,
            characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35)!
        canvas.keyDown(with: penKey)
        try expect(doc.state.tool == .pen, "P did not restore pen")
        doc.state.selectTool(.eraser)
        let fKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 400, windowNumber: window.windowNumber, context: nil,
            characters: "ㄹ", charactersIgnoringModifiers: "ㄹ", isARepeat: false, keyCode: 3)!
        canvas.keyDown(with: fKey)
        try expect(doc.state.tool == .pen, "Physical F did not restore pen with Korean input")

        let beforeSelection = doc.state.note.strokes
        let selectKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 410, windowNumber: window.windowNumber, context: nil,
            characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        canvas.keyDown(with: selectKey)
        try expect(doc.state.tool == .selection, "V did not select rectangle tool")
        canvas.mouseDown(with: event(.leftMouseDown, 20, 20, 411))
        canvas.mouseDragged(with: event(.leftMouseDragged, 420, 40, 412))
        canvas.mouseUp(with: event(.leftMouseUp, 420, 40, 413))
        try expect(doc.state.note.strokes == beforeSelection, "Selection changed ink")
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 100, 30, 414))
        canvas.mouseDragged(with: event(.leftMouseDragged, 700, 630, 415))
        try expect(doc.state.note.strokes == beforeSelection, "Move preview mutated document")
        canvas.mouseUp(with: event(.leftMouseUp, 700, 630, 416))
        end()
        var expectedMove = beforeSelection
        for i in 0..<20 {
            for j in expectedMove[i].samples.indices {
                expectedMove[i].samples[j].x += 600
                expectedMove[i].samples[j].y += 600
            }
        }
        try expect(doc.state.note.strokes == expectedMove, "Selection moved wrong strokes or lost metadata")
        let movedFile = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        try expect(movedFile.strokes == expectedMove, "Moved strokes not saved")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == beforeSelection, "Move undo not exact")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes == expectedMove, "Move redo not exact")
        doc.undoInk(nil)
        let backspace = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 417, windowNumber: window.windowNumber, context: nil,
            characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        begin(); canvas.keyDown(with: backspace); end()
        try expect(doc.state.note.strokes == Array(beforeSelection.dropFirst(20)), "Backspace deleted wrong selection")
        try expect(doc.state.tool == .pen && !doc.state.hasSelection, "Selection deletion did not return to pen")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == beforeSelection, "Selection delete undo not exact")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes == Array(beforeSelection.dropFirst(20)), "Selection delete redo failed")
        doc.undoInk(nil)
        canvas.keyDown(with: backspace)
        try expect(doc.state.note.strokes == beforeSelection, "Backspace with no selection deleted ink")
        doc.state.selectTool(.pen)
        let scroll = InkScrollView(state: doc.state)
        window.contentView = scroll
        scroll.documentView = canvas
        canvas.setFrameSize(NSSize(width: doc.state.note.pageWidth, height: doc.state.note.pageHeight))
        window.layoutIfNeeded()
        let inkBeforeZoom = doc.state.note.strokes
        try expect(scroll.allowsMagnification && scroll.minMagnification == 0.25 && scroll.maxMagnification == 4,
                   "Pinch zoom not enabled")
        for (index, scale) in [CGFloat(2), CGFloat(0.5)].enumerated() {
            scroll.setMagnification(scale, centeredAt: CGPoint(x: 700, y: 500))
            try expect(abs(scroll.magnification - scale) < 0.001, "Zoom scale failed")
            try expect(doc.state.note.strokes == inkBeforeZoom, "Zoom mutated vector data")
            let origin = canvas.convert(CGPoint(x: 700, y: 500), to: nil)
            let offset = canvas.convert(CGPoint(x: 710, y: 500), to: nil)
            try expect(abs(abs(offset.x - origin.x) - 10 * scale) < 0.01, "Zoom transform incorrect")
            let time = 500 + Double(index) * 10
            begin()
            canvas.mouseDown(with: event(.leftMouseDown, 700, 500, time))
            canvas.mouseUp(with: event(.leftMouseUp, 700, 500, time + 1))
            end()
            let point = doc.state.note.strokes.last!.samples.first!
            try expect(abs(point.x - 700) < 0.01 && abs(point.y - 500) < 0.01, "Zoomed ink coordinate drift")
            doc.state.selectTool(.selection)
            canvas.mouseDown(with: event(.leftMouseDown, 690, 490, time + 1.1))
            canvas.mouseUp(with: event(.leftMouseUp, 710, 510, time + 1.2))
            begin()
            canvas.mouseDown(with: event(.leftMouseDown, 700, 500, time + 1.3))
            canvas.mouseUp(with: event(.leftMouseUp, 730, 530, time + 1.4))
            end()
            let shifted = doc.state.note.strokes.last!.samples.first!
            try expect(abs(shifted.x - 730) < 0.01 && abs(shifted.y - 530) < 0.01, "Zoomed selection move drift")
            doc.undoInk(nil)
            doc.state.selectTool(.eraser)
            begin()
            canvas.mouseDown(with: event(.leftMouseDown, 707.5, 500, time + 2))
            canvas.mouseUp(with: event(.leftMouseUp, 707.5, 500, time + 3))
            end()
            try expect(doc.state.note.strokes == inkBeforeZoom, "Zoomed eraser missed target")
            doc.state.selectTool(.pen)
        }
        doc.state.resetZoom?()
        try expect(scroll.magnification == 1 && doc.state.zoom == 1, "Zoom reset failed")
        scroll.setMagnification(0.25, centeredAt: .zero)
        scroll.ensureCanvasCoverage()
        let viewport = scroll.contentView.bounds
        try expect(canvas.bounds.width >= viewport.width && canvas.bounds.height >= viewport.height,
                   "Zoomed-out viewport extends beyond writable canvas")
        try expect(canvas.bounds.width > 1800 && canvas.bounds.height > 1600, "Workspace did not grow")
        let gridRegion = CGRect(x: 1000, y: 1300, width: 40, height: 40)
        let outerGrid = canvas.bitmapImageRepForCachingDisplay(in: gridRegion)!
        canvas.cacheDisplay(in: gridRegion, to: outerGrid)
        var gridVisible = false
        for x in 0..<outerGrid.pixelsWide {
            for y in 0..<outerGrid.pixelsHigh {
                if let color = outerGrid.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent < 0.999 {
                    gridVisible = true
                }
            }
        }
        try expect(gridVisible, "Grid missing outside original A4 bounds")
        for (index, point) in [CGPoint(x: 1000, y: 1300), CGPoint(x: 1800, y: 1600)].enumerated() {
            let windowPoint = canvas.convert(point, to: nil)
            let hitPoint = scroll.convert(windowPoint, from: nil)
            try expect(scroll.hitTest(hitPoint) === canvas, "Outer viewport does not receive canvas input")
            begin()
            canvas.mouseDown(with: event(.leftMouseDown, point.x, point.y, 600 + Double(index) * 2))
            canvas.mouseUp(with: event(.leftMouseUp, point.x, point.y, 601 + Double(index) * 2))
            end()
            let stored = doc.state.note.strokes.last!.samples.first!
            try expect(abs(stored.x - point.x) < 0.01 && abs(stored.y - point.y) < 0.01,
                       "Cannot write outside original A4 bounds")
        }
        let outerInk = doc.state.note.strokes
        doc.state.selectTool(.eraser)
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 1800, 1600, 610))
        canvas.mouseUp(with: event(.leftMouseUp, 1800, 1600, 611))
        end()
        try expect(doc.state.note.strokes.count == outerInk.count - 1, "Outer viewport eraser failed")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == outerInk, "Outer viewport erase undo failed")
        doc.state.selectTool(.pen)
        window.setContentSize(NSSize(width: 1440, height: 960))
        window.layoutIfNeeded()
        try expect(canvas.bounds.width >= scroll.contentView.bounds.width &&
                   canvas.bounds.height >= scroll.contentView.bounds.height, "Window resize exposes nonwritable area")
        // Simulate a clip view that receives input before layout repairs its document extent.
        let clip = scroll.contentView
        let target = CGPoint(x:clip.bounds.maxX-20,y:clip.bounds.midY)
        canvas.setFrameSize(CGSize(width:clip.bounds.width/2,height:canvas.frame.height))
        let hitPoint = clip.convert(target,to:scroll.superview)
        try expect(scroll.hitTest(hitPoint) === canvas,"First hit did not recover an undersized canvas")
        let expandedSize = canvas.frame.size
        begin(); doc.setPaperStyle(.blank); end()
        begin(); doc.setPaperStyle(.grid); end()
        try expect(canvas.frame.size == expandedSize, "Paper switch shrank workspace")
        let data = try doc.data(ofType: "com.lightnote.note")
        let reopened = NoteDocument()
        try reopened.read(from: data, ofType: "com.lightnote.note")
        try expect(reopened.state.note == doc.state.note, "Roundtrip differs")
        let restoredCanvas = InkCanvasView(state: reopened.state)
        try expect(restoredCanvas.bounds.width > 1800 && restoredCanvas.bounds.height > 1600,
                   "Reopened canvas clips stored ink")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lightnote")
        defer { try? FileManager.default.removeItem(at: url) }
        try doc.write(to: url, ofType: "com.lightnote.note", for: .saveOperation, originalContentsURL: nil)
        let onDisk = try NoteFile.decode(Data(contentsOf: url))
        try expect(onDisk == doc.state.note, "Disk save differs")
        let before = reopened.state.note
        do {
            try reopened.read(from: Data("broken".utf8), ofType: "com.lightnote.note")
            throw Failure(message: "Corrupt file accepted")
        } catch is DecodingError {}
        try expect(reopened.state.note == before, "Failed read destroyed open document")
        let managedFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: managedFolder) }
        let managed = NoteDocument()
        try managed.persistNow(directory: managedFolder)
        let managedURL = managed.fileURL!
        try expect(managedURL.lastPathComponent == "새 노트.lightnote", "New note name is not readable")
        try expect(NoteWindowController.readableTitle(for: URL(fileURLWithPath: "/tmp/노트-" + UUID().uuidString + ".lightnote")) == "새 노트", "Legacy UUID exposed in title")
        try expect(NoteWindowController.readableTitle(for: URL(fileURLWithPath: "/tmp/수학 정리.lightnote")) == "수학 정리", "User title not preserved")
        let secondManaged = NoteDocument()
        try secondManaged.persistNow(directory: managedFolder)
        try expect(secondManaged.fileURL?.lastPathComponent == "새 노트 2.lightnote", "New note overwrote existing file")
        secondManaged.close()
        try expect(FileManager.default.fileExists(atPath: managedURL.path), "New note not automatically stored")
        try expect(!managed.isDraft && NoteDocument.autosavesDrafts == false, "Managed note remains a draft")
        managed.undoManager?.groupsByEvent = false
        managed.undoManager?.beginUndoGrouping()
        managed.append(InkStroke(samples: [InkSample(x: 10, y: 20, time: 1)]))
        managed.undoManager?.endUndoGrouping()
        try managed.persistNow(directory: managedFolder)
        try expect(managed.fileURL == managedURL && !managed.isDocumentEdited, "Managed save changed path or retained edits")
        let automaticReopen = try NoteDocument(contentsOf: managedURL, ofType: "com.lightnote.note")
        try expect(automaticReopen.state.note == managed.state.note, "Managed note reopen failed")
        automaticReopen.close()
        managed.close()
        let beforeLaser = doc.state.note
        let undoBeforeLaser = doc.undoManager?.canUndo
        let laserKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 700, windowNumber: window.windowNumber, context: nil,
            characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!
        canvas.keyDown(with: laserKey)
        try expect(doc.state.tool == .laser, "L did not select laser")
        canvas.mouseDown(with: event(.leftMouseDown, 100, 500, 701))
        canvas.mouseDragged(with: event(.leftMouseDragged, 300, 550, 702))
        canvas.finishStroke(reason: "document-action")
        canvas.finishStroke(reason: "display-change")
        canvas.keyDown(with: laserKey)
        canvas.advanceLaser(now: ProcessInfo.processInfo.systemUptime + 100, leftButtonDown: true)
        try expect(canvas.visibleLaserTraceCount == 1, "Held laser expired")
        let laserSnapshot = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        try expect(laserSnapshot == beforeLaser, "Laser was saved as ink")
        canvas.mouseUp(with: event(.leftMouseUp, 300, 550, 703))
        try expect(canvas.visibleLaserTraceCount == 1, "Released laser vanished immediately")
        canvas.mouseDown(with: event(.leftMouseDown, 350, 550, 704))
        canvas.advanceLaser(now: ProcessInfo.processInfo.systemUptime + 100, leftButtonDown: true)
        try expect(canvas.visibleLaserTraceCount == 2, "Previous laser faded during new hold")
        try expect(canvas.laserIsFullyVisible, "Re-click did not restore full laser brightness")
        canvas.mouseUp(with: event(.leftMouseUp, 360, 560, 705))
        canvas.advanceLaser(now: ProcessInfo.processInfo.systemUptime + 1.4, leftButtonDown: false)
        try expect(canvas.visibleLaserTraceCount == 0, "Released laser did not expire")
        try expect(doc.state.note == beforeLaser && doc.undoManager?.canUndo == undoBeforeLaser,
                   "Laser changed ink or undo history")
        doc.state.selectTool(.pen)
        func toolKey(_ value: String, code: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 800,
                windowNumber: window.windowNumber, context: nil, characters: value,
                charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!
        }
        canvas.keyDown(with: toolKey("r", code: 15))
        try expect(doc.state.tool == .rectangle, "R did not select rectangle")
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 2500, 2000, 801))
        canvas.mouseDragged(with: event(.leftMouseDragged, 2600, 2050, 802))
        canvas.mouseUp(with: event(.leftMouseUp, 2600, 2050, 803))
        end()
        let rectangle = doc.state.note.strokes.last!
        try expect(rectangle.tool == "rectangle" && rectangle.pointBounds.width == 100 && rectangle.pointBounds.height == 50,
                   "Rectangle dimensions incorrect")
        canvas.keyDown(with: toolKey("c", code: 8))
        try expect(doc.state.tool == .ellipse, "C did not select ellipse")
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 2800, 2000, 804, modifiers: .command))
        canvas.mouseUp(with: event(.leftMouseUp, 2900, 2050, 805, modifiers: .command))
        end()
        let circle = doc.state.note.strokes.last!
        try expect(circle.tool == "ellipse" && abs(circle.pointBounds.width-circle.pointBounds.height) < 1e-9,
                   "Command did not constrain circle")
        canvas.keyDown(with: toolKey("v", code: 9))
        canvas.mouseDown(with: event(.leftMouseDown, 2490, 1990, 806))
        canvas.mouseUp(with: event(.leftMouseUp, 2610, 2060, 807))
        let beforeResize = doc.state.note.strokes
        let margin = 5 / scroll.magnification
        let frame = rectangle.bounds.insetBy(dx: -margin, dy: -margin)
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, frame.maxX, frame.maxY, 808))
        canvas.mouseDragged(with: event(.leftMouseDragged, frame.maxX+frame.width, frame.maxY+frame.height, 809))
        try expect(doc.state.note.strokes == beforeResize, "Resize preview mutated ink")
        canvas.mouseUp(with: event(.leftMouseUp, frame.maxX+frame.width, frame.maxY+frame.height, 810))
        end()
        let enlarged = doc.state.note.strokes.first { $0.id == rectangle.id }!
        try expect(abs(enlarged.pointBounds.width-200) < 1e-9 && abs(enlarged.pointBounds.height-100) < 1e-9 &&
                   abs(enlarged.width - 2 * rectangle.width) < 1e-9,
                   "Corner handle did not enlarge shape")
        try expect(doc.state.note.strokes.last == circle, "Resize changed unselected circle")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == beforeResize, "Resize undo not exact")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes.first { $0.id == rectangle.id } == enlarged, "Resize redo failed")
        doc.undoInk(nil)
        // An uneven corner drag must still preserve the original 2:1 shape.
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,frame.maxX,frame.maxY,810.1))
        canvas.mouseUp(with:event(.leftMouseUp,frame.maxX+frame.width,frame.maxY+frame.height/4,810.2))
        end()
        let proportional = doc.state.note.strokes.first { $0.id == rectangle.id }!
        try expect(abs(proportional.pointBounds.width/proportional.pointBounds.height-2) < 1e-9,
                   "Uneven corner drag changed aspect ratio")
        doc.undoInk(nil)
        for (handle, target, horizontal) in [
            (CGPoint(x:frame.minX,y:frame.midY),CGPoint(x:frame.minX-30,y:frame.midY+40),true),
            (CGPoint(x:frame.maxX,y:frame.midY),CGPoint(x:frame.maxX+30,y:frame.midY-40),true),
            (CGPoint(x:frame.midX,y:frame.minY),CGPoint(x:frame.midX+40,y:frame.minY-30),false),
            (CGPoint(x:frame.midX,y:frame.maxY),CGPoint(x:frame.midX-40,y:frame.maxY+30),false)
        ] {
            begin()
            canvas.mouseDown(with:event(.leftMouseDown,handle.x,handle.y,810.3))
            canvas.mouseUp(with:event(.leftMouseUp,target.x,target.y,810.4))
            end()
            let changed = doc.state.note.strokes.first { $0.id == rectangle.id }!
            let factor = horizontal ? changed.pointBounds.width / 100 : changed.pointBounds.height / 50
            try expect(abs(changed.width - rectangle.width * sqrt(factor)) < 1e-9,
                       "Side handle did not scale stroke thickness")
            try expect(horizontal
                ? abs(changed.pointBounds.height-50) < 1e-9 && changed.pointBounds.width > 100
                : abs(changed.pointBounds.width-100) < 1e-9 && changed.pointBounds.height > 50,
                "Side handle did not resize only its own axis")
            doc.undoInk(nil)
            try expect(doc.state.note.strokes == beforeResize,"Side resize undo was not exact")
        }
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, frame.minX, frame.minY, 811))
        canvas.mouseUp(with: event(.leftMouseUp, frame.midX, frame.midY, 812))
        end()
        let smaller = doc.state.note.strokes.first { $0.id == rectangle.id }!
        try expect(abs(smaller.pointBounds.width-50) < 1e-9 && abs(smaller.pointBounds.height-25) < 1e-9 &&
                   abs(smaller.width - rectangle.width / 2) < 1e-9,
                   "Opposite corner handle did not shrink shape")
        doc.undoInk(nil)
        let shapeFile = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        try expect(shapeFile.strokes == doc.state.note.strokes, "Shape roundtrip failed")
        doc.state.selectTool(.pen)
        canvas.keyDown(with: toolKey("a", code: 0))
        try expect(doc.state.tool == .arrow, "A did not select arrow")
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 3100, 2200, 820))
        canvas.mouseUp(with: event(.leftMouseUp, 3250, 2200, 821))
        end()
        let arrow = doc.state.note.strokes.last!
        try expect(arrow.tool == "arrow" && arrow.samples[1].point == CGPoint(x: 3250, y: 2200), "Arrow tip incorrect")
        doc.undoInk(nil)
        try expect(!doc.state.note.strokes.contains { $0.id == arrow.id }, "Arrow undo failed")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes.last == arrow, "Arrow redo failed")
        let arrowFile = try NoteFile.decode(doc.data(ofType: "com.lightnote.note"))
        try expect(arrowFile.strokes.last == arrow, "Arrow save failed")
        doc.state.selectTool(.pen)
        let beforeKeyboardUndo = doc.state.note.strokes
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
        let undoKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 900, windowNumber: window.windowNumber, context: nil,
            characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!
        NSApp.mainMenu?.items.forEach { $0.submenu?.update() }
        try expect(NSApp.mainMenu?.performKeyEquivalent(with: undoKey) == true, "Command-Z menu shortcut not routed")
        try expect(doc.state.note.strokes == Array(beforeKeyboardUndo.dropLast()), "Command-Z did not undo one stroke")
        let redoKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 901, windowNumber: window.windowNumber, context: nil,
            characters: "Z", charactersIgnoringModifiers: "Z", isARepeat: false, keyCode: 6)!
        NSApp.mainMenu?.items.forEach { $0.submenu?.update() }
        try expect(NSApp.mainMenu?.performKeyEquivalent(with: redoKey) == true, "Command-Shift-Z not routed")
        try expect(doc.state.note.strokes == beforeKeyboardUndo, "Keyboard redo lost stroke: expected \(beforeKeyboardUndo.count), got \(doc.state.note.strokes.count)")
        let beforeHelp = doc.state.note
        canvas.keyDown(with: toolKey("/", code: 44))
        try expect(doc.state.showShortcuts, "Slash did not open shortcut help")
        doc.state.showShortcuts = false // The sheet close button and Escape dismiss this binding.
        try expect(!doc.state.showShortcuts, "Help binding did not close")
        try expect(doc.state.note == beforeHelp, "Help modified document")
        let preferencesDomain = "com.lightnote.preferences-test." + UUID().uuidString
        let preferencesDefaults = UserDefaults(suiteName: preferencesDomain)!
        defer { preferencesDefaults.removePersistentDomain(forName: preferencesDomain) }
        let settings = AppPreferences(defaults: preferencesDefaults)
        try expect(settings.appearanceMode == .system,"Default appearance did not follow the system")
        let originalAppAppearance = NSApp.appearance
        defer { NSApp.appearance = originalAppAppearance }
        for (mode, expectedName) in [(AppPreferences.AppearanceMode.light,NSAppearance.Name.aqua),(.dark,.darkAqua)] {
            settings.appearanceMode = mode
            let reloaded = AppPreferences(defaults:preferencesDefaults)
            try expect(reloaded.appearanceMode == mode,"Appearance preference did not persist")
            reloaded.applyAppearance()
            try expect(NSApp.appearance?.name == expectedName,"Application appearance did not update")
        }
        settings.appearanceMode = .system; settings.applyAppearance()
        try expect(NSApp.appearance == nil,"System appearance did not remove the app override")
        preferencesDefaults.set("unsupported-mode",forKey:AppPreferences.appearanceKey)
        try expect(AppPreferences(defaults:preferencesDefaults).appearanceMode == .system,"Invalid appearance mode did not fall back to system")
        preferencesDefaults.removeObject(forKey:AppPreferences.appearanceKey)

        settings.penColor = .red; settings.penWidth = 3; settings.defaultPaper = .blank
        settings.palette[0] = .blue
        settings.paperColor = InkColor(0.9, 0.9, 0.8)
        settings.gridColor = .green; settings.gridSpacing = 30
        settings.automaticChecks = false; settings.automaticDownloads = false
        let restoredSettings = AppPreferences(defaults: preferencesDefaults)
        try expect(restoredSettings.penColor == .red && restoredSettings.penWidth == 3 && restoredSettings.defaultPaper == .blank,
                   "Drawing preferences did not persist")
        try expect(restoredSettings.colorPresets[0].color == .blue && restoredSettings.gridSpacing == 30 && restoredSettings.gridColor == .green,
                   "Palette and grid preferences did not persist")
        try expect(!restoredSettings.automaticChecks && !restoredSettings.automaticDownloads, "Update settings did not persist")
        settings.resetColors()
        let resetSettings = AppPreferences(defaults:preferencesDefaults)
        try expect(resetSettings.penColor == .black && resetSettings.palette == AppPreferences.originalPresets.map(\.color),
                   "Color reset did not restore and persist all colors")
        try expect(resetSettings.penWidth == 3 && resetSettings.gridSpacing == 30,"Color reset changed unrelated settings")
        try expect(settings.setShortcut(.pen,key:"k") == nil,"Custom shortcut rejected an unused key")
        try expect(settings.setShortcut(.eraser,key:"k") != nil && settings.shortcutKey(.eraser) == "e",
                   "Conflicting shortcut was accepted")
        try expect(AppPreferences(defaults:preferencesDefaults).shortcutKey(.pen) == "k","Custom shortcut did not persist")
        settings.resetShortcuts()
        try expect(AppPreferences(defaults:preferencesDefaults).shortcutKey(.pen) == "p","Shortcut reset did not persist")
        preferencesDefaults.set(["pen":"e"],forKey:AppPreferences.shortcutsKey)
        try expect(AppPreferences(defaults:preferencesDefaults).shortcutKey(.pen) == "p","Corrupt duplicate shortcuts were loaded")
        preferencesDefaults.set(["pen":"s", "eraser":"t"], forKey: AppPreferences.shortcutsKey)
        let upgraded = AppPreferences(defaults: preferencesDefaults)
        try expect(upgraded.shortcutKey(.pen) == "s" && upgraded.shortcutKey(.eraser) == "t" &&
                   Set(DrawingShortcut.allCases.map { upgraded.shortcutKey($0) }).count == DrawingShortcut.allCases.count,
                   "Adding quick tools overwrote existing shortcuts")
        try expect(upgraded.setShortcut(.quickTools, key: "h") == nil &&
                   AppPreferences(defaults: preferencesDefaults).shortcutKey(.quickTools) == "h",
                   "Quick tools shortcut did not persist")
        let shortcuts = AppPreferences.shared
        try expect(shortcuts.setShortcut(.pen,key:"k") == nil,"Could not remap live pen key")
        canvas.keyDown(with:toolKey("e",code:14))
        canvas.keyDown(with:toolKey("p",code:35))
        try expect(doc.state.tool == .eraser,"Old shortcut remained active after remapping")
        canvas.keyDown(with:toolKey("ㅏ",code:40))
        try expect(doc.state.tool == .pen,"Remapped physical key did not work with Korean input")
        try expect(shortcuts.setShortcut(.color1,key:"j") == nil,"Could not remap color key")
        canvas.keyDown(with:toolKey("2",code:19))
        canvas.keyDown(with:toolKey("j",code:38))
        try expect(doc.state.color == shortcuts.palette[0],"Custom color shortcut selected the wrong swatch")
        shortcuts.resetShortcuts()
        let preferencesKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 950, windowNumber: window.windowNumber, context: nil,
            characters: ",", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43)!
        NSApp.mainMenu?.items.forEach { $0.submenu?.update() }
        try expect(NSApp.mainMenu?.performKeyEquivalent(with: preferencesKey) == true, "Command-comma was not routed")
        let preferencesWindow = NSApp.windows.first { $0.title == "환경설정" }
        try expect(preferencesWindow?.contentView != nil, "Preferences window not created")
        preferencesWindow?.close()
        let board = NSPasteboard(name: NSPasteboard.Name("com.lightnote.tests." + UUID().uuidString))
        defer { board.releaseGlobally() }
        doc.state.selectTool(.selection)
        canvas.mouseDown(with: event(.leftMouseDown, 2400, 1900, 1000))
        canvas.mouseUp(with: event(.leftMouseUp, 3300, 2250, 1001))
        let beforeCopy = doc.state.note.strokes
        try expect(doc.state.hasSelection && canvas.copySelection(to: board), "Selection copy failed")
        let payload = board.data(forType: InkCanvasView.inkPasteboardType)!
        let source = try NoteFile.decode(payload).strokes
        try expect(source.count == 3 && Set(source.map(\.tool)) == Set(["rectangle", "ellipse", "arrow"]), "Copy included wrong objects")
        try expect(doc.state.note.strokes == beforeCopy, "Copy changed source")
        begin(); let pasted = canvas.pasteSelection(from: board); end()
        try expect(pasted && doc.state.note.strokes.count == beforeCopy.count+3, "Batch paste failed")
        let firstPaste = doc.state.note.strokes
        let firstIDs = Set(firstPaste.suffix(3).map(\.id))
        try expect(firstIDs.isDisjoint(with: Set(beforeCopy.map(\.id))) && doc.state.hasSelection, "Pasted IDs or selection incorrect")
        begin(); let pastedAgain = canvas.pasteSelection(from: board); end()
        let secondPaste = doc.state.note.strokes
        try expect(pastedAgain && secondPaste.count == beforeCopy.count+6, "Repeated paste failed")
        try expect(secondPaste.last!.samples[0].point != firstPaste.last!.samples[0].point, "Repeated pastes overlap")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == firstPaste, "Paste undo did not remove one batch")
        doc.redoInk(nil)
        try expect(doc.state.note.strokes == secondPaste, "Paste redo not exact")
        doc.undoInk(nil)
        canvas.mouseDown(with: event(.leftMouseDown, 3099, 2199, 1002))
        canvas.mouseUp(with: event(.leftMouseUp, 3251, 2201, 1003))
        let duplicateKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 1004, windowNumber: window.windowNumber, context: nil,
            characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
        begin()
        NSApp.mainMenu?.items.forEach { $0.submenu?.update() }
        try expect(NSApp.mainMenu?.performKeyEquivalent(with: duplicateKey) == true, "Command-D not routed")
        end()
        try expect(doc.state.note.strokes.count == firstPaste.count+1 && doc.state.note.strokes.last?.tool == "arrow", "Command-D did not duplicate selected arrow")
        doc.undoInk(nil)
        try expect(doc.state.note.strokes == firstPaste, "Duplicate undo failed")
        let destinationDoc = NoteDocument()
        let destinationCanvas = InkCanvasView(state: destinationDoc.state)
        destinationDoc.undoManager?.groupsByEvent = false
        destinationDoc.undoManager?.beginUndoGrouping()
        try expect(destinationCanvas.pasteSelection(from: board), "Cross-note paste failed")
        destinationDoc.undoManager?.endUndoGrouping()
        try expect(destinationDoc.state.note.strokes.count == 3, "Cross-note paste count incorrect")
        try expect(Set(destinationDoc.state.note.strokes.map(\.id)).isDisjoint(with: Set(source.map(\.id))), "Cross-note copy reused IDs")
        let clipboardSaved = try NoteFile.decode(destinationDoc.data(ofType: "com.lightnote.note"))
        try expect(clipboardSaved.strokes == destinationDoc.state.note.strokes, "Pasted objects not saved")
        board.clearContents(); board.setData(Data("broken".utf8), forType: InkCanvasView.inkPasteboardType)
        let beforeBadPaste = destinationDoc.state.note
        try expect(!destinationCanvas.pasteSelection(from: board) && destinationDoc.state.note == beforeBadPaste, "Invalid clipboard changed note")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<40 { for y in 0..<20 {
            let pixel = bitmap.bitmapData! + y*bitmap.bytesPerRow + x*4
            pixel[0] = y < 10 ? 255 : 0; pixel[1] = 0
            pixel[2] = y < 10 ? 0 : 255; pixel[3] = 255
        } }
        let png = bitmap.representation(using: .png, properties: [:])!
        board.clearContents(); board.setData(png, forType: .png)
        destinationDoc.undoManager?.beginUndoGrouping()
        try expect(destinationCanvas.pasteSelection(from: board), "PNG clipboard paste failed")
        destinationDoc.undoManager?.endUndoGrouping()
        let imageObject = destinationDoc.state.note.strokes.last!
        try expect(imageObject.tool == "image" && imageObject.imagePNG != nil && destinationDoc.state.hasSelection, "Image not selected or embedded")
        let imageSaved = try NoteFile.decode(destinationDoc.data(ofType: "com.lightnote.note"))
        try expect(imageSaved.strokes.last == imageObject, "Image persistence failed")
        destinationDoc.undoInk(nil)
        try expect(destinationDoc.state.note == beforeBadPaste, "Image paste undo failed")
        destinationDoc.redoInk(nil)
        try expect(destinationDoc.state.note.strokes.last == imageObject, "Image redo failed")
        destinationDoc.undoManager?.beginUndoGrouping()
        destinationDoc.transformStrokes(ids: [imageObject.id], using: CGAffineTransform(scaleX: 2, y: 2))
        destinationDoc.undoManager?.endUndoGrouping()
        try expect(destinationDoc.state.note.strokes.last!.imagePNG == imageObject.imagePNG &&
                   destinationDoc.state.note.strokes.last!.width == imageObject.width &&
                   destinationDoc.state.note.strokes.last!.bounds.width > imageObject.bounds.width, "Image resize damaged payload")
        // Export a mixed selection, including an embedded image and overlapping ink.
        let selectedImage = destinationDoc.state.note.strokes.last!
        let imageA = selectedImage.samples[0].point, imageB = selectedImage.samples[1].point
        let imageRect = CGRect(x:min(imageA.x,imageB.x),y:min(imageA.y,imageB.y),width:abs(imageB.x-imageA.x),height:abs(imageB.y-imageA.y))
        let green = InkColor(0,1,0)
        let overlay = InkStroke(color:green,width:4,samples:[
            InkSample(x:imageRect.minX+4,y:imageRect.midY,time:1),
            InkSample(x:imageRect.maxX-4,y:imageRect.midY,time:2)])
        let mixed = [selectedImage,overlay]
        board.clearContents(); board.setData(try NoteFile(strokes:mixed).encoded(),forType:InkCanvasView.inkPasteboardType)
        destinationDoc.undoManager?.beginUndoGrouping()
        try expect(destinationCanvas.pasteSelection(from:board),"Mixed PNG fixture paste failed")
        destinationDoc.undoManager?.endUndoGrouping()
        let exportObjects = Array(destinationDoc.state.note.strokes.suffix(2))
        let exportImage = exportObjects[0]
        let a = exportImage.samples[0].point, b = exportImage.samples[1].point
        let exportedRect = CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(b.x-a.x),height:abs(b.y-a.y))
        let crop = exportObjects.reduce(CGRect.null){$0.union($1.bounds)}.insetBy(dx:-8,dy:-8).integral
        destinationDoc.undoManager?.beginUndoGrouping()
        destinationDoc.append(InkStroke(color:InkColor(1,0,1),width:8,samples:[InkSample(x:exportedRect.midX,y:exportedRect.minY+exportedRect.height/4,time:3)]))
        destinationDoc.undoManager?.endUndoGrouping()
        let beforePNG = destinationDoc.state.note
        let undoBeforePNG = destinationDoc.undoManager?.canUndo
        let copiedPNG = try destinationCanvas.copyPNG(to:board)
        try expect(copiedPNG,"PNG clipboard copy failed")
        let exportedPNG = board.data(forType:.png)!
        let exportedBitmap = NSBitmapImageRep(data:exportedPNG)!
        try expect(exportedBitmap.pixelsWide == Int(crop.width*2) && exportedBitmap.pixelsHigh == Int(crop.height*2),"PNG crop/resolution incorrect")
        func exportedColor(_ point:CGPoint) -> NSColor {
            exportedBitmap.colorAt(x:Int((point.x-crop.minX)*2),y:Int((point.y-crop.minY)*2))!.usingColorSpace(.deviceRGB)!
        }
        let upper = exportedColor(CGPoint(x:exportedRect.midX,y:exportedRect.minY+exportedRect.height/4))
        let lower = exportedColor(CGPoint(x:exportedRect.midX,y:exportedRect.minY+exportedRect.height*3/4))
        let middle = exportedColor(CGPoint(x:exportedRect.midX,y:exportedRect.midY))
        try expect(upper.redComponent > 0.8 && upper.blueComponent < 0.2 && lower.blueComponent > 0.8 && lower.redComponent < 0.2,
                   "Exported image was flipped or included unselected ink: upper=\(upper) lower=\(lower) middle=\(middle)")
        try expect(middle.greenComponent > 0.8 && middle.redComponent < 0.2,"PNG lost overlapping selected pen")
        let pngURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at:pngURL) }
        try destinationCanvas.writeSelectionPNG(to:pngURL)
        let diskPNG = try Data(contentsOf:pngURL)
        try expect(diskPNG == exportedPNG,"Exported file differs from PNG clipboard")
        try expect(destinationDoc.state.note == beforePNG && destinationDoc.undoManager?.canUndo == undoBeforePNG && destinationDoc.state.hasSelection,
                   "PNG export changed document/undo/selection")
        func contextEvent(_ point:CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with:.rightMouseDown,location:destinationCanvas.convert(point,to:nil),modifierFlags:[],
                timestamp:1390,windowNumber:0,context:nil,eventNumber:0,clickCount:1,pressure:0)!
        }
        guard let contextMenu = destinationCanvas.menu(for:contextEvent(CGPoint(x:exportedRect.midX,y:exportedRect.midY))),
              contextMenu.items.map(\.title) == ["복사","생성","회전"],
              let copyMenu = contextMenu.items[0].submenu,
              let createMenu = contextMenu.items[1].submenu else { throw Failure(message:"Selection context menu missing") }
        try expect(copyMenu.items.map(\.title) == ["PNG 클립보드 복사","PNG 파일 저장…"],"PNG context choices incorrect")
        try expect(copyMenu.items[0].target === destinationCanvas && copyMenu.items[0].action == NSSelectorFromString("contextCopyPNG:") &&
                   copyMenu.items[1].target === destinationCanvas && copyMenu.items[1].action == NSSelectorFromString("contextSavePNG:"),
                   "Context PNG actions not connected")
        try expect(destinationCanvas.menu(for:contextEvent(CGPoint(x:crop.minX-30,y:crop.minY-30))) == nil,"Context menu opened outside selection")
        let beforeContextStickers = Set(StickerLibrary.shared.stickers.map(\.id))
        createMenu.performActionForItem(at:0)
        let createdContextStickers = StickerLibrary.shared.stickers.filter{!beforeContextStickers.contains($0.id)}
        try expect(createdContextStickers.count == 1 && destinationDoc.state.showStickers,"Context sticker creation failed")
        let stickerDataFromDisk = try StickerLibrary.shared.data(for:createdContextStickers[0])
        let objectSticker = try PropertyListDecoder().decode(ObjectSticker.self,from:stickerDataFromDisk)
        let storedObjects = try NoteFile.decode(objectSticker.objects).strokes
        try expect(storedObjects.count == 2 && storedObjects.contains { $0.imagePNG != nil }
                   && storedObjects.contains { $0.imagePNG == nil } && destinationDoc.state.note == beforePNG,
                   "Mixed selection was not saved as original objects")
        let objectStickerDoc = NoteDocument()
        let objectStickerCanvas = InkCanvasView(state:objectStickerDoc.state)
        try StickerLibrary.shared.remove(createdContextStickers[0])
        try expect(objectStickerCanvas.insertSticker(stickerDataFromDisk),"Object sticker could not be inserted")
        let insertedObjects = objectStickerDoc.state.note.strokes
        try expect(insertedObjects.map(\.tool) == storedObjects.map(\.tool)
                   && insertedObjects.map(\.imagePNG) == storedObjects.map(\.imagePNG)
                   && Set(insertedObjects.map(\.id)).isDisjoint(with:storedObjects.map(\.id)),
                   "Sticker insertion did not preserve separate objects with fresh IDs")
        destinationDoc.state.showStickers = false
        let lockedIDs = Set(exportObjects.map(\.id))
        let lockBitmap = destinationCanvas.bitmapImageRepForCachingDisplay(in:destinationCanvas.bounds)!
        destinationCanvas.cacheDisplay(in:destinationCanvas.bounds,to:lockBitmap)
        guard let lockButton = destinationCanvas.subviews.compactMap({$0 as? NSButton}).first else {
            throw Failure(message:"Selection lock button missing")
        }
        try expect(!lockButton.isHidden,"Selection lock button hidden")
        let buttonPreview = lockButton.bitmapImageRepForCachingDisplay(in:lockButton.bounds)!
        lockButton.cacheDisplay(in:lockButton.bounds,to:buttonPreview)
        try buttonPreview.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/lightnote-lock-button-preview.png"))
        let center = buttonPreview.colorAt(x:buttonPreview.pixelsWide/2,y:buttonPreview.pixelsHigh/2)!.usingColorSpace(.deviceRGB)!
        try expect(center.alphaComponent > 0.95,"Lock button has no opaque background")
        destinationDoc.undoManager?.beginUndoGrouping()
        lockButton.performClick(nil)
        destinationDoc.undoManager?.endUndoGrouping()
        let lockedNote = destinationDoc.state.note
        try expect(lockedNote.strokes.filter{lockedIDs.contains($0.id)}.allSatisfy(\.isLocked),"Lock button did not lock selected objects")
        destinationDoc.moveStrokes(ids:lockedIDs,by:CGSize(width:40,height:30))
        destinationDoc.transformStrokes(ids:lockedIDs,using:CGAffineTransform(scaleX:2,y:2))
        destinationDoc.eraseStrokes(ids:lockedIDs)
        try expect(destinationDoc.state.note == lockedNote,"Locked objects moved/resized/deleted")
        let savedLocked = try NoteFile.decode(destinationDoc.data(ofType:"com.lightnote.note"))
        try expect(savedLocked == lockedNote,"Lock did not survive save")
        destinationDoc.undoInk(nil)
        try expect(destinationDoc.state.note == beforePNG,"Lock undo failed")
        destinationDoc.redoInk(nil)
        try expect(destinationDoc.state.note == lockedNote,"Lock redo failed")
        destinationDoc.undoManager?.beginUndoGrouping()
        lockButton.performClick(nil)
        destinationDoc.undoManager?.endUndoGrouping()
        try expect(destinationDoc.state.note == beforePNG,"Unlock button failed")
        destinationCanvas.cacheDisplay(in:destinationCanvas.bounds,to:lockBitmap)
        let buttonBeforeDrag = lockButton.frame
        func selectionDragEvent(_ type:NSEvent.EventType,_ point:CGPoint,_ time:Double) -> NSEvent {
            // This check expects the exact pointer offset even near other pasted objects.
            NSEvent.mouseEvent(with:type,location:destinationCanvas.convert(point,to:nil),modifierFlags:.option,timestamp:time,
                windowNumber:0,context:nil,eventNumber:0,clickCount:1,pressure:0)!
        }
        let dragStart = CGPoint(x:exportedRect.midX,y:exportedRect.midY)
        let dragEnd = CGPoint(x:dragStart.x+40,y:dragStart.y+25)
        destinationDoc.undoManager?.beginUndoGrouping()
        destinationCanvas.mouseDown(with:selectionDragEvent(.leftMouseDown,dragStart,1400))
        destinationCanvas.mouseDragged(with:selectionDragEvent(.leftMouseDragged,dragEnd,1401))
        try expect(abs(lockButton.frame.minX-buttonBeforeDrag.minX-40) < 0.01 && abs(lockButton.frame.minY-buttonBeforeDrag.minY-25) < 0.01,
                   "Lock button did not follow live selection drag")
        try expect(lockButton.frame.size == CGSize(width:36,height:26),"Lock button size was not reduced")
        destinationCanvas.mouseUp(with:selectionDragEvent(.leftMouseUp,dragEnd,1402))
        destinationDoc.undoManager?.endUndoGrouping()
        destinationCanvas.cacheDisplay(in:destinationCanvas.bounds,to:lockBitmap)
        try expect(abs(lockButton.frame.minX-buttonBeforeDrag.minX-40) < 0.01 && abs(lockButton.frame.minY-buttonBeforeDrag.minY-25) < 0.01,
                   "Lock button jumped after move commit")
        destinationDoc.updateChangeCount(.changeCleared); destinationDoc.close()
        canvas.keyDown(with: toolKey("q", code: 12))
        try expect(doc.state.tool == .freeArrow, "Q did not select free arrow")
        let freeBefore = doc.state.note.strokes
        begin()
        canvas.mouseDown(with: event(.leftMouseDown, 3000, 2050, 1100))
        for (i,p) in [CGPoint(x:3020,y:2010),CGPoint(x:3080,y:1990),CGPoint(x:3140,y:2030),CGPoint(x:3190,y:2100)].enumerated() {
            canvas.mouseDragged(with: event(.leftMouseDragged,p.x,p.y,1101+Double(i)))
        }
        canvas.mouseUp(with:event(.leftMouseUp,3230,2150,1106)); end()
        let free = doc.state.note.strokes.last!
        try expect(free.tool == "freeArrow" && free.samples.count == 6 && free.freeArrowHead.count == 3, "Free arrow lost curve or head")
        let freeSaved = try NoteFile.decode(doc.data(ofType:"com.lightnote.note"))
        try expect(freeSaved.strokes.last == free, "Free arrow save failed")
        doc.undoInk(nil); try expect(doc.state.note.strokes == freeBefore, "Free arrow not one undo action")
        doc.redoInk(nil); try expect(doc.state.note.strokes.last == free, "Free arrow redo failed")
        canvas.keyDown(with:toolKey("v",code:9)); canvas.keyDown(with:toolKey("\u{1b}",code:53))
        let wing = free.freeArrowHead[0], tip = free.freeArrowHead[1]
        let hit = CGPoint(x:(wing.x+tip.x)/2,y:(wing.y+tip.y)/2)
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,hit.x-0.5,hit.y-0.5,1110))
        canvas.mouseDragged(with:event(.leftMouseDragged,hit.x+0.5,hit.y+0.5,1111))
        canvas.mouseUp(with:event(.leftMouseUp,hit.x+0.5,hit.y+0.5,1112)); end()
        try expect(doc.state.hasSelection, "Arrowhead could not be selected")
        begin(); canvas.keyDown(with:toolKey("\u{7f}",code:51)); end()
        try expect(!doc.state.note.strokes.contains{$0.id == free.id}, "Selected free arrow delete failed")
        doc.undoInk(nil); try expect(doc.state.note.strokes.last == free, "Free arrow deletion undo failed")
        canvas.keyDown(with: toolKey("p",code:35))
        func shiftFlags(_ down: Bool) -> NSEvent {
            let raw = CGEvent(keyboardEventSource:nil,virtualKey:56,keyDown:down)!
            raw.type = .flagsChanged; raw.flags = down ? .maskShift : []
            return NSEvent(cgEvent:raw)!
        }
        let beforeLine = doc.state.note.strokes
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,3000,1800,1200,modifiers:.shift))
        canvas.mouseDragged(with:event(.leftMouseDragged,3020,1740,1201,modifiers:.shift))
        canvas.mouseDragged(with:event(.leftMouseDragged,3100,1900,1202,modifiers:.shift))
        try expect(canvas.displayedStroke?.samples.count == 2, "Shift pen preview is not straight")
        canvas.flagsChanged(with:shiftFlags(false))
        try expect(canvas.displayedStroke?.samples.count == 3, "Shift release did not restore free preview")
        canvas.flagsChanged(with:shiftFlags(true))
        try expect(canvas.displayedStroke?.samples.count == 2, "Shift press without mouse movement did not constrain")
        canvas.mouseUp(with:event(.leftMouseUp,3150,1870,1203,modifiers:.shift)); end()
        let line = doc.state.note.strokes.last!
        try expect(line.tool == "pen" && line.samples.count == 2 && line.samples.first!.point == CGPoint(x:3000,y:1800) && line.samples.last!.point == CGPoint(x:3150,y:1870), "Shift line lost anchored endpoints")
        let savedLine = try NoteFile.decode(doc.data(ofType:"com.lightnote.note"))
        try expect(savedLine.strokes.last == line, "Shift line save failed")
        doc.undoInk(nil); try expect(doc.state.note.strokes == beforeLine,"Shift line undo not atomic")
        doc.redoInk(nil); try expect(doc.state.note.strokes.last == line,"Shift line redo failed")
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,3000,1800,1210))
        canvas.mouseDragged(with:event(.leftMouseDragged,3020,1740,1211))
        canvas.mouseDragged(with:event(.leftMouseDragged,3100,1900,1212))
        canvas.flagsChanged(with:shiftFlags(true))
        try expect(canvas.displayedStroke?.samples.count == 2,"Mid-stroke Shift did not straighten")
        canvas.mouseUp(with:event(.leftMouseUp,3150,1870,1213,modifiers:.shift)); end()
        try expect(doc.state.note.strokes.last!.samples.count == 2,"Mid-stroke line was not committed straight")
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,3000,1800,1220,modifiers:.shift))
        canvas.mouseDragged(with:event(.leftMouseDragged,3020,1740,1221,modifiers:.shift))
        canvas.flagsChanged(with:shiftFlags(false))
        canvas.mouseDragged(with:event(.leftMouseDragged,3100,1900,1222))
        canvas.mouseUp(with:event(.leftMouseUp,3150,1870,1223)); end()
        try expect(doc.state.note.strokes.last!.samples.count == 4,"Released Shift pen remained constrained")
        canvas.keyDown(with:toolKey("q",code:12))
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,3000,1800,1230,modifiers:.shift))
        canvas.mouseDragged(with:event(.leftMouseDragged,3020,1740,1231,modifiers:.shift))
        canvas.mouseDragged(with:event(.leftMouseDragged,3100,1900,1232,modifiers:.shift))
        canvas.mouseUp(with:event(.leftMouseUp,3150,1870,1233,modifiers:.shift)); end()
        try expect(doc.state.note.strokes.last!.tool == "freeArrow" && doc.state.note.strokes.last!.samples.count == 4,"Shift changed Q free arrow behavior")
        doc.state.selectTool(.pen)
        func commandFlags(_ down: Bool) -> NSEvent {
            let raw = CGEvent(keyboardEventSource:nil,virtualKey:55,keyDown:down)!
            raw.type = .flagsChanged; raw.flags = down ? .maskCommand : []
            return NSEvent(cgEvent:raw)!
        }
        let countBeforeCommand = doc.state.note.strokes.count
        canvas.flagsChanged(with:commandFlags(true))
        try expect(doc.state.tool == .selection,"Command did not select")
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,2990,1730,1240,modifiers:.command))
        canvas.mouseDragged(with:event(.leftMouseDragged,3160,1910,1241,modifiers:.command))
        canvas.flagsChanged(with:commandFlags(false))
        try expect(doc.state.tool == .selection,"Command release interrupted selection drag")
        canvas.mouseUp(with:event(.leftMouseUp,3160,1910,1242)); end()
        try expect(doc.state.tool == .selection && doc.state.hasSelection && doc.state.note.strokes.count == countBeforeCommand,
                   "Command selection did not persist or added ink")
        doc.state.selectTool(.eraser)
        canvas.flagsChanged(with:commandFlags(true))
        canvas.flagsChanged(with:commandFlags(false))
        try expect(doc.state.tool == .eraser,"Empty Command selection did not restore eraser")
        doc.state.selectTool(.pen)
        canvas.flagsChanged(with:commandFlags(true))
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,10,10,1250,modifiers:.command))
        canvas.mouseDragged(with:event(.leftMouseDragged,11,11,1251,modifiers:.command))
        canvas.mouseUp(with:event(.leftMouseUp,11,11,1252,modifiers:.command)); end()
        try expect(doc.state.tool == .pen && !doc.state.hasSelection,"Empty marquee did not restore pen")
        canvas.flagsChanged(with:commandFlags(false))
        doc.state.selectTool(.selection)
        canvas.flagsChanged(with:commandFlags(true))
        canvas.flagsChanged(with:commandFlags(false))
        try expect(doc.state.tool == .selection,"Command changed persistent V selection")
        canvas.keyDown(with:toolKey("p",code:35))
        try expect(doc.state.tool == .pen,"P did not leave Command selection")
        doc.state.selectTool(.ellipse)
        canvas.flagsChanged(with:commandFlags(true))
        try expect(doc.state.tool == .ellipse,"Command broke constrained shape tool")
        canvas.flagsChanged(with:commandFlags(false))
        doc.state.selectTool(.pen)
        let contact = penEvent(.leftMouseDragged, at: CGPoint(x: 3100, y: 1800), pressure: 0.5, time: 1301, in: canvas)
        try expect(contact.subtype == .tabletPoint && contact.pressure > 0,"Tablet fixture lost pressure")
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,3000,1800,1300))
        canvas.mouseDragged(with:contact)
        canvas.mouseDragged(with: penEvent(.leftMouseDragged, at: CGPoint(x: 3110, y: 1810), pressure: 0, time: 1302, in: canvas))
        canvas.mouseUp(with:event(.leftMouseUp,3120,1820,1303)); end()
        let tabletStroke = doc.state.note.strokes.last!
        try expect(tabletStroke.samples.count == 2 && tabletStroke.samples.last!.point == CGPoint(x:3100,y:1800),
                   "Tablet lift appended a hover tail")
        begin()
        canvas.mouseDown(with:event(.leftMouseDown,3000,1800,1310))
        canvas.mouseDragged(with:event(.leftMouseDragged,3100,1800,1311))
        canvas.mouseUp(with:event(.leftMouseUp,3120,1820,1312)); end()
        try expect(doc.state.note.strokes.last!.samples.last!.point == CGPoint(x:3120,y:1820),
                   "Tablet filtering truncated an ordinary mouse endpoint")
        let pageDoc = NoteDocument()
        let pageCanvas = InkCanvasView(state:pageDoc.state)
        pageDoc.undoManager?.groupsByEvent = false
        let pageHeight = pageDoc.state.note.pageHeight
        try expect(pageCanvas.frame.height == pageHeight && pageDoc.state.workspacePageCount == 1,"Blank note created extra page")
        func pageEvent(_ type:NSEvent.EventType,_ y:Double,_ time:Double) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:pageCanvas.convert(CGPoint(x:100,y:y),to:nil),modifierFlags:[],timestamp:time,windowNumber:0,
                context:nil,eventNumber:0,clickCount:1,pressure:0)!
        }
        pageDoc.undoManager?.beginUndoGrouping()
        pageCanvas.mouseDown(with:pageEvent(.leftMouseDown,pageHeight-20,1500))
        pageCanvas.mouseDragged(with:pageEvent(.leftMouseDragged,pageHeight+20,1501))
        pageCanvas.mouseUp(with:pageEvent(.leftMouseUp,pageHeight+40,1502))
        pageDoc.undoManager?.endUndoGrouping()
        try expect(pageDoc.state.workspacePageCount == 2 && pageCanvas.frame.height == pageHeight*2,"Crossing lower boundary did not append a full page")
        try expect(pageDoc.state.note.strokes.count == 1 && pageDoc.state.note.strokes[0].samples.count == 3,"Page boundary split a stroke")
        let guideRect = CGRect(x:0,y:pageHeight-30,width:300,height:100)
        let guideBitmap = pageCanvas.bitmapImageRepForCachingDisplay(in:guideRect)!
        pageCanvas.cacheDisplay(in:guideRect,to:guideBitmap)
        try guideBitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/lightnote-pages-preview.png"))
        let pagesSaved = try pageDoc.data(ofType:"com.lightnote.note")
        let reopenedPages = NoteDocument()
        try reopenedPages.read(from:pagesSaved,ofType:"com.lightnote.note")
        let reopenedCanvas = InkCanvasView(state:reopenedPages.state)
        try expect(reopenedCanvas.frame.height == pageHeight*2 && reopenedPages.state.note == pageDoc.state.note,"Pages/ink did not survive reopening")
        let nearBoundaryDoc = NoteDocument()
        let nearBoundaryNote = NoteFile(strokes:[InkStroke(samples:[InkSample(x:100,y:pageHeight-10,time:1)])])
        try nearBoundaryDoc.read(from:nearBoundaryNote.encoded(),ofType:"com.lightnote.note")
        let nearBoundaryCanvas = InkCanvasView(state:nearBoundaryDoc.state)
        try expect(nearBoundaryCanvas.frame.height == pageHeight,"Reopening near the boundary added a spurious page")
        nearBoundaryDoc.updateChangeCount(.changeCleared); nearBoundaryDoc.close()
        pageDoc.updateChangeCount(.changeCleared); pageDoc.close()
        reopenedPages.updateChangeCount(.changeCleared); reopenedPages.close()
        let stickersFolder = FileManager.default.temporaryDirectory.appendingPathComponent("LightNote-stickers-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:stickersFolder) }
        let stickerLibrary = StickerLibrary(directory:stickersFolder)
        let sticker = try stickerLibrary.add(data:png,name:"테스트")
        let duplicateSticker = try stickerLibrary.add(data:png,name:"테스트")
        try expect(sticker.id != duplicateSticker.id && stickerLibrary.stickers.count == 2,"Sticker registration overwrote an existing item")
        let reopenedLibrary = StickerLibrary(directory:stickersFolder)
        try expect(reopenedLibrary.stickers.count == 2 && reopenedLibrary.stickers.allSatisfy{$0.thumbnail.size.width > 0},"Sticker library did not survive reload")
        do {
            _ = try stickerLibrary.add(data:Data("invalid image".utf8),name:"잘못된 이미지")
            throw Failure(message:"Invalid sticker was accepted")
        } catch is Failure { throw Failure(message:"Invalid sticker was accepted") }
          catch { /* Expected validation error. */ }
        try expect(stickerLibrary.stickers.count == 2,"Invalid sticker changed library")
        let stickerDoc = NoteDocument()
        let stickerCanvas = InkCanvasView(state:stickerDoc.state)
        stickerDoc.undoManager?.groupsByEvent = false
        let stickerData = try stickerLibrary.data(for:sticker)
        stickerDoc.undoManager?.beginUndoGrouping()
        try expect(stickerCanvas.insertSticker(stickerData),"Sticker insertion failed")
        stickerDoc.undoManager?.endUndoGrouping()
        let insertedSticker = stickerDoc.state.note.strokes[0]
        try expect(insertedSticker.tool == "image" && insertedSticker.imagePNG == png && stickerDoc.state.hasSelection,
                   "Inserted sticker lost image or selection")
        stickerDoc.undoInk(nil)
        try expect(stickerDoc.state.note.strokes.isEmpty,"Sticker insert undo failed")
        stickerDoc.redoInk(nil)
        try expect(stickerDoc.state.note.strokes == [insertedSticker],"Sticker insert redo failed")
        stickerDoc.undoManager?.beginUndoGrouping()
        try expect(stickerCanvas.insertSticker(stickerData),"Repeated sticker insertion failed")
        stickerDoc.undoManager?.endUndoGrouping()
        try expect(Set(stickerDoc.state.note.strokes.map(\.id)).count == 2,"Repeated sticker reused object ID")
        let savedStickers = try NoteFile.decode(stickerDoc.data(ofType:"com.lightnote.note"))
        try stickerLibrary.remove(sticker)
        try expect(stickerLibrary.stickers.count == 1 && savedStickers.strokes.allSatisfy{$0.imagePNG == png},
                   "Deleting library item changed embedded stickers")
        let jpegData = NSMutableData()
        let jpegDestination = CGImageDestinationCreateWithData(jpegData,"public.jpeg" as CFString,1,nil)!
        CGImageDestinationAddImage(jpegDestination,NSBitmapImageRep(data:png)!.cgImage!,[kCGImagePropertyOrientation:6] as CFDictionary)
        try expect(CGImageDestinationFinalize(jpegDestination),"Oriented JPEG fixture failed")
        let rotatedSticker = try stickerLibrary.add(data:jpegData as Data,name:"회전 이미지")
        let rotatedBitmap = NSBitmapImageRep(data:try stickerLibrary.data(for:rotatedSticker))!
        try expect(rotatedBitmap.pixelsWide == 20 && rotatedBitmap.pixelsHigh == 40,"Sticker import ignored image orientation")
        for x in 0..<20 { for y in 0..<20 {
            let pixel = bitmap.bitmapData! + y*bitmap.bytesPerRow+x*4
            pixel[0] = 0; pixel[1] = 0; pixel[2] = 0; pixel[3] = 0
        } }
        let transparentPNG = bitmap.representation(using:.png,properties:[:])!
        let transparentSticker = try stickerLibrary.add(data:transparentPNG,name:"투명 스티커")
        let transparentSaved = try stickerLibrary.data(for:transparentSticker)
        try expect(transparentSaved == transparentPNG && NSBitmapImageRep(data:transparentSaved)!.colorAt(x:5,y:5)!.alphaComponent == 0,
                   "Transparent sticker lost its alpha channel")
        stickerDoc.updateChangeCount(.changeCleared); stickerDoc.close()
        print("Verified: Shift pen line/press/release/mid-stroke/undo/redo/save; Q free-arrow drawing/head-selection/delete/undo/redo/save; 100 taps; 2002-sample stroke; mid-stroke save continuity; style; undo/redo; interruption; dot pixels; grid pixels/style undo/redo; stroke eraser click/sweep/undo/redo/keys; rectangle selection/move/undo/redo/save; zoom transforms/ink/eraser/reset; outer viewport grid/input/reopen; shapes/command circle/corner resize/undo/redo; laser hold/release/expiry/non-persistence; managed note automatic save/reopen; disk roundtrip; corrupt read")
        doc.updateChangeCount(.changeCleared)
        doc.close()
    }
}


extension AppSelfTest {
    /// Synthetic save workload only: does not open or modify personal documents.
    static func benchmarkSaving() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LightNote-save-benchmark-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        @MainActor final class Heartbeat {
            var last = ProcessInfo.processInfo.systemUptime
            var maxGap = 0.0
            func tick() {
                let now = ProcessInfo.processInfo.systemUptime
                maxGap = max(maxGap, now-last); last = now
            }
            func reset() { last = ProcessInfo.processInfo.systemUptime; maxGap = 0 }
        }
        let beat = Heartbeat()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated { beat.tick() }
        }
        defer { timer.invalidate() }
        let applied = CommandLine.arguments.contains("--save-benchmark-applied")
        print("SAVE_BENCHMARK optimized=\(!_isDebugAssertConfiguration()) heartbeat_ms=5 samples_per_stroke=100 repeats=3")
        print("strokes,bytes,mode,run,elapsed_ms,max_main_gap_ms")
        for count in [1000, 10000, 20000] {
            let doc = NoteDocument()
            doc.state.note.strokes = (0..<count).map { i in
                InkStroke(samples: (0..<100).map { j in
                    InkSample(x: Double(i%100)*6+Double(j)*0.2,
                              y: Double(i/100)*4+sin(Double(j)*0.1)*10,
                              time: Double(i)+Double(j)*0.001, pressure: 0.5)
                })
            }
            for run in 1...3 {
                for mode in (applied ? ["appkit_async"] : ["main_encode", "main_safe_save", "background_prototype"]) {
                    try await Task.sleep(for: .milliseconds(20))
                    beat.reset()
                    let start = ProcessInfo.processInfo.systemUptime
                    let bytes: Int
                    if mode == "main_encode" {
                        bytes = try doc.data(ofType: "com.lightnote.note").count
                    } else if mode == "main_safe_save" {
                        try doc.persistNow(directory: directory)
                        bytes = try doc.fileURL!.resourceValues(forKeys: [.fileSizeKey]).fileSize!
                    } else if mode == "appkit_async" {
                        try await doc.persistLatest(directory: directory)
                        bytes = try doc.fileURL!.resourceValues(forKeys: [.fileSizeKey]).fileSize!
                    } else {
                        let snapshot = doc.state.note
                        let url = directory.appendingPathComponent("prototype.lightnote")
                        let worker = Task.detached(priority: .utility) {
                            let data = try snapshot.encoded()
                            try data.write(to: url, options: .atomic)
                            return data.count
                        }
                        bytes = try await worker.value
                    }
                    let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
                    try await Task.sleep(for: .milliseconds(15))
                    print(String(format: "%d,%d,%@,%d,%.2f,%.2f", count, bytes, mode, run, elapsed, beat.maxGap*1000))
                }
            }
            // Prove value snapshots do not acquire later input while a worker owns them.
            let snapshot = doc.state.note
            let url = directory.appendingPathComponent("concurrent.lightnote")
            let worker = Task.detached(priority: .utility) {
                let data = try snapshot.encoded()
                try data.write(to: url, options: .atomic)
            }
            let extra = InkStroke(samples: [InkSample(x: 12, y: 34, time: 99)])
            doc.state.note.strokes.append(extra)
            try await worker.value
            let saved = try NoteFile.decode(Data(contentsOf: url))
            guard saved == snapshot, doc.state.note.strokes.count == count+1 else {
                throw Failure(message: "Concurrent snapshot changed or later input lost")
            }
            try doc.persistNow(directory: directory)
            let latest = try NoteFile.decode(Data(contentsOf: doc.fileURL!))
            guard latest == doc.state.note else { throw Failure(message: "Latest save omitted input") }
            doc.updateChangeCount(.changeCleared); doc.close()
            print("SNAPSHOT_CHECK_PASSED strokes=\(count)")
        }
        print("SAVE_BENCHMARK_PASSED")
    }
}


@MainActor
private final class SaveCloseProbe: NSObject {
    var allowed: Bool?
    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        allowed = shouldClose
    }
}

extension AppSelfTest {
    static func testBackgroundSaving() async throws {
        func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw Failure(message: message) }
        }
        func waitFor(_ label: String, _ predicate: () -> Bool) async throws {
            for _ in 0..<1000 {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw Failure(message: "Timed out waiting for asynchronous save: \(label)")
        }
        final class Gate: Sendable {
            let started = OSAllocatedUnfairLock(initialState: false)
            let threads = OSAllocatedUnfairLock(initialState: [Bool]())
            let counts = OSAllocatedUnfairLock(initialState: [Int]())
            let release = DispatchSemaphore(value: 0)
            func observe(_ note: NoteFile, _ main: Bool) throws {
                threads.withLock { $0.append(main) }
                let first = counts.withLock { counts in counts.append(note.strokes.count); return counts.count == 1 }
                if first {
                    started.withLock { $0 = true }
                    if release.wait(timeout: .now()+10) == .timedOut {
                        throw Failure(message: "Save test gate timed out")
                    }
                }
            }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightNote-async-tests-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let oldDelay = NSDocumentController.shared.autosavingDelay
        NSDocumentController.shared.autosavingDelay = 60
        defer { NSDocumentController.shared.autosavingDelay = oldDelay }
        var documents: [NoteDocument] = []
        defer {
            for doc in documents {
                doc.observeSavesForTesting(nil)
                doc.updateChangeCount(.changeCleared); doc.close()
            }
        }
        func makeDocument() throws -> NoteDocument {
            let doc = NoteDocument()
            NSDocumentController.shared.addDocument(doc)
            doc.makeWindowControllers()
            doc.undoManager?.groupsByEvent = false
            try doc.persistNow(directory: folder)
            documents.append(doc)
            return doc
        }
        func edit(_ doc: NoteDocument, _ x: Double) {
            doc.undoManager?.beginUndoGrouping()
            doc.append(InkStroke(samples: [InkSample(x: x, y: 10, time: x)]))
            doc.undoManager?.endUndoGrouping()
        }
        func disk(_ doc: NoteDocument) throws -> NoteFile {
            try NoteFile.decode(Data(contentsOf: doc.fileURL!))
        }
        let untitled = NoteDocument()
        NSDocumentController.shared.addDocument(untitled)
        documents.append(untitled)
        let initialThreads = OSAllocatedUnfairLock(initialState: [Bool]())
        untitled.observeSavesForTesting { _, main in initialThreads.withLock { $0.append(main) } }
        untitled.state.note.strokes = [InkStroke(samples: [InkSample(x: 1, y: 2, time: 3)])]
        try await untitled.persistLatest(directory: folder)
        try check(try disk(untitled) == untitled.state.note, "Initial asynchronous contents mismatch")
        try check(untitled.fileURL?.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path,
                  "Initial asynchronous assignment escaped isolated directory")
        try check(initialThreads.withLock { !$0.isEmpty && $0.allSatisfy { !$0 } }, "Initial save encoded on main thread")
        untitled.observeSavesForTesting(nil)
        let doc = try makeDocument()
        edit(doc, 1)
        try check(doc.hasUnautosavedChanges, "AppKit did not mark completed undo group dirty (manager=\(doc.undoManager != nil), canUndo=\(doc.undoManager?.canUndo ?? false))")
        let firstSnapshot = doc.state.note
        let gate = Gate()
        defer { gate.release.signal() }
        doc.observeSavesForTesting { try gate.observe($0, $1) }
        let saving = Task { try await doc.autosave(withImplicitCancellability: false) }
        try await waitFor("snapshot") { gate.started.withLock { $0 } }
        // This executes on the main actor while the writing thread is held open.
        edit(doc, 2)
        doc.undoManager?.beginUndoGrouping()
        doc.moveStrokes(ids: [firstSnapshot.strokes[0].id], by: CGSize(width: 3, height: 4))
        doc.undoManager?.endUndoGrouping()
        gate.release.signal()
        try await saving.value
        try check(try disk(doc) == firstSnapshot, "Autosave changed immutable snapshot")
        try check(doc.hasUnautosavedChanges, "Old autosave cleared newer input")
        try check(gate.threads.withLock { !$0.isEmpty && $0.allSatisfy { !$0 } }, "Autosave encoded on main thread")
        try await doc.persistLatest()
        try check(try disk(doc) == doc.state.note && !doc.hasUnautosavedChanges, "Latest flush lost input")

        edit(doc, 999)
        doc.undoInk(nil)
        try check(!doc.hasUnautosavedChanges, "Undo to saved contents remained dirty")
        doc.redoInk(nil)
        try check(doc.hasUnautosavedChanges, "Redo failed to mark changes dirty")
        doc.undoInk(nil)
        let ordered = Gate()
        defer { ordered.release.signal() }
        doc.observeSavesForTesting { try ordered.observe($0, $1) }
        edit(doc, 3)
        let earlier = Task { try await doc.persistLatest() }
        try await waitFor("ordered") { ordered.started.withLock { $0 } }
        edit(doc, 4)
        // AppKit can synchronously wait for an earlier activity at save entry.
        // Release off-main so this test also catches any main-queue deadlock.
        DispatchQueue.global().asyncAfter(deadline: .now()+0.1) { ordered.release.signal() }
        let later = Task { try await doc.persistLatest() }
        try await earlier.value; try await later.value
        try check(try disk(doc) == doc.state.note, "Earlier save overwrote later input")
        try check(ordered.counts.withLock { $0.first == 3 && $0.last == 4 && $0 == $0.sorted() }, "Writes were out of order")

        let closing = Gate()
        defer { closing.release.signal() }
        doc.observeSavesForTesting { try closing.observe($0, $1) }
        edit(doc, 5)
        let beforeClose = Task { try await doc.autosave(withImplicitCancellability: false) }
        try await waitFor("closing-save") { closing.started.withLock { $0 } }
        edit(doc, 6)
        let probe = SaveCloseProbe()
        DispatchQueue.global().asyncAfter(deadline: .now()+0.1) { closing.release.signal() }
        // Dispatch like an AppKit menu/window event, outside an executing Swift task.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                doc.canClose(withDelegate: probe, shouldClose: #selector(SaveCloseProbe.document(_:shouldClose:contextInfo:)), contextInfo: nil)
            }
        }
        try await waitFor("close-callback") { probe.allowed != nil }
        try await beforeClose.value
        try check(probe.allowed == true && (try disk(doc)) == doc.state.note, "Close approved before latest input saved")
        doc.observeSavesForTesting(nil)

        // Simulate quit/relaunch through the exact shared production flush path.
        let other = try makeDocument()
        edit(doc, 7); edit(other, 20)
        let quitting = Gate()
        defer { quitting.release.signal() }
        other.observeSavesForTesting { try quitting.observe($0, $1) }
        let delegate = NSApp.delegate as! AppDelegate
        let quitFlush = Task { try await delegate.flushDocumentsBeforeExit() }
        try await waitFor("quit-flush") { quitting.started.withLock { $0 } }
        edit(doc, 8) // The first document was saved before the second one began.
        quitting.release.signal()
        try await quitFlush.value
        try check(try disk(doc) == doc.state.note && (try disk(other)) == other.state.note, "Quit flush omitted edits across documents")
        try check(!doc.hasUnautosavedChanges && !other.hasUnautosavedChanges, "Quit flush left unsaved changes")
        other.observeSavesForTesting(nil)

        let previous = try Data(contentsOf: doc.fileURL!)
        edit(doc, 9)
        doc.observeSavesForTesting { _, _ in throw CocoaError(.fileWriteUnknown) }
        do {
            try await delegate.flushDocumentsBeforeExit()
            throw Failure(message: "Failed save permitted quit flush")
        } catch is CocoaError { }
        try check(doc.hasUnautosavedChanges, "Failed save cleared dirty state")
        try check(try Data(contentsOf: doc.fileURL!) == previous, "Failed save damaged previous file")
        doc.observeSavesForTesting(nil)
        do {
            try await doc.save(to: folder.appendingPathComponent("missing/child/note.lightnote"), ofType: "com.lightnote.note", for: .saveToOperation)
            throw Failure(message: "Missing-parent write unexpectedly succeeded")
        } catch is CocoaError { }
        try check(doc.hasUnautosavedChanges && (try Data(contentsOf: doc.fileURL!)) == previous, "Filesystem error lost original or dirty state")
        try await delegate.flushDocumentsBeforeExit()
        try check(try disk(doc) == doc.state.note, "Retry after write failure did not save")

        // Verify the actual scheduled autosave timer, not just explicit save calls.
        NSDocumentController.shared.autosavingDelay = 0.05
        let automatic = try makeDocument()
        edit(automatic, 30)
        try await waitFor("scheduled-timer") { !automatic.hasUnautosavedChanges }
        try check(try disk(automatic) == automatic.state.note, "Scheduled autosave did not persist input")
        print("BACKGROUND_SAVE_TESTS_PASSED snapshot/new-input/dirty-token/ordered-writes/close/quit-multiple-documents/write-failure/retry/scheduled-autosave")
    }
}


extension AppSelfTest {
    /// Runs in a disposable subprocess because success actually terminates NSApp.
    static func prepareQuitSavingTest() async throws {
        guard CommandLine.arguments.contains("--self-test"),
              let directory = ProcessInfo.processInfo.environment["LIGHTNOTE_TEST_DIRECTORY"] else { throw Failure(message: "Missing isolated lifecycle directory") }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let doc = NoteDocument()
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.undoManager?.groupsByEvent = false
        try doc.persistNow(directory: folder)
        let original = try Data(contentsOf: doc.fileURL!)
        func edit(_ x: Double) {
            doc.undoManager?.beginUndoGrouping()
            doc.append(InkStroke(samples: [InkSample(x: x, y: 5, time: x)]))
            doc.undoManager?.endUndoGrouping()
        }
        edit(1)
        if CommandLine.arguments.contains("--fail-save") {
            doc.observeSavesForTesting { _, _ in throw CocoaError(.fileWriteUnknown) }
            let delegate = NSApp.delegate as! AppDelegate
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            for _ in 0..<1000 {
                if !delegate.terminationPending {
                    guard doc.hasUnautosavedChanges, doc.state.note.strokes.count == 1,
                          try Data(contentsOf: doc.fileURL!) == original else { throw Failure(message: "Quit failure lost content") }
                    print("QUIT_FAILURE_CANCELLED_AND_CONTENT_PRESERVED")
                    doc.observeSavesForTesting(nil)
                    doc.updateChangeCount(.changeCleared); doc.close()
                    exit(0)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw Failure(message: "Quit was not cancelled after write failure")
        }
        let started = OSAllocatedUnfairLock(initialState: false)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        doc.observeSavesForTesting { _, _ in
            let first = started.withLock { value in let first = !value; value = true; return first }
            if first, gate.wait(timeout: .now()+10) == .timedOut { throw Failure(message: "Quit gate timed out") }
        }
        let pending = Task { try await doc.autosave(withImplicitCancellability: false) }
        for _ in 0..<1000 {
            if started.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard started.withLock({ $0 }) else { throw Failure(message: "No in-flight autosave") }
        edit(2)
        try doc.state.note.encoded().write(to: folder.appendingPathComponent("expected.json"))
        DispatchQueue.global().asyncAfter(deadline: .now()+0.1) { gate.signal() }
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        try await pending.value
        // Keep the subprocess alive for the asynchronous termination reply.
        try await Task.sleep(for: .seconds(15))
        throw Failure(message: "Application did not terminate after saving")
    }
}


extension AppSelfTest {
    static func testExternalConflicts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightNote-conflict-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("lesson.lightnote")
        let base = NoteFile(strokes:[InkStroke(samples:[InkSample(x:1,y:1,time:1)])])
        try base.encoded().write(to:source)
        let doc = try NoteDocument(contentsOf:source,ofType:"com.lightnote.note")
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.undoManager?.groupsByEvent=false
        defer { doc.updateChangeCount(.changeCleared); doc.close() }
        doc.undoManager?.beginUndoGrouping()
        doc.append(InkStroke(samples:[InkSample(x:2,y:2,time:2)]))
        doc.undoManager?.endUndoGrouping()
        let local = doc.state.note
        let external = NoteFile(strokes:[InkStroke(color:.red,samples:[InkSample(x:50,y:50,time:50)])])
        let before = Set((try? FileManager.default.contentsOfDirectory(at:RecoveryLocations.copies,includingPropertiesForKeys:nil)) ?? [])
        try external.encoded().write(to:source,options:.atomic)
        doc.presentedItemDidChange()
        try await Task.sleep(for:.milliseconds(30))
        guard doc.state.note == local else { throw Failure(message:"External notification discarded local changes") }
        try await doc.persistLatest()
        let copies = ((try? FileManager.default.contentsOfDirectory(at:RecoveryLocations.copies,includingPropertiesForKeys:nil)) ?? []).filter{ !before.contains($0) }
        guard doc.fileURL == source, try NoteFile.decode(Data(contentsOf:source)) == local,
              copies.isEmpty, doc.state.recoveryMessage == nil else {
            throw Failure(message:"External changes were not silently overwritten in place")
        }
        let corrupt = Data("corrupt external document".utf8)
        let current = doc.fileURL!
        try corrupt.write(to:current,options:.atomic)
        try await doc.persistLatest()
        guard doc.fileURL == source, try NoteFile.decode(Data(contentsOf:source)) == local,
              doc.state.recoveryMessage == nil else { throw Failure(message:"Corrupt external write was not overwritten") }
        guard LightNoteDocumentController.retargetedPath(source.path,from:source,to:doc.fileURL!) == doc.fileURL!.path,
              LightNoteDocumentController.retargetedPath("/unrelated.lightnote",from:source,to:doc.fileURL!) == "/unrelated.lightnote" else {
            throw Failure(message:"Last opened file did not follow conflict copy")
        }
        print("EXTERNAL_CONFLICT_TESTS_PASSED local-edit/notification/silent-in-place-overwrite/corrupt-bytes-replaced")
    }

    static func runRecoveryProcess() async throws {
        guard CommandLine.arguments.contains("--self-test"),
              let path = ProcessInfo.processInfo.environment["LIGHTNOTE_TEST_DIRECTORY"] else { throw Failure(message:"Recovery subprocess not isolated") }
        let folder=URL(fileURLWithPath:path,isDirectory:true)
        if CommandLine.arguments.contains("--recover-only") {
            let report=try await Task.detached {
                try RecoveryJournal.recoverPending(root:RecoveryLocations.journals,destination:RecoveryLocations.copies)
            }.value
            let data=try JSONSerialization.data(withJSONObject:["recovered":report.recovered.map(\.path),"unreadable":report.unreadable.map(\.path)])
            FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data("\n".utf8)); exit(0)
        }
        NSDocumentController.shared.autosavingDelay=600
        let source=folder.appendingPathComponent("lesson.lightnote")
        let a=InkStroke(samples:[InkSample(x:10,y:20,time:1)])
        try NoteFile(strokes:[a]).encoded().write(to:source)
        let doc=try NoteDocument(contentsOf:source,ofType:"com.lightnote.note")
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.undoManager?.groupsByEvent=false
        func edit(_ body:()->Void) { doc.undoManager?.beginUndoGrouping(); body(); doc.undoManager?.endUndoGrouping() }
        for i in 0..<20 { edit { doc.append(InkStroke(color:.blue,samples:[InkSample(x:Double(i),y:30,time:Double(i))])) } }
        edit { doc.moveStrokes(ids:[a.id],by:CGSize(width:12,height:13)) }
        edit { doc.eraseStrokes(ids:[doc.state.note.strokes[3].id]) }
        doc.undoInk(nil); doc.redoInk(nil)
        edit { doc.setPaperStyle(.blank) }
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:2,pixelsHigh:2,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        bitmap.setColor(.red,atX:0,y:0)
        var image=InkStroke(samples:[InkSample(x:100,y:100,time:1),InkSample(x:200,y:150,time:1)])
        image.tool="image"; image.imagePNG=bitmap.representation(using:.png,properties:[:])!
        let shape=InkStroke.shape(.rectangle,from:CGPoint(x:300,y:300),to:CGPoint(x:400,y:350),constrained:false,color:.green,width:2)!
        var free=InkStroke(samples:[InkSample(x:500,y:500,time:1),InkSample(x:520,y:460,time:2),InkSample(x:560,y:490,time:3)])
        free.tool="freeArrow"
        var line=InkStroke(samples:[InkSample(x:600,y:500,time:1),InkSample(x:610,y:400,time:2),InkSample(x:700,y:550,time:3)])
        line=line.straightened()
        edit { doc.appendStrokes([image,shape,free,line],actionName:"이미지·도형·자유 화살표·직선") }
        if CommandLine.arguments.contains("--kill-after-conflict") {
            let external=NoteFile(strokes:[InkStroke(color:.red,samples:[InkSample(x:54321,y:1,time:1)])])
            try external.encoded().write(to:source,options:.atomic)
            doc.presentedItemDidChange()
            try await Task.sleep(for:.milliseconds(20))
            try await doc.persistLatest()
        }
        if CommandLine.arguments.contains("--kill-after-save") || CommandLine.arguments.contains("--normal-close") {
            try await doc.persistLatest()
            if !CommandLine.arguments.contains("--normal-close") { edit { doc.append(InkStroke(samples:[InkSample(x:99,y:99,time:99)])) } }
        }
        if CommandLine.arguments.contains("--kill-during-save") || CommandLine.arguments.contains("--kill-after-temp-write") {
            let started=OSAllocatedUnfairLock(initialState:false)
            let hold: @Sendable () -> Void = {
                started.withLock { $0=true }
                _ = DispatchSemaphore(value:0).wait(timeout:.now()+60)
            }
            if CommandLine.arguments.contains("--kill-after-temp-write") { doc.observeWrittenFileForTesting(hold) }
            else { doc.observeSavesForTesting { _,_ in hold() } }
            _ = Task { try await doc.persistLatest() }
            for _ in 0..<1000 {
                if started.withLock({$0}) { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            guard started.withLock({$0}) else { throw Failure(message:"No save to kill") }
        }
        try RecoveryJournal.durableWrite(doc.state.note.encoded(),to:folder.appendingPathComponent("expected.json"))
        if CommandLine.arguments.contains("--normal-close") {
            doc.close(); print("NORMAL_CLOSE"); exit(0)
        }
        FileHandle.standardOutput.write(Data("READY_TO_KILL\n".utf8))
        try await Task.sleep(for:.seconds(120))
        throw Failure(message:"Subprocess was not killed")
    }
}


extension AppSelfTest {
    static func testQuickTools(returnTo original: NSRunningApplication?) async throws {
        let doc = NoteDocument(), second = NoteDocument()
        defer {
            for note in [doc, second] { note.updateChangeCount(.changeCleared); note.close() }
            if let original, original.processIdentifier != getpid() {
                NSApp.yieldActivation(to: original)
                original.activate(options: [])
            }
        }
        func openEditor(_ note: NoteDocument) async throws -> NoteEditorWindow {
            NSDocumentController.shared.addDocument(note)
            note.makeWindowControllers()
            guard let editor = note.windowControllers.first?.window as? NoteEditorWindow else {
                throw Failure(message: "Missing quick tools editor")
            }
            editor.makeKeyAndOrderFront(nil)
            NSApp.activate()
            editor.contentView?.layoutSubtreeIfNeeded()
            for _ in 0..<200 {
                if NSApp.isActive, editor.isKeyWindow, editor.drawingCanvas != nil { return editor }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw Failure(message: "Quick tools editor unavailable. Active \(NSApp.isActive), key \(editor.isKeyWindow), canvas \(editor.drawingCanvas != nil)")
        }
        let window = try await openEditor(doc)
        guard let canvas = window.drawingCanvas, let scroll = canvas.enclosingScrollView else {
            throw Failure(message: "Missing quick tools canvas")
        }
        func toolKey(_ character: String, _ code: UInt16, repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: repeatKey, keyCode: code)!
        }
        // Exercise the same handler as a completed squeeze, without faking a hardware gesture.
        func quickPick(x: CGFloat, y: CGFloat) async throws {
            doc.state.toggleQuickTools?(.center)
            try await Task.sleep(for: .milliseconds(140))
            window.contentView?.layoutSubtreeIfNeeded()
            guard doc.state.quickToolsAnchor == .center else { throw Failure(message: "No quick palette") }
            let center = QuickToolsPalette.position(at: .center, in: scroll.bounds.size)
            let point = CGPoint(x: center.x + x, y: scroll.isFlipped ? center.y + y : scroll.bounds.height - center.y - y)
            let location = scroll.convert(point, to: nil)
            let time = ProcessInfo.processInfo.systemUptime
            func click(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: time + (type == .leftMouseUp ? 0.01 : 0), windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            NSApp.postEvent(click(.leftMouseUp), atStart: true)
            NSApp.sendEvent(click(.leftMouseDown))
            try await Task.sleep(for: .milliseconds(100))
            guard doc.state.quickToolsAnchor == nil, doc.state.note.strokes.isEmpty else {
                throw Failure(message: "Palette tap lost or drew through the control at \(point)")
            }
        }
        NSApp.sendEvent(toolKey("ㄴ", 1))
        NSApp.sendEvent(toolKey("s", 1, repeatKey: true))
        guard doc.state.quickToolsAnchor != nil else { throw Failure(message: "Korean-layout S lost") }
        NSApp.sendEvent(toolKey("s", 1))
        guard doc.state.quickToolsAnchor == nil else { throw Failure(message: "S did not close quick tools") }
        doc.state.toggleQuickTools?(.topTrailing)
        NSApp.sendEvent(toolKey("\u{1b}", 53))
        guard doc.state.quickToolsAnchor == nil else { throw Failure(message: "Escape did not close quick tools") }
        try await quickPick(x: 159, y: 0)
        guard doc.state.color == AppPreferences.shared.palette[9] else { throw Failure(message: "Last swatch lost") }
        try await quickPick(x: -159, y: 0)
        guard doc.state.color == AppPreferences.shared.palette[0] else { throw Failure(message: "First swatch lost") }
        try await quickPick(x: -88, y: 0)
        try await quickPick(x: 140, y: 48)
        try await quickPick(x: 66, y: -48)
        guard doc.state.color == AppPreferences.shared.palette[2], doc.state.width == 3, doc.state.tool == .rectangle else {
            throw Failure(message: "Palette failed to apply color, width or tool")
        }
        NSApp.sendEvent(toolKey("p", 35))
        guard doc.state.tool == .pen, window.firstResponder === canvas else { throw Failure(message: "Palette took drawing focus") }

        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        canvas.addSubview(field)
        window.makeFirstResponder(field)
        doc.state.toggleQuickTools?(.center)
        guard window.firstResponder === field, doc.state.quickToolsAnchor == nil else {
            throw Failure(message: "Palette interrupted text entry")
        }
        field.removeFromSuperview()
        window.makeFirstResponder(canvas)
        doc.state.toggleQuickTools?(.center)
        try await Task.sleep(for: .milliseconds(120))
        for (x, pressure): (CGFloat, Double) in [(80, 0.5), (120, 0.6), (140, 0)] {
            NSApp.sendEvent(penEvent(.tabletPoint, at: CGPoint(x: x, y: 110), pressure: pressure,
                                     time: ProcessInfo.processInfo.systemUptime, in: canvas))
            if pressure > 0 { doc.state.toggleQuickTools?(.center) }
            guard doc.state.quickToolsAnchor == nil else { throw Failure(message: "Palette interrupted a stroke") }
        }
        guard doc.state.note.strokes.count == 1, let stroke = doc.state.note.strokes.first,
              stroke.width == 3, stroke.color == AppPreferences.shared.palette[2], stroke.samples.count == 2 else {
            throw Failure(message: "Lost the first pencil stroke or style after quick tools")
        }
        doc.state.toggleQuickTools?(.center)
        _ = try await openEditor(second)
        guard doc.state.quickToolsAnchor == nil else { throw Failure(message: "Inactive palette stayed open") }
        doc.state.toggleQuickTools?(.center)
        second.state.toggleQuickTools?(.center)
        guard second.state.quickToolsAnchor == .center, doc.state.quickToolsAnchor == nil else {
            throw Failure(message: "Squeeze routed to wrong document")
        }
        second.state.toggleQuickTools?(.center)
        guard second.state.quickToolsAnchor == nil else { throw Failure(message: "Squeeze did not dismiss palette") }
        second.state.showShortcuts = true
        second.state.toggleQuickTools?(.center)
        guard second.state.quickToolsAnchor == nil else { throw Failure(message: "Palette opened behind help") }
        second.state.showShortcuts = false
    }

    static func testDrawingFocus(returnTo original: NSRunningApplication?) async throws {
        let oldDelay = NSDocumentController.shared.autosavingDelay
        NSDocumentController.shared.autosavingDelay = 60
        defer { NSDocumentController.shared.autosavingDelay = oldDelay }
        let doc = NoteDocument()
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        let window = doc.windowControllers[0].window!
        let other = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 30))
        other.contentView!.addSubview(field)
        defer {
            doc.updateChangeCount(.changeCleared); doc.close(); other.close()
            if let original, original.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                NSApp.yieldActivation(to: original)
                original.activate(options: [])
            }
        }
        func frontmost(_ app: NSRunningApplication) -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        }
        func waitFor(_ phase: String, _ predicate: () -> Bool) async throws {
            for _ in 0..<500 {
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
            let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            throw Failure(message: "\(phase) timed out: front=\(front), active=\(NSApp.isActive), " +
                "key=\(window.isKeyWindow), main=\(window.isMainWindow), responder=\(responder)")
        }
        // A directly launched executable may not become active until it has a visible window.
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await waitFor("Editor launch") { NSApp.isActive && frontmost(.current) && window.isKeyWindow }
        let root = window.contentView!
        root.layoutSubtreeIfNeeded()
        let center = root.convert(CGPoint(x: root.bounds.midX, y: root.bounds.midY), to: root.superview)
        guard let canvas = root.hitTest(center) as? InkCanvasView, canvas.enclosingScrollView is InkScrollView else {
            throw Failure(message: "Editor did not route the center of the page to the canvas")
        }
        func focused() -> Bool {
            NSApp.isActive && frontmost(.current) && window.isKeyWindow && window.isMainWindow
                && window.firstResponder === canvas
        }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
            NSApp.sendEvent(event)
        }
        func pressureStroke() async throws {
            let count = doc.state.note.strokes.count
            for (x, pressure): (CGFloat, Double) in [(90, 0.5), (120, 0.6), (145, 0)] {
                NSApp.sendEvent(penEvent(.tabletPoint, at: CGPoint(x: x, y: 110), pressure: pressure,
                                         time: ProcessInfo.processInfo.systemUptime, in: canvas))
                try await Task.sleep(for: .milliseconds(15))
            }
            guard doc.state.note.strokes.count == count + 1,
                  doc.state.note.strokes.last?.samples.map({ $0.point.x }) == [90, 120] else {
                throw Failure(message: "Activation lost or split a pressure-only stroke")
            }
        }
        // scripts/test-chat-focus.swift types into a separate process, then posts
        // an untargeted shortcut through the system. No key is sent to this window directly.
        if let readyFile = ProcessInfo.processInfo.environment["LIGHTNOTE_CHAT_TEST_READY"] {
            let screen = NSScreen.screens.last ?? window.screen!
            let frame = screen.visibleFrame
            window.setFrame(NSRect(x: frame.maxX - 820, y: frame.midY - 280, width: 800, height: 560), display: true)
            root.layoutSubtreeIfNeeded()
            try await waitFor("Test note ready", focused)
            let point = window.convertPoint(toScreen: canvas.convert(CGPoint(x: 90, y: 110), to: nil))
            FileHandle.standardOutput.write(Data("EDITOR_READY \(window.windowNumber) \(point.x) \(point.y)\n".utf8))
            func takingInput() -> Bool {
                frontmost(.current) && window.isMainWindow && window.firstResponder === canvas &&
                    (window as? NoteEditorWindow)?.hasDrawingFocus == true
            }
            for turn in 1...2 {
                try await waitFor("Typing in another app") { FileManager.default.fileExists(atPath: readyFile + "\(turn)") }
                if CommandLine.arguments.contains("--system-pointer") {
                    try await waitFor("System stroke") { doc.state.note.strokes.count == turn }
                } else if CommandLine.arguments.contains("--pressure-only") {
                    try await pressureStroke()
                } else {
                    try await Task.sleep(for: .milliseconds(30))
                    mouse(.leftMouseDown, CGPoint(x: 90, y: 110))
                    mouse(.leftMouseDragged, CGPoint(x: 120, y: 115))
                    mouse(.leftMouseUp, CGPoint(x: 145, y: 120))
                }
                guard doc.state.note.strokes.count == turn else { throw Failure(message: "First stroke was lost") }
                FileHandle.standardOutput.write(Data("STROKE_FINISHED \(turn)\n".utf8))
                try await waitFor("System keyboard focus", takingInput)
                try await waitFor("System eraser shortcut") { doc.state.tool == .eraser }
                FileHandle.standardOutput.write(Data("ERASER \(turn)\n".utf8))
                try await waitFor("System pen shortcut") { doc.state.tool == .pen }
                guard takingInput() else { throw Failure(message: "Focus returned to chat") }
                FileHandle.standardOutput.write(Data("PEN \(turn)\n".utf8))
            }
            print("Keyboard routing on \(screen.localizedName)")
            print("CHAT_TO_EDITOR_PASSED")
            return
        }
        func toolKey(_ character: String, _ code: UInt16, windowNumber: Int? = nil) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber ?? window.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
        }
        func sendCommand(_ down: Bool) {
            let flags = NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                modifierFlags: down ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!
            NSApp.sendEvent(flags)
        }
        func drawAndCheck(_ phase: String, y: CGFloat, quick: Bool = false, displaceResponder: Bool = false) async throws {
            let count = doc.state.note.strokes.count
            let start = CGPoint(x: 100, y: y), end = CGPoint(x: 160, y: y + 20)
            mouse(.leftMouseDown, start)
            if displaceResponder { window.makeFirstResponder(window) }
            mouse(.leftMouseDragged, CGPoint(x: 130, y: y + 10))
            if !quick { try await waitFor("\(phase) during stroke", focused) }
            mouse(.leftMouseUp, end)
            if quick {
                // The first key may arrive before either activation notification.
                // Reproduce the hosting view taking the responder back on mouse-up.
                window.makeFirstResponder(window)
                NSApp.sendEvent(toolKey("ㄷ", 14))
                guard doc.state.tool == .eraser else {
                    throw Failure(message: "\(phase) dropped immediate Korean-layout E (active=\(NSApp.isActive), key=\(window.isKeyWindow))")
                }
                NSApp.sendEvent(toolKey("ㄹ", 3, windowNumber: 0))
                guard doc.state.tool == .pen else { throw Failure(message: "\(phase) dropped immediate F") }
                sendCommand(true)
                guard doc.state.tool == .selection else { throw Failure(message: "\(phase) dropped immediate Command") }
                sendCommand(false)
                guard doc.state.tool == .pen else { throw Failure(message: "\(phase) dropped immediate Command release") }
            }
            try await waitFor("\(phase) after stroke", focused)
            guard doc.state.note.strokes.count == count + 1, let stroke = doc.state.note.strokes.last,
                  stroke.samples.first?.point == start, stroke.samples.last?.point == end else {
                throw Failure(message: "\(phase) lost or split the first stroke")
            }
            NSApp.sendEvent(toolKey("e", 14))
            guard doc.state.tool == .eraser, focused() else { throw Failure(message: "\(phase) lost E") }
            NSApp.sendEvent(toolKey("f", 3))
            guard doc.state.tool == .pen, focused() else { throw Failure(message: "\(phase) lost F") }
        }

        other.makeKeyAndOrderFront(nil)
        other.makeFirstResponder(field)
        try await waitFor("Other text field") { other.isKeyWindow && !window.isKeyWindow }
        NSApp.sendEvent(toolKey("e", 14, windowNumber: other.windowNumber))
        guard field.stringValue == "e", doc.state.tool == .pen else {
            throw Failure(message: "Background note captured another window's input")
        }
        try await drawAndCheck("Window switch", y: 40)
        // Keep a writable part of the editor exposed when switching to a full-size browser.
        // This changes only the test window's stacking order. The other app must own focus.
        window.level = .floating
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        else { throw Failure(message: "Finder not running for cross-app activation test") }
        func switchTo(_ app: NSRunningApplication, _ name: String) async throws {
            guard app.activate(options: []) else { throw Failure(message: "Cannot activate \(name)") }
            try await waitFor("\(name) activation") {
                frontmost(app) && !NSApp.isActive && !window.isKeyWindow && window.occlusionState.contains(.visible)
            }
        }
        // Command-up can be delivered to the other application.
        sendCommand(true)
        guard doc.state.tool == .selection else { throw Failure(message: "Command did not start selection") }
        try await switchTo(finder, "Finder")
        guard doc.state.tool == .pen else { throw Failure(message: "Temporary selection survived deactivation") }
        try await drawAndCheck("Finder", y: 100)
        print("FINDER_DRAWING_ACTIVATION_PASSED")
        try await switchTo(finder, "Finder")
        try await pressureStroke()
        try await waitFor("Pen contact without mouse down", focused)
        print("PEN_CONTACT_ACTIVATION_PASSED")
        if let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first {
            try await switchTo(chrome, "Chrome")
            try await drawAndCheck("Chrome", y: 150, quick: true, displaceResponder: true)
            print("CHROME_DRAWING_ACTIVATION_PASSED")
        } else {
            print("CHROME_DRAWING_ACTIVATION_SKIPPED: not running")
        }
        try await switchTo(finder, "Finder")
        try await drawAndCheck("Quick stroke", y: 200, quick: true, displaceResponder: true)
        window.level = .normal
        print("QUICK_STROKE_AND_SHORTCUTS_PASSED")
        NSApp.sendEvent(toolKey("/", 44))
        try await waitFor("Shortcut help opened") { window.attachedSheet?.isKeyWindow == true }
        window.changeMode(with: PencilDoubleTap())
        guard doc.state.tool == .pen else { throw Failure(message: "Pencil toggled behind help") }
        doc.state.showShortcuts = false
        try await waitFor("Shortcut help dismissed") { window.attachedSheet == nil && focused() }
        NSApp.sendEvent(toolKey("v", 9))
        guard doc.state.tool == .selection else { throw Failure(message: "Lost V after closing help") }
        for responder: NSResponder in [canvas, window] {
            window.makeFirstResponder(responder)
            doc.state.selectTool(.pen)
            for down in [true, false] {
                sendCommand(down)
                guard doc.state.tool == (down ? .selection : .pen) else {
                    throw Failure(message: "Window modifier routing lost Command selection")
                }
            }
        }
        // Reproduce focus left on a toolbar control / hosting root after sheet dismissal.
        let button = NSButton(title: "Toolbar", target: nil, action: nil)
        button.frame = NSRect(x: 0, y: 0, width: 80, height: 24)
        canvas.addSubview(button)
        for responder: NSResponder in [button, window] {
            window.makeFirstResponder(responder)
            guard window.firstResponder !== canvas else { throw Failure(message: "Focus fixture did not leave canvas") }
            doc.state.selectTool(.pen)
            NSApp.sendEvent(toolKey("e", 14))
            guard doc.state.tool == .eraser, window.firstResponder === canvas else {
                throw Failure(message: "Toolbar/root responder swallowed canvas shortcut")
            }
            window.makeFirstResponder(responder)
            NSApp.sendEvent(toolKey("f", 3))
            guard doc.state.tool == .pen, window.firstResponder === canvas else {
                throw Failure(message: "Window routing lost F pen shortcut")
            }
        }
        doc.state.width = 1.5
        doc.state.color = .black
        window.makeFirstResponder(button)
        NSApp.sendEvent(toolKey("]", 30))
        NSApp.sendEvent(toolKey("2", 19))
        guard doc.state.width == 2, doc.state.color == AppPreferences.shared.palette[1] else {
            throw Failure(message: "Thickness or color shortcut lost or processed twice")
        }
        let text = NSTextView(frame: NSRect(x: 0, y: 30, width: 100, height: 30))
        canvas.addSubview(text)
        window.makeFirstResponder(text)
        doc.state.selectTool(.pen)
        window.changeMode(with: PencilDoubleTap())
        guard doc.state.tool == .pen else { throw Failure(message: "Pencil intercepted text editing") }
        NSApp.sendEvent(toolKey("e", 14))
        try await Task.sleep(for: .milliseconds(900))
        guard doc.state.tool == .pen, text.string == "e", window.firstResponder === text else {
            throw Failure(message: "Canvas shortcut intercepted text editing")
        }
        window.makeFirstResponder(canvas)
        print("SHEET_TOOLBAR_AND_TEXT_SHORTCUTS_PASSED")

        let second = NoteDocument()
        NSDocumentController.shared.addDocument(second)
        defer { second.updateChangeCount(.changeCleared); second.close() }
        second.makeWindowControllers()
        let secondWindow = second.windowControllers[0].window!
        secondWindow.makeKeyAndOrderFront(nil)
        try await waitFor("Second editor") { secondWindow.isKeyWindow && secondWindow.firstResponder is InkCanvasView }
        NSApp.sendEvent(toolKey("l", 37, windowNumber: secondWindow.windowNumber))
        guard second.state.tool == .laser, doc.state.tool == .pen else {
            throw Failure(message: "Laser shortcut routed to wrong document")
        }
        secondWindow.sendEvent(PencilDoubleTap())
        guard second.state.tool == .eraser, doc.state.tool == .pen else {
            throw Failure(message: "Pencil did not switch only the active document")
        }
        secondWindow.firstResponder?.changeMode(with: PencilDoubleTap())
        guard second.state.tool == .laser else { throw Failure(message: "Responder did not restore laser") }
        print("PENCIL_DOUBLE_TAP_ROUTING_PASSED")
        window.makeKeyAndOrderFront(nil)
        try await waitFor("First editor restored", focused)
        NSApp.sendEvent(toolKey("e", 14))
        guard doc.state.tool == .eraser, second.state.tool == .laser else {
            throw Failure(message: "Eraser shortcut routed to wrong document")
        }
        print("MULTIPLE_EDITOR_SHORTCUTS_PASSED")
    }
}


extension AppSelfTest {
    static func testToolbarHitAreas(returnTo original: NSRunningApplication?) async throws {
        let state = NoteState()
        let window = NoteEditorWindow(contentRect:NSRect(x:150,y:150,width:352,height:58),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.title = "도구 버튼 클릭 검사"
        window.contentView = NSHostingView(rootView:DrawingToolStrip(state:state).frame(width:352,height:58))
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            if let original, original.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                NSApp.yieldActivation(to:original); original.activate(options:[])
            }
        }
        try await Task.sleep(for:.milliseconds(100))
        window.contentView!.layoutSubtreeIfNeeded()
        func nativeSegments(_ view:NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl { return control }
            for child in view.subviews { if let control = nativeSegments(child) { return control } }
            return nil
        }
        guard let toolControl = nativeSegments(window.contentView!), toolControl.segmentCount == 8 else {
            throw Failure(message:"Tools are not a native connected segmented bar")
        }
        if #available(macOS 27.0, *), toolControl.role != .tabs { throw Failure(message:"Tools do not use native tab lens interaction") }
        if #available(macOS 27.0, *) {
            guard let surface = toolControl.superview,
                  surface.gestureRecognizers.contains(where: { $0 is NSClickGestureRecognizer && $0.allowedTouchTypes.contains(.direct) }),
                  surface.gestureRecognizers.contains(where: { $0 is NSPanGestureRecognizer && $0.allowedTouchTypes.contains(.direct) })
            else { throw Failure(message: "Missing direct touch tap or drag on toolbar") }
            // A nested tracking loop holds up keyDown and can wait indefinitely
            // if the pointing device disconnects. Release it safely on regression.
            let time = ProcessInfo.processInfo.systemUptime
            let press: @MainActor @Sendable (NSEvent.EventType) -> NSEvent = { type in
                NSEvent.mouseEvent(with: type, location: CGPoint(x: 66, y: 29), modifierFlags: [],
                    timestamp: time + (type == .leftMouseUp ? 0.2 : 0), windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            let rescue = Timer(timeInterval: 0.2, repeats: false) { _ in
                MainActor.assumeIsolated { NSApp.postEvent(press(.leftMouseUp), atStart: true) }
            }
            RunLoop.main.add(rescue, forMode: .eventTracking)
            NSApp.sendEvent(press(.leftMouseDown))
            guard rescue.isValid else { throw Failure(message: "Toolbar waited for mouseUp in a tracking loop") }
            rescue.invalidate()
            NSApp.sendEvent(press(.leftMouseUp))
            try await Task.sleep(for: .milliseconds(100))
            guard state.tool == .eraser else { throw Failure(message: "Toolbar release lost") }
            state.selectTool(.pen)
            surface.mouseDown(with: press(.leftMouseDown))
            surface.mouseCancelled(with: press(.leftMouseDragged))
            surface.mouseUp(with: press(.leftMouseUp))
            guard state.tool == .pen, toolControl.selectedSegment == 0 else {
                throw Failure(message: "Cancelled press left stale toolbar selection")
            }
            print("NONBLOCKING_TOOLBAR_PASSED")
        }
        state.selectTool(.pen)
        try await Task.sleep(for:.milliseconds(350))
        state.selectTool(.arrow)
        try await Task.sleep(for:.milliseconds(70))
        guard let slide = toolControl.superview?.subviews.first(where: { $0.identifier?.rawValue == "keyboard-selection-slide" }),
              let presentation = slide.layer?.presentation(), presentation.frame.midX > 22, presentation.frame.midX < 330 else {
            throw Failure(message:"Programmatic tool selection did not slide through an intermediate position")
        }
        state.selectTool(.ellipse)
        try await Task.sleep(for:.milliseconds(350))
        guard toolControl.selectedSegment == 4,
              !(toolControl.superview?.subviews.contains(where: { $0.identifier?.rawValue == "keyboard-selection-slide" }) ?? false) else {
            throw Failure(message:"Rapid tool changes did not settle on the final selection")
        }
        let tools:[InkTool] = [.pen,.eraser,.selection,.laser,.ellipse,.rectangle,.freeArrow,.arrow]
        for (index,tool) in tools.enumerated() {
            // Opposite corners are deliberately outside the symbol's painted pixels.
            for offset in [CGPoint(x:2,y:9),CGPoint(x:42,y:49)] {
                state.selectTool(tool == .pen ? .eraser : .pen)
                let point = CGPoint(x:CGFloat(index)*44+offset.x,y:offset.y)
                let time = ProcessInfo.processInfo.systemUptime
                let down=NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:time,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
                let up=NSEvent.mouseEvent(with:.leftMouseUp,location:point,modifierFlags:[],timestamp:time+0.01,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0)!
                NSApp.postEvent(up,atStart:true)
                NSApp.sendEvent(down)
                try await Task.sleep(for:.milliseconds(30))
                guard state.tool == tool else { throw Failure(message:"Toolbar padding did not activate \(tool.title), offset=\(offset), state=\(state.tool), native=\(toolControl.selectedSegment)") }
            }
        }
        state.selectTool(.pen)
        let toolDragTime = ProcessInfo.processInfo.systemUptime
        func toolDragEvent(_ type:NSEvent.EventType,_ x:CGFloat,_ time:Double) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:29),modifierFlags:[],timestamp:time,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(toolDragEvent(.leftMouseUp,198,toolDragTime+0.08),atStart:true)
        NSApp.postEvent(toolDragEvent(.leftMouseDragged,198,toolDragTime+0.06),atStart:true)
        NSApp.postEvent(toolDragEvent(.leftMouseDragged,100,toolDragTime+0.03),atStart:true)
        NSApp.sendEvent(toolDragEvent(.leftMouseDown,22,toolDragTime))
        try await Task.sleep(for:.milliseconds(150))
        guard state.tool == .ellipse else { throw Failure(message:"Tool drag did not commit the release tool: state=\(state.tool), native=\(toolControl.selectedSegment)") }

        window.setContentSize(NSSize(width:440,height:58))
        window.contentView = NSHostingView(rootView:ColorPresetStrip(state:state).frame(width:440,height:58))
        try await Task.sleep(for:.milliseconds(100))
        window.contentView!.layoutSubtreeIfNeeded()
        for (index,preset) in AppPreferences.shared.colorPresets.enumerated() {
            for offset in [CGPoint(x:2,y:9),CGPoint(x:42,y:49)] {
                state.color = preset.color == .black ? .red : .black
                let point = CGPoint(x:CGFloat(index)*44+offset.x,y:offset.y)
                let time = ProcessInfo.processInfo.systemUptime
                let down=NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:time,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
                let up=NSEvent.mouseEvent(with:.leftMouseUp,location:point,modifierFlags:[],timestamp:time+0.01,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0)!
                NSApp.postEvent(up,atStart:true)
                NSApp.sendEvent(down)
                try await Task.sleep(for:.milliseconds(30))
                guard state.color == preset.color else { throw Failure(message:"Color padding did not activate \(preset.name), offset=\(offset)") }
            }
        }

        guard let colorControl = nativeSegments(window.contentView!), colorControl.segmentCount == 10 else {
            throw Failure(message:"Colors are not a native connected segmented bar")
        }
        state.color = .black
        try await Task.sleep(for:.milliseconds(350))
        state.color = .red
        try await Task.sleep(for:.milliseconds(70))
        guard let colorSlide = colorControl.superview?.subviews.first(where: { $0.identifier?.rawValue == "keyboard-selection-slide" }),
              let colorPresentation = colorSlide.layer?.presentation(), colorPresentation.frame.midX > 22, colorPresentation.frame.midX < 110 else {
            throw Failure(message:"Programmatic color selection did not slide through an intermediate position")
        }
        state.color = .green
        try await Task.sleep(for:.milliseconds(350))
        guard colorControl.selectedSegment == 3 else { throw Failure(message:"Rapid color changes did not settle on the final selection") }
        state.color = InkColor(0.23,0.41,0.67)
        try await Task.sleep(for:.milliseconds(50))
        guard colorControl.selectedSegment == -1 else { throw Failure(message:"Custom color incorrectly selected a preset") }
        // A palette drag must commit the release segment, not the original button.
        state.color = .blue
        let dragTime = ProcessInfo.processInfo.systemUptime
        func paletteEvent(_ type:NSEvent.EventType,_ x:CGFloat,_ time:Double) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:29),modifierFlags:[],timestamp:time,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(paletteEvent(.leftMouseUp,154,dragTime+0.08),atStart:true)
        NSApp.postEvent(paletteEvent(.leftMouseDragged,154,dragTime+0.06),atStart:true)
        NSApp.postEvent(paletteEvent(.leftMouseDragged,100,dragTime+0.03),atStart:true)
        NSApp.sendEvent(paletteEvent(.leftMouseDown,66,dragTime))
        try await Task.sleep(for:.milliseconds(150))
        guard state.color == .green else { throw Failure(message:"Palette drag did not commit the release color") }

        if CommandLine.arguments.contains("--glass-preview") {
            state.selectTool(.selection); state.color = .blue
            window.title = "도구·색상 유리 버튼 검사"
            window.setContentSize(NSSize(width:840,height:76))
            window.contentView = NSHostingView(rootView:HStack(spacing:14) {
                DrawingToolStrip(state:state)
                ColorPresetStrip(state:state)
            }.padding(12).background(.bar))
            let shortcutCanvas = InkCanvasView(state:state)
            shortcutCanvas.frame = .zero
            shortcutCanvas.isHidden = true
            window.contentView!.addSubview(shortcutCanvas)
            window.makeFirstResponder(shortcutCanvas)
            try await Task.sleep(for:.seconds(90))
        }

        let stickerUIFolder = FileManager.default.temporaryDirectory.appendingPathComponent("LightNote-sticker-ui-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:stickerUIFolder) }
        let stickerUILibrary = StickerLibrary(directory:stickerUIFolder)
        let fixture = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:32,pixelsHigh:32,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        for (index,name) in ["체크", "중요", "칭찬"].enumerated() {
            for x in 0..<32 { for y in 0..<32 {
                let pixel = fixture.bitmapData! + y*fixture.bytesPerRow+x*4
                pixel[0] = index == 0 ? 40 : 240
                pixel[1] = index == 1 ? 180 : 100
                pixel[2] = index == 2 ? 220 : 60
                pixel[3] = 255
            } }
            try stickerUILibrary.add(data:fixture.representation(using:.png,properties:[:])!,name:name)
        }
        window.setContentSize(NSSize(width:640,height:480))
        window.contentView = NSHostingView(rootView:StickerLibraryView(state:state,library:stickerUILibrary))
        try await Task.sleep(for:.milliseconds(150))
        window.contentView!.layoutSubtreeIfNeeded()
        let stickerUIBitmap = window.contentView!.bitmapImageRepForCachingDisplay(in:window.contentView!.bounds)!
        window.contentView!.cacheDisplay(in:window.contentView!.bounds,to:stickerUIBitmap)
        try stickerUIBitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/lightnote-stickers-preview.png"))
        // Leave room above the fixture for its child tooltip panel, including
        // when the display is smaller than the preceding preview window.
        if let screen = window.screen ?? NSScreen.main {
            window.setFrameOrigin(NSPoint(x:screen.visibleFrame.minX+20,y:screen.visibleFrame.minY+20))
        }
        let anchor = TooltipAnchorView(text:"볼펜 · P")
        anchor.frame = NSRect(x:100,y:7,width:44,height:44)
        window.contentView = anchor
        window.contentView!.layoutSubtreeIfNeeded()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for:.milliseconds(100))
        window.contentView!.layoutSubtreeIfNeeded()
        anchor.mouseEntered(with:NSEvent.enterExitEvent(with:.mouseEntered,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:0,trackingNumber:0,userData:nil)!)
        guard let tip = anchor.tooltipWindow, tip.isVisible, tip.ignoresMouseEvents,
              tip.frame.minY > window.convertToScreen(anchor.convert(anchor.bounds,to:nil)).maxY,
              window.isKeyWindow else { throw Failure(message:"Tooltip was not above the control or stole focus") }
        anchor.mouseExited(with:NSEvent.enterExitEvent(with:.mouseExited,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:0,trackingNumber:0,userData:nil)!)
        guard anchor.tooltipWindow == nil else { throw Failure(message:"Tooltip did not dismiss") }
        // All native tool and color controls must remain inside the editor at
        // common window widths; shrinking must never require sideways scrolling.
        for width: CGFloat in [740, 1000, 1280, 1533, 1920] {
            window.setContentSize(NSSize(width:width,height:700))
            window.contentView = NSHostingView(rootView:EditorView(state:state))
            try await Task.sleep(for:.milliseconds(120))
            let root = window.contentView!
            root.layoutSubtreeIfNeeded()
            func checkBars(_ view:NSView) throws -> Int {
                var count = 0
                if let bar = view as? NSSegmentedControl, [8,10].contains(bar.segmentCount) {
                    let rect = bar.convert(bar.bounds,to:root)
                    guard rect.minX >= -1, rect.maxX <= root.bounds.width+1,
                          rect.minY >= -1, rect.maxY <= root.bounds.height+1 else {
                        throw Failure(message:"Toolbar overflows at width \(width): \(rect)")
                    }
                    count += 1
                }
                for child in view.subviews { count += try checkBars(child) }
                return count
            }
            guard try checkBars(root) == 2 else { throw Failure(message:"Responsive toolbar lost a control group") }
        }
        window.setContentSize(NSSize(width:640,height:480))
        if CommandLine.arguments.contains("--appearance-preview") {
            window.title = "환경설정 모양 검사"
            window.setContentSize(NSSize(width:520,height:560))
            window.contentView = NSHostingView(rootView:PreferencesView())
            try await Task.sleep(for:.seconds(90))
        }


    }
}


extension AppSelfTest {
    static func testNoteLibrary(returnTo original: NSRunningApplication?) async throws {
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws { if !value() { throw Failure(message:message) } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightNote-library-"+UUID().uuidString)
        let root = folder.appendingPathComponent("Notes")
        let trash = folder.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let suite = "com.lightnote.library-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let library = NoteLibrary(root:root,defaults:defaults,trash:{ url in try FileManager.default.moveItem(at:url,to:trash.appendingPathComponent(url.lastPathComponent)) })
        let alpha = root.appendingPathComponent("Alpha.lightnote"), beta = root.appendingPathComponent("Beta.lightnote")
        let rectangle = InkStroke.shape(.rectangle,from:CGPoint(x:80,y:120),to:CGPoint(x:680,y:390),constrained:false,color:.blue,width:5)!
        let arrow = InkStroke.shape(.arrow,from:CGPoint(x:180,y:470),to:CGPoint(x:560,y:700),constrained:false,color:.red,width:5)!
        let content = NoteFile(strokes:[rectangle,arrow])
        try content.encoded().write(to:alpha)
        try NoteFile(strokes:[arrow]).encoded().write(to:beta)
        let broken = root.appendingPathComponent("Broken.lightnote")
        try Data("broken note".utf8).write(to:broken)
        library.refresh(); await library.waitForPreviews()
        try expect(library.cards.count == 3 && library.cards.filter{!$0.unreadable}.allSatisfy{$0.preview != nil},"Library scan/previews failed")
        try expect(library.cards.first{$0.url == broken}!.unreadable,"Corrupt note was not marked")
        var unchangedNotifications = 0
        let unchangedObserver = library.objectWillChange.sink { unchangedNotifications += 1 }
        library.refresh(onlyIfChanged:true)
        unchangedObserver.cancel()
        try expect(unchangedNotifications == 0,"Unchanged periodic scan republished the library")

        library.query = "ALPHA"
        try expect(library.visibleCards.count == 1,"Library case-insensitive search failed")
        library.query = ""; library.sort = .name
        try expect(library.visibleCards.map(\.name) == ["Alpha","Beta","Broken"],"Library name sort failed")
        library.toggleFavorite(alpha)
        let reloaded = NoteLibrary(root:root,defaults:defaults)
        try expect(reloaded.favorites.contains(alpha.path),"Favorite did not persist")
        try library.createFolder(name:"수업")
        let lesson = root.appendingPathComponent("수업")
        var card = library.cards.first{$0.url == alpha}!
        try await library.move(card,to:lesson.appendingPathComponent(alpha.lastPathComponent))
        card = library.cards.first{$0.name == "Alpha"}!
        try await library.rename(card,to:"알고리즘 수업")
        card = library.cards.first{$0.name == "알고리즘 수업"}!
        try expect(library.favorites.contains(card.id) && !library.favorites.contains(alpha.path),"Rename did not retarget favorite")
        library.favoritesOnly = true
        try expect(library.visibleCards.count == 1,"Favorite filter missed a note in a folder")
        library.favoritesOnly = false; library.query = "알고리즘"
        try expect(library.visibleCards.count == 1,"Global search missed nested note")
        library.query = ""; library.directory = lesson
        let libraryController = NoteLibraryWindowController(library:library)
        defer { libraryController.close() }
        libraryController.present()
        let detectedURL = lesson.appendingPathComponent("자동 감지.lightnote")
        try content.encoded().write(to:detectedURL)
        for _ in 0..<160 {
            if library.cards.contains(where: { $0.url == detectedURL }) { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        try expect(library.cards.contains(where: { $0.url == detectedURL }),"Five-second library scan missed a new file")
        try FileManager.default.removeItem(at:detectedURL)
        library.refresh(); await library.waitForPreviews()
        try await library.createNote()
        try expect(libraryController.window?.isVisible == false,"Library stayed open after creating a note")
        let hiddenURL = lesson.appendingPathComponent("닫힌 보관함 감지 검사.lightnote")
        try content.encoded().write(to:hiddenURL)
        try await Task.sleep(for:.milliseconds(5300))
        try expect(!library.cards.contains(where: { $0.url == hiddenURL }),"Closed library continued polling")
        try FileManager.default.removeItem(at:hiddenURL)

        guard let newCard = library.cards.first(where:{$0.name.hasPrefix("새 노트")}) else { throw Failure(message:"New note missing from library") }
        try expect(newCard.url.deletingLastPathComponent().path == lesson.path && NSDocumentController.shared.document(for:newCard.url) != nil,
                   "New note was not created/opened in current folder")
        libraryController.present()
        library.open(newCard)
        for _ in 0..<200 {
            if libraryController.window?.isVisible == false { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        try expect(libraryController.window?.isVisible == false,"Library stayed open after opening a note")
        libraryController.present()
        library.open(card)
        for _ in 0..<200 {
            if libraryController.window?.isVisible == false { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        try expect(libraryController.window?.isVisible == false && NSDocumentController.shared.document(for:card.url) != nil,
                   "Library did not close after loading a note from disk")
        NSDocumentController.shared.document(for:card.url)?.close()
        try await library.delete(newCard)
        libraryController.present()
        try await library.createNote(template:.studentConsultation)
        try expect(libraryController.window?.isVisible == false,"Library stayed open after creating a consultation note")
        guard let consultationCard = library.cards.first(where:{$0.name == "학생 신규 상담"}),
              let consultation = NSDocumentController.shared.document(for:consultationCard.url) as? NoteDocument else {
            throw Failure(message:"Consultation template note was not created/opened")
        }
        try expect(consultationCard.url.deletingLastPathComponent().path == lesson.path,"Consultation note ignored selected folder")
        let form = consultation.state.note
        try expect(abs(form.pageWidth*25.4/72-210) < 0.00001 && abs(form.pageHeight*25.4/72-297) < 0.00001 && form.paperStyle == .blank,
                   "Consultation template is not portrait A4")
        try expect(form.strokes.count == 1 && form.strokes[0].tool == "image" && form.strokes[0].isLocked,"Consultation background not locked")
        let consultationCanvas = InkCanvasView(state:consultation.state)
        try expect(consultationCanvas.frame.height == form.pageHeight && consultation.state.workspacePageCount == 1,"Consultation template created a spurious page")
        try form.strokes[0].imagePNG!.write(to:URL(fileURLWithPath:"/tmp/lightnote-student-consultation.png"))
        consultation.undoManager?.groupsByEvent = false
        consultation.undoManager?.beginUndoGrouping()
        consultation.append(InkStroke(samples:[InkSample(x:80,y:160,time:1),InkSample(x:160,y:160,time:2)]))
        consultation.undoManager?.endUndoGrouping()
        consultation.eraseStrokes(ids:[form.strokes[0].id])
        try expect(consultation.state.note.strokes.count == 2,"Form background erased while writing")
        consultation.state.selectTool(.selection)
        func formSelectionEvent(_ type:NSEvent.EventType,_ point:CGPoint,_ time:Double) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:consultationCanvas.convert(point,to:nil),modifierFlags:[],timestamp:time,
                windowNumber:0,context:nil,eventNumber:0,clickCount:1,pressure:0)!
        }
        consultationCanvas.mouseDown(with:formSelectionEvent(.leftMouseDown,CGPoint(x:70,y:150),1600))
        consultationCanvas.mouseDragged(with:formSelectionEvent(.leftMouseDragged,CGPoint(x:170,y:170),1601))
        consultationCanvas.mouseUp(with:formSelectionEvent(.leftMouseUp,CGPoint(x:170,y:170),1602))
        let formSelectionBoard = NSPasteboard(name:NSPasteboard.Name("LightNote-form-selection-"+UUID().uuidString))
        try expect(consultationCanvas.copySelection(to:formSelectionBoard),"Consultation writing could not be selected")
        let selectedWriting = try NoteFile.decode(formSelectionBoard.data(forType:InkCanvasView.inkPasteboardType)!)
        try expect(selectedWriting.strokes.count == 1 && selectedWriting.strokes[0].tool == "pen","Locked form interfered with handwriting selection")
        consultation.undoInk(nil)
        try expect(consultation.state.note == form,"Undo removed consultation form")
        consultation.redoInk(nil)
        try await consultation.persistLatest()
        let savedConsultation = try NoteFile.decode(Data(contentsOf:consultationCard.url))
        try expect(savedConsultation == consultation.state.note,"Consultation writing did not save")
        try await library.createNote(template:.studentConsultation)
        let otherConsultation = library.cards.first{$0.name == "학생 신규 상담 2"}!
        try expect(otherConsultation.id != consultationCard.id,"Consultation template reused existing note")
        try await library.delete(otherConsultation)
        try await library.delete(consultationCard)
        let workbook = folder.appendingPathComponent("문제집.pdf")
        try writeWorkbook(to: workbook)
        let originalPDF = try Data(contentsOf: workbook)
        libraryController.present()
        try await library.importPDF(at: workbook)
        await library.waitForPreviews()
        guard let pdfCard = library.cards.first(where: { $0.name == "문제집" }),
              let preview = pdfCard.preview, let image = NSBitmapImageRep(data: preview),
              let pixel = image.colorAt(x: 41, y: 62)?.usingColorSpace(.sRGB),
              pixel.blueComponent - pixel.redComponent > 0.3,
              let pdfNote = NSDocumentController.shared.document(for: pdfCard.url) as? NoteDocument,
              pdfNote.state.note.pdf?.data == originalPDF, libraryController.window?.isVisible == false,
              pdfCard.url.deletingLastPathComponent().path == library.directory.path else {
            throw Failure(message: "Imported PDF did not open in its library folder with a first-page preview")
        }
        try await library.importPDF(at: workbook)
        guard let secondPDF = library.cards.first(where: { $0.name == "문제집 2" }),
              try Data(contentsOf: workbook) == originalPDF else { throw Failure(message: "Import overwrote a workbook") }
        try await library.delete(secondPDF)
        try await library.delete(pdfCard)
        print("PDF_LIBRARY_TEST_PASSED")
        let duplicated = try await library.duplicate(card)
        let duplicatedContent = try NoteFile.decode(Data(contentsOf:duplicated))
        try expect(duplicatedContent == content,"Library duplicate changed content")
        let duplicateCard = library.cards.first{$0.url == duplicated}!
        do { try await library.rename(duplicateCard,to:card.name); throw Failure(message:"Rename overwrote existing note") }
        catch is Failure { throw Failure(message:"Rename overwrote existing note") } catch {}
        try await library.delete(duplicateCard)
        try expect(!FileManager.default.fileExists(atPath:duplicated.path) && FileManager.default.fileExists(atPath:trash.appendingPathComponent(duplicated.lastPathComponent).path),"Library delete did not use trash")
        let document = try NoteDocument(contentsOf:beta,ofType:"com.lightnote.note")
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers(); document.undoManager?.groupsByEvent = false
        document.undoManager?.beginUndoGrouping()
        document.append(InkStroke(samples:[InkSample(x:100,y:800,time:1)]))
        document.undoManager?.endUndoGrouping()
        let edited = document.state.note
        let betaCard = library.cards.first{$0.url == beta}!
        defaults.set(beta.path,forKey:LightNoteDocumentController.lastDocumentKey)
        try await library.rename(betaCard,to:"열린 노트")
        let movedURL = root.appendingPathComponent("열린 노트.lightnote")
        try expect(document.fileURL == movedURL && defaults.string(forKey:LightNoteDocumentController.lastDocumentKey) == movedURL.path,"Open rename did not update document/last path")
        let movedContent = try NoteFile.decode(Data(contentsOf:movedURL))
        try expect(movedContent == edited,"Open rename lost pending input")
        let movedCard = library.cards.first{$0.url == movedURL}!
        try await library.delete(movedCard)
        try expect(NSDocumentController.shared.document(for:movedURL) == nil,"Deleting open note did not close document")
        let trashedContent = try NoteFile.decode(Data(contentsOf:trash.appendingPathComponent(movedURL.lastPathComponent)))
        try expect(trashedContent == edited,"Trash lost open edits")
        library.directory = root
        try FileManager.default.removeItem(at:broken)
        try content.encoded().write(to:root.appendingPathComponent("알고리즘 필기.lightnote"))
        var exercise = NoteFile(strokes:[rectangle]); exercise.paperStyle = .blank
        try exercise.encoded().write(to:root.appendingPathComponent("수업 연습장.lightnote"))
        library.refresh(); await library.waitForPreviews()
        try expect(library.pathTitle == "모든 노트" && library.visibleCards.count == 2 && library.visibleFolders.count == 1,
                   "Returning to root lost notes or showed an absolute path")
        let window = NSWindow(contentRect:NSRect(x:100,y:100,width:960,height:660),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.title = "노트 보관함 화면 검사"
        window.contentView = NSHostingView(rootView:NoteLibraryView(library:library))
        window.makeKeyAndOrderFront(nil)
        defer {
            window.close()
            if let original, original.processIdentifier != ProcessInfo.processInfo.processIdentifier { NSApp.yieldActivation(to:original); original.activate(options:[]) }
        }
        try await Task.sleep(for:.milliseconds(150))
        window.contentView!.layoutSubtreeIfNeeded()
        if CommandLine.arguments.contains("--glass-preview") { try await Task.sleep(for:.seconds(90)) }
        let bitmap = window.contentView!.bitmapImageRepForCachingDisplay(in:window.contentView!.bounds)!
        window.contentView!.cacheDisplay(in:window.contentView!.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/lightnote-library-preview.png"))
        func hoverViews(_ view:NSView) -> [NSView] {
            (view.identifier?.rawValue == "library-card-hover" ? [view] : []) + view.subviews.flatMap { hoverViews($0) }
        }
        let hoverTargets = hoverViews(window.contentView!)
        try expect(hoverTargets.count == 2 && hoverTargets.allSatisfy { $0.bounds.width > 140 && $0.bounds.height >= 190 },
                   "Hover tracking does not cover complete note cards")
        let hoverTarget = hoverTargets[0]
        let hoverEvent = NSEvent.enterExitEvent(with:.mouseEntered,location:.zero,modifierFlags:[],
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
            eventNumber:0,trackingNumber:0,userData:nil)!
        hoverTarget.mouseEntered(with:hoverEvent)
        try await Task.sleep(for:.milliseconds(200))
        window.contentView!.layoutSubtreeIfNeeded()
        let highlighted = window.contentView!.bitmapImageRepForCachingDisplay(in:window.contentView!.bounds)!
        window.contentView!.cacheDisplay(in:window.contentView!.bounds,to:highlighted)
        try highlighted.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/lightnote-library-hover.png"))
        hoverTarget.mouseExited(with:hoverEvent)
        for (name, scheme, favorites) in [
            ("dark-favorites", ColorScheme.dark, true),
            ("light", ColorScheme.light, false),
            ("light-favorites", ColorScheme.light, true)
        ] {
            library.favoritesOnly = favorites
            window.appearance = NSAppearance(named:scheme == .dark ? .darkAqua : .aqua)
            window.contentView = NSHostingView(rootView:NoteLibraryView(library:library)
                .environment(\.colorScheme,scheme))
            try await Task.sleep(for:.milliseconds(150))
            window.contentView!.layoutSubtreeIfNeeded()
            let preview = window.contentView!.bitmapImageRepForCachingDisplay(in:window.contentView!.bounds)!
            window.contentView!.cacheDisplay(in:window.contentView!.bounds,to:preview)
            try preview.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/lightnote-library-"+name+".png"))
        }

    }
}
