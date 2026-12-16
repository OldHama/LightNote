import CoreGraphics
import Foundation
import ImageIO

enum NotePDFError: LocalizedError {
    case unreadable, protectedFile, tooLarge, invalidPage(Int), writeFailed, invalidImage

    var errorDescription: String? {
        switch self {
        case .unreadable: "읽을 수 있는 PDF가 아닙니다. 파일을 확인해 주세요."
        case .protectedFile: "암호 또는 복사·인쇄 제한이 있는 PDF입니다. 제한이 없는 파일을 선택해 주세요."
        case .tooLarge: "PDF가 너무 큽니다. 100MB 이하, 1,500페이지 이하로 나눠서 가져와 주세요."
        case .invalidPage(let page): "PDF의 \(page)페이지를 읽을 수 없습니다."
        case .writeFailed: "PDF를 저장할 수 없습니다. 저장 위치와 여유 공간을 확인해 주세요."
        case .invalidImage: "노트의 이미지를 읽을 수 없어 내보내지 못했습니다."
        }
    }
}

/// The original bytes are the only persisted PDF state. Every reader builds
/// its own Quartz document and derives the same top-down layout from it.
struct PDFBackground: Codable, Equatable, Sendable {
    static let byteLimit = 100_000_000
    let data: Data
    let sizes: [CGSize]
    let slot: CGSize

    static func document(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    init(_ data: Data) throws {
        guard data.count <= Self.byteLimit else { throw NotePDFError.tooLarge }
        guard let document = Self.document(data) else { throw NotePDFError.unreadable }
        guard document.isUnlocked, !document.isEncrypted || (document.allowsCopying && document.allowsPrinting)
        else { throw NotePDFError.protectedFile }
        guard document.numberOfPages > 0 else { throw NotePDFError.unreadable }
        guard document.numberOfPages <= 1500 else { throw NotePDFError.tooLarge }
        var sizes: [CGSize] = []
        var slot = CGSize(width: 100, height: 100)
        for number in 1...document.numberOfPages {
            guard let page = document.page(at: number) else { throw NotePDFError.invalidPage(number) }
            let crop = page.getBoxRect(.cropBox)
            guard crop.minX.isFinite, crop.minY.isFinite, crop.width.isFinite, crop.height.isFinite,
                  crop.width >= 1, crop.height >= 1, crop.width <= 100_000, crop.height <= 100_000 else {
                throw NotePDFError.invalidPage(number)
            }
            let size = page.rotationAngle % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
            sizes.append(size)
            let scale = Self.scale(for: size)
            slot.width = max(slot.width, ceil(size.width * scale))
            slot.height = max(slot.height, ceil(size.height * scale))
        }
        self.data = data
        self.sizes = sizes
        self.slot = slot
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(Data.self))
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(data)
    }

    // Match the long side of a normal LightNote page, keeping the original aspect ratio.
    static func scale(for size: CGSize) -> CGFloat { 1123 / max(size.width, size.height) }
    func frame(_ index: Int) -> CGRect {
        let size = sizes[index], scale = Self.scale(for: size)
        return CGRect(x: 0, y: CGFloat(index) * slot.height, width: size.width * scale, height: size.height * scale)
    }

    /// Call with a top-down canvas CTM. Quartz handles crop offsets and /Rotate.
    static func draw(_ page: CGPDFPage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.translateBy(x: rect.minX, y: rect.maxY)
        // Quartz may center a small page at its original size when fitting it
        // into a larger rect. Handle scaling explicitly and ask only for the
        // crop origin and rotation at native size.
        let crop = page.getBoxRect(.cropBox)
        let size = page.rotationAngle % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
        context.scaleBy(x: rect.width / size.width, y: -rect.height / size.height)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        context.restoreGState()
    }
}

struct NotePaper: Sendable {
    let paper: InkColor
    let grid: InkColor
    let spacing: Double

    func drawGrid(in rect: CGRect, context: CGContext, thumbnailScale: CGFloat? = nil) {
        guard spacing.isFinite, spacing >= 1, !rect.isEmpty else { return }
        let step = thumbnailScale.map { spacing * max(1, ceil(5 / (spacing * $0))) } ?? spacing
        context.saveGState()
        context.clip(to: rect)
        context.setStrokeColor(grid.cgColor)
        context.setLineWidth(thumbnailScale.map { 0.4 / $0 } ?? 0.5)
        context.beginPath()
        for x in stride(from: ceil(rect.minX / step) * step, through: rect.maxX, by: step) {
            context.move(to: CGPoint(x: x, y: rect.minY))
            context.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        for y in stride(from: ceil(rect.minY / step) * step, through: rect.maxY, by: step) {
            context.move(to: CGPoint(x: rect.minX, y: y))
            context.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        context.strokePath()
        context.restoreGState()
    }
}

/// Used off the main thread for library previews and PDF export. No transient
/// editor state (selection, laser, handles, page guides) enters the output.
enum NotePageRenderer {
    static func draw(_ stroke: InkStroke, in context: CGContext, minimumWidth: CGFloat = 0) throws {
        if stroke.tool == "image" {
            guard let data = stroke.imagePNG, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw NotePDFError.invalidImage }
            context.saveGState()
            let rect = stroke.orientImage(in: context)
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
            return
        }
        let width = max(stroke.width, minimumWidth)
        context.setStrokeColor(stroke.color.cgColor)
        context.setFillColor(stroke.color.cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if let first = stroke.samples.first?.point, stroke.samples.allSatisfy({ $0.point == first }) {
            context.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
        } else {
            context.addPath(InkPathBuilder.make(stroke: stroke).path)
            context.strokePath()
        }
    }

    static func drawPaper(_ note: NoteFile, style: NotePaper, pdf: CGPDFDocument?, index: Int,
                          rect: CGRect, context: CGContext, thumbnailScale: CGFloat? = nil) throws {
        context.setFillColor(note.paperStyle == .grid ? style.paper.cgColor : CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        if let background = note.pdf, background.sizes.indices.contains(index) {
            guard let page = pdf?.page(at: index + 1) else { throw NotePDFError.invalidPage(index + 1) }
            PDFBackground.draw(page, in: background.frame(index), context: context)
        }
        if note.paperStyle == .grid { style.drawGrid(in: rect, context: context, thumbnailScale: thumbnailScale) }
    }
}

extension NoteFile {
    static func importingPDF(at url: URL) throws -> NoteFile {
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > PDFBackground.byteLimit {
            throw NotePDFError.tooLarge
        }
        return try NoteFile(importingPDF: Data(contentsOf: url))
    }

    /// Compute page membership once, in document order. A crossing stroke is
    /// clipped by both adjacent sheets. Empty viewport space adds no pages.
    func exportPDF(to destination: URL, style: NotePaper) throws {
        try validate()
        let original = pdf.flatMap { PDFBackground.document($0.data) }
        let floorCount = pdf?.sizes.count ?? 1
        var count = floorCount
        var offsets: [Int: [Int]] = [:]
        var extents: [Int: CGRect] = [:]
        for (offset, stroke) in strokes.enumerated() {
            let box = stroke.bounds.insetBy(dx: stroke.redrawPadding, dy: stroke.redrawPadding)
            let first = max(0, Int(floor(box.minY / pageHeight)))
            let last = max(first, Int(ceil(box.maxY / pageHeight)) - 1)
            count = max(count, last + 1)
            for index in first...last {
                offsets[index, default: []].append(offset)
                extents[index] = (extents[index] ?? .null).union(box)
            }
        }

        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let output = CGContext(temporary as CFURL, mediaBox: nil, nil) else { throw NotePDFError.writeFailed }
        do {
            for index in 0..<count {
                try Task.checkCancellation()
                try autoreleasepool {
                    let top = CGFloat(index) * pageHeight
                    var rect = CGRect(x: 0, y: top, width: pageWidth, height: pageHeight)
                    var pointsPerUnit: CGFloat = 1
                    if let pdf, pdf.sizes.indices.contains(index) {
                        rect = pdf.frame(index)
                        pointsPerUnit = 1 / PDFBackground.scale(for: pdf.sizes[index])
                    }
                    if let ink = extents[index] {
                        // Keep handwritten notes beside the original page, including
                        // on a narrower page within a mixed-orientation workbook.
                        let y = index == 0 ? min(0, ink.minY) : top
                        rect = rect.union(CGRect(x: ink.minX, y: y, width: ink.width,
                                                height: max(0, min(ink.maxY, top + pageHeight) - y)))
                    }
                    var media = CGRect(x: 0, y: 0, width: rect.width * pointsPerUnit, height: rect.height * pointsPerUnit)
                    let info = [kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)]
                    output.beginPDFPage(info as CFDictionary)
                    defer { output.endPDFPage() }
                    output.translateBy(x: 0, y: media.height)
                    output.scaleBy(x: pointsPerUnit, y: -pointsPerUnit)
                    output.translateBy(x: -rect.minX, y: -rect.minY)
                    output.clip(to: rect)
                    try NotePageRenderer.drawPaper(self, style: style, pdf: original, index: index, rect: rect, context: output)
                    for offset in offsets[index] ?? [] {
                        try NotePageRenderer.draw(strokes[offset], in: output)
                    }
                }
            }
        } catch {
            output.closePDF()
            throw error
        }
        output.closePDF()
        guard let check = CGPDFDocument(temporary as CFURL), check.numberOfPages == count else {
            throw NotePDFError.writeFailed
        }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }
}
