import Foundation
import CoreGraphics

public struct InkColor: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double
    public init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    public static let black = InkColor(0.08, 0.09, 0.12)
    public static let blue = InkColor(0.15, 0.35, 0.85)
    public static let red = InkColor(0.85, 0.18, 0.22)
    public static let green = InkColor(0.08, 0.52, 0.36)
    public var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [red, green, blue, alpha])!
    }
}

public struct InkSample: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var time: Double
    public var pressure: Double?
    public init(x: Double, y: Double, time: Double, pressure: Double? = nil) {
        self.x = x; self.y = y; self.time = time; self.pressure = pressure
    }
    public var point: CGPoint { CGPoint(x: x, y: y) }
}

public struct InkStroke: Codable, Equatable, Sendable, Identifiable {
    static let widthRange = 0.1...100.0
    public var id: UUID
    public var color: InkColor
    public var width: Double
    public var tool: String
    public var locked: Bool? = nil
    public var isLocked: Bool { locked == true }
    public var imagePNG: Data? = nil
    public var imageQuarterTurns: Int? = nil
    // Q arrows normally derive their head from the last few points. After a
    // resize, retain the transformed wings relative to the tip so a minimum
    // head size or a different tail direction cannot change the preview.
    fileprivate var resizedArrowWings: [CGPoint]? = nil

    /// Applies image orientation in a top-down drawing context.
    public func orientImage(in context: CGContext) -> CGRect {
        if samples.count == 3 {
            context.concatenate(imageFrame)
            return CGRect(x:0,y:0,width:1,height:1)
        }
        let bounds = pointBounds
        let turns = (imageQuarterTurns ?? 0) % 4
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(turns) * .pi / 2)
        let size = turns.isMultiple(of: 2) ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        return CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }
    private var imageFrame: CGAffineTransform {
        let origin = samples[0].point
        let right = samples[1].point
        let bottom = samples[2].point
        return CGAffineTransform(a:right.x-origin.x,b:right.y-origin.y,
                                 c:bottom.x-origin.x,d:bottom.y-origin.y,tx:origin.x,ty:origin.y)
    }

    fileprivate var hasValidImageFrame: Bool {
        switch samples.count {
        case 2: return pointBounds.width > 0 && pointBounds.height > 0
        case 3:
            let frame = imageFrame
            return abs(frame.a * frame.d - frame.b * frame.c) > 0
        default: return false
        }
    }

    public func imageWithExplicitCorners() -> InkStroke {
        guard tool == "image", samples.count == 2 else { return self }
        let bounds = pointBounds
        let transform = CGAffineTransform(rotationAngle: CGFloat((imageQuarterTurns ?? 0) % 4) * .pi / 2)
        let turns = imageQuarterTurns ?? 0
        let width = turns.isMultiple(of:2) ? bounds.width : bounds.height
        let height = turns.isMultiple(of:2) ? bounds.height : bounds.width
        var copy = self
        copy.imageQuarterTurns = nil
        copy.samples = [CGPoint(x:-width/2,y:-height/2),CGPoint(x:width/2,y:-height/2),
                        CGPoint(x:-width/2,y:height/2)].map {
            let point = $0.applying(transform)
            return InkSample(x:bounds.midX+point.x,y:bounds.midY+point.y,time:samples[0].time)
        }
        return copy
    }
    public var samples: [InkSample]
    public init(id: UUID = UUID(), color: InkColor = .black, width: Double = 1,
                samples: [InkSample]) {
        self.id = id; self.color = color; self.width = width; self.tool = "pen"; self.samples = samples
    }

    /// The square root of the area ratio is the uniform scale for a corner
    /// drag, and the geometric mean of the two scales for a side drag.
    func resizedWidth(using transform: CGAffineTransform) -> Double {
        guard tool != "image" else { return width }
        let scale = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
        return min(Self.widthRange.upperBound, max(Self.widthRange.lowerBound, width * scale))
    }

    /// A resize scales the path along each axis, but its outline stays round
    /// and the redraw padding stays constant. Reuse the indexed bounds.
    func resizedBounds(_ original: CGRect, using transform: CGAffineTransform) -> CGRect {
        let scaled = original.applying(transform)
        guard tool != "image" else { return scaled }
        let oldInset = width / 2 + redrawPadding
        let newInset = resizedWidth(using: transform) / 2 + redrawPadding
        return scaled.insetBy(dx: oldInset * abs(transform.a) - newInset,
                              dy: oldInset * abs(transform.d) - newInset)
    }

    func transformed(using transform: CGAffineTransform, resizing: Bool) -> InkStroke {
        var copy = self
        if resizing { copy.width = resizedWidth(using: transform) }
        if tool == "freeArrow", resizing || resizedArrowWings != nil {
            let head = freeArrowHead
            if head.count == 3 {
                var linear = transform
                linear.tx = 0
                linear.ty = 0
                copy.resizedArrowWings = [head[0], head[2]].map {
                    CGPoint(x: $0.x - head[1].x, y: $0.y - head[1].y).applying(linear)
                }
            }
        }
        for index in samples.indices {
            let point = samples[index].point.applying(transform)
            copy.samples[index].x = point.x
            copy.samples[index].y = point.y
        }
        return copy
    }

    /// Swept eraser hit test: segment crossings count even when events are far apart.
    public func intersectsEraser(from start: CGPoint, to end: CGPoint, radius: CGFloat, polyline: [CGPoint]? = nil) -> Bool {
        guard tool != "image" else { return false }
        let reach = radius + width / 2 + 0.000001
        let area = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
            .insetBy(dx: -reach, dy: -reach)
        guard bounds.intersects(area) else { return false }
        let points = polyline ?? InkPathBuilder.make(stroke: self).points
        guard let first = points.first else { return false }
        func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : max(0, min(1, ((p.x-a.x)*dx + (p.y-a.y)*dy) / length))
            return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
        }
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x-a.x)*(c.y-a.y) - (b.y-a.y)*(c.x-a.x)
        }
        if distance(first, start, end) <= reach { return true }
        for i in points.indices.dropFirst() {
            let a = points[i-1], b = points[i]
            let c1 = cross(start, end, a), c2 = cross(start, end, b)
            let c3 = cross(a, b, start), c4 = cross(a, b, end)
            if ((c1 < 0 && c2 > 0) || (c1 > 0 && c2 < 0)),
               ((c3 < 0 && c4 > 0) || (c3 > 0 && c4 < 0)) { return true }
            if min(distance(a, start, end), distance(b, start, end),
                   distance(start, a, b), distance(end, a, b)) <= reach { return true }
        }
        return false
    }

    /// Extra invalidation margin, not part of the visible ink.
    var redrawPadding: CGFloat { tool == "image" ? 0 : 2 }
    public var bounds: CGRect {
        if tool == "image", samples.count == 3 {
            return CGRect(x:0,y:0,width:1,height:1).applying(imageFrame)
        }
        guard let first = samples.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in samples.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        for point in freeArrowHead {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        let rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return tool == "image" ? rect : rect.insetBy(dx: -width / 2 - redrawPadding, dy: -width / 2 - redrawPadding)
    }
}

public enum PaperStyle: String, Codable, CaseIterable, Sendable {
    case blank, grid
}

public struct NoteFile: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    // Older readers must reject PDF notes instead of silently dropping the background.
    public var version: Int = 1
    static let maximumY: Double = 2_000_000
    public var pageWidth: Double = 794
    public var pageHeight: Double = 1123
    public var paperStyle: PaperStyle = .grid
    private(set) var pdf: PDFBackground?
    public var strokes: [InkStroke] = []
    public init(strokes: [InkStroke] = []) { self.strokes = strokes }
    init(importingPDF data: Data) throws {
        let source = try PDFBackground(data)
        version = Self.currentVersion
        pdf = source
        pageWidth = source.slot.width
        pageHeight = source.slot.height
        paperStyle = .blank
    }

    private enum CodingKeys: String, CodingKey {
        case version, pageWidth, pageHeight, paperStyle, strokes, pdf
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard (1...Self.currentVersion).contains(version) else { throw NoteError.unsupportedVersion(version) }
        pdf = try values.decodeIfPresent(PDFBackground.self, forKey: .pdf)
        pageWidth = try values.decode(Double.self, forKey: .pageWidth)
        pageHeight = try values.decode(Double.self, forKey: .pageHeight)
        // Documents created before paper styles were introduced remain plain paper.
        paperStyle = try values.decodeIfPresent(PaperStyle.self, forKey: .paperStyle) ?? .blank
        strokes = try values.decode([InkStroke].self, forKey: .strokes)
    }

    public func encoded() throws -> Data {
        try validate()
        return try JSONEncoder().encode(self)
    }
    public static func decode(_ data: Data) throws -> NoteFile {
        let note = try JSONDecoder().decode(NoteFile.self, from: data)
        try note.validate()
        return note
    }
    // Validate before replacing the open document, including values that could break rendering.
    public func validate() throws {
        guard (1...Self.currentVersion).contains(version) else { throw NoteError.unsupportedVersion(version) }
        guard version == (pdf == nil ? 1 : 2) else { throw NoteError.invalidData }
        if let pdf, pdf.slot != CGSize(width: pageWidth, height: pageHeight) { throw NoteError.invalidData }
        guard pageWidth.isFinite, pageHeight.isFinite,
              (100...10000).contains(pageWidth), (100...10000).contains(pageHeight) else {
            throw NoteError.invalidData
        }
        var ids = Set<UUID>()
        for stroke in strokes {
            guard ids.insert(stroke.id).inserted, ["pen", "ellipse", "rectangle", "arrow", "freeArrow", "image"].contains(stroke.tool),
                  stroke.width.isFinite, InkStroke.widthRange.contains(stroke.width),
                  !stroke.samples.isEmpty else { throw NoteError.invalidData }
            if stroke.tool == "image" {
                guard let data = stroke.imagePNG, data.count <= 50_000_000,
                      data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                      stroke.hasValidImageFrame else { throw NoteError.invalidData }
            }
            if let wings = stroke.resizedArrowWings {
                guard stroke.tool == "freeArrow", wings.count == 2,
                      wings.allSatisfy({ abs($0.x) <= 200_000 && abs($0.y) <= 200_000 }) else {
                    throw NoteError.invalidData
                }
            }
            for c in [stroke.color.red, stroke.color.green, stroke.color.blue, stroke.color.alpha] {
                guard c.isFinite, (0...1).contains(c) else { throw NoteError.invalidData }
            }
            for p in stroke.samples {
                guard p.x.isFinite, p.y.isFinite, abs(p.x) <= 100000, (-100000...Self.maximumY).contains(p.y),
                      p.time.isFinite else { throw NoteError.invalidData }
                if let pressure = p.pressure, !pressure.isFinite || !(0...1).contains(pressure) {
                    throw NoteError.invalidData
                }
            }
        }
    }
}

public enum NoteError: LocalizedError {
    case unsupportedVersion(Int), invalidData
    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): return "지원하지 않는 LightNote 문서 버전입니다 (\(version))."
        case .invalidData: return "문서의 필기 데이터가 올바르지 않습니다. 원본 파일은 변경하지 않았습니다."
        }
    }
}

/// Incremental, shape-preserving cubic interpolation through every distinct input point.
/// One segment waits for the next tangent; the live preview still reaches the newest sample.
public final class InkPathBuilder {
    public let path = CGMutablePath()
    public private(set) var points: [CGPoint] = []
    public private(set) var lastPoint: CGPoint?
    private var pendingStart: CGPoint?
    private var beforePending: CGPoint?
    private let spacing: CGFloat = 0.5

    public init() {}
    private func tangent(_ before: CGPoint?, _ current: CGPoint, _ after: CGPoint?) -> CGPoint {
        guard let before else {
            return CGPoint(x: (after?.x ?? current.x)-current.x, y: (after?.y ?? current.y)-current.y)
        }
        guard let after else { return CGPoint(x: current.x-before.x, y: current.y-before.y) }
        func component(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            // At extrema or intentional reversals, avoid overshoot and tiny loops.
            guard a * b > 0 else { return 0 }
            return 2 * a * b / (a + b)
        }
        return CGPoint(x: component(current.x-before.x, after.x-current.x),
                       y: component(current.y-before.y, after.y-current.y))
    }
    private func segment(from start: CGPoint, to end: CGPoint, next: CGPoint?) {
        let first = tangent(beforePending, start, end)
        let second = tangent(start, end, next)
        let c1 = CGPoint(x: start.x + first.x/3, y: start.y + first.y/3)
        let c2 = CGPoint(x: end.x - second.x/3, y: end.y - second.y/3)
        let maxEdge = max(hypot(c1.x-start.x, c1.y-start.y), hypot(c2.x-c1.x, c2.y-c1.y),
                          hypot(end.x-c2.x, end.y-c2.y))
        let steps = max(2, min(4096, Int(ceil(3 * maxEdge / spacing))))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), u = 1-t
            let p = i == steps ? end : CGPoint(
                x: u*u*u*start.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*end.x,
                y: u*u*u*start.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*end.y)
            path.addLine(to: p)
            points.append(p)
        }
    }
    public func append(_ point: CGPoint) {
        guard let previous = lastPoint else {
            path.move(to: point); points.append(point); lastPoint = point
            return
        }
        guard point != previous else { return }
        if let start = pendingStart {
            segment(from: start, to: previous, next: point)
            beforePending = start
        }
        pendingStart = previous
        lastPoint = point
    }
    public func finish() {
        if let start = pendingStart, let lastPoint {
            segment(from: start, to: lastPoint, next: nil)
            pendingStart = nil
        }
    }
    public static func make(stroke: InkStroke) -> InkPathBuilder {
        guard stroke.tool != "pen" else { return make(samples: stroke.samples) }
        if stroke.tool == "freeArrow" {
            let builder = make(samples: stroke.samples)
            let head = stroke.freeArrowHead
            if !head.isEmpty { builder.path.addLines(between: head); builder.points.append(contentsOf: head) }
            return builder
        }
        let builder = InkPathBuilder()
        builder.points = stroke.samples.map(\.point)
        builder.path.addLines(between: builder.points)
        if stroke.tool == "ellipse" || stroke.tool == "rectangle" { builder.path.closeSubpath() }
        return builder
    }
    public static func make(samples: [InkSample]) -> InkPathBuilder {
        let builder = InkPathBuilder()
        for sample in samples { builder.append(sample.point) }
        builder.finish()
        return builder
    }
}

/// Transient laser timing is separate from persistent ink and uses monotonic uptime.
public enum LaserTiming {
    public static func opacity(releasedAt: TimeInterval?, now: TimeInterval) -> Double {
        guard let releasedAt else { return 1 }
        return max(0, min(1, 1 - (now - releasedAt) / 1.3))
    }
}

public enum InkShapeKind: String, Sendable { case ellipse, rectangle, arrow }

extension InkStroke {
    public var pointBounds: CGRect {
        guard let first = samples.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in samples.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX-minX, height: maxY-minY)
    }
    public static func shape(_ kind: InkShapeKind, from start: CGPoint, to end: CGPoint,
                             constrained: Bool, color: InkColor, width: Double,
                             id: UUID = UUID(), time: Double = 0) -> InkStroke? {
        var dx = end.x-start.x, dy = end.y-start.y
        if kind == .arrow {
            let length = hypot(dx, dy)
            guard length >= 1 else { return nil }
            let ux = dx/length, uy = dy/length
            let head = min(length * 0.3, max(10, width*4))
            let wing1 = CGPoint(x: end.x-ux*head-uy*head*0.5, y: end.y-uy*head+ux*head*0.5)
            let wing2 = CGPoint(x: end.x-ux*head+uy*head*0.5, y: end.y-uy*head-ux*head*0.5)
            var stroke = InkStroke(id: id, color: color, width: width,
                samples: [start, end, wing1, end, wing2].map { InkSample(x: $0.x, y: $0.y, time: time) })
            stroke.tool = "arrow"
            return stroke
        }
        if constrained {
            let size = max(abs(dx), abs(dy))
            dx = (dx < 0 ? -1 : 1) * size; dy = (dy < 0 ? -1 : 1) * size
        }
        let rect = CGRect(x: min(start.x, start.x+dx), y: min(start.y, start.y+dy), width: abs(dx), height: abs(dy))
        guard rect.width >= 0.1, rect.height >= 0.1 else { return nil }
        var points: [CGPoint]
        if kind == .rectangle {
            points = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                      CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
                      CGPoint(x: rect.minX, y: rect.minY)]
        } else {
            let steps = max(64, min(2048, Int(ceil(.pi * (rect.width+rect.height) / 0.75 / 4)) * 4))
            points = (0..<steps).map { i in
                let angle = CGFloat(i) * 2 * .pi / CGFloat(steps)
                return CGPoint(x: rect.midX + rect.width/2*cos(angle), y: rect.midY + rect.height/2*sin(angle))
            }
            points.append(points[0])
        }
        var stroke = InkStroke(id: id, color: color, width: width,
            samples: points.map { InkSample(x: $0.x, y: $0.y, time: time) })
        stroke.tool = kind.rawValue
        return stroke
    }
}

extension InkStroke {
    public func copied(offset: CGSize) -> InkStroke {
        var copy = self
        copy.id = UUID()
        for index in copy.samples.indices {
            copy.samples[index].x += offset.width
            copy.samples[index].y += offset.height
        }
        return copy
    }
}


extension InkStroke {
    /// A short arc-length lookback stabilizes release jitter without straightening the shaft.
    /// Only the recent tail is visited, so live preview does not rescan long strokes.
    public var freeArrowHead: [CGPoint] {
        guard tool == "freeArrow", let tip = samples.last?.point, samples.count > 1 else { return [] }
        if let wings = resizedArrowWings, wings.count == 2 {
            return [CGPoint(x: tip.x + wings[0].x, y: tip.y + wings[0].y), tip,
                    CGPoint(x: tip.x + wings[1].x, y: tip.y + wings[1].y)]
        }
        let desired = max(10, width * 4)
        let lookback = min(8, max(4, desired * 0.6))
        let budget = desired / 0.35
        var length: CGFloat = 0
        var previous = tip
        var anchor: CGPoint?
        var nearest: CGPoint?
        for sample in samples.dropLast().reversed() {
            let point = sample.point
            let distance = hypot(point.x-previous.x, point.y-previous.y)
            guard distance > 0 else { continue }
            if nearest == nil { nearest = point }
            if anchor == nil, length + distance >= lookback {
                let t = (lookback-length)/distance
                anchor = CGPoint(x: previous.x+(point.x-previous.x)*t, y: previous.y+(point.y-previous.y)*t)
            }
            length += distance
            previous = point
            if length >= budget { break }
        }
        guard length >= 1 else { return [] }
        var start = anchor ?? previous
        if hypot(tip.x-start.x, tip.y-start.y) < 0.0001, let nearest { start = nearest }
        let distance = hypot(tip.x-start.x, tip.y-start.y)
        guard distance > 0.0001 else { return [] }
        let ux = (tip.x-start.x)/distance, uy = (tip.y-start.y)/distance
        let size = min(desired, length * 0.35)
        return [CGPoint(x: tip.x-ux*size-uy*size*0.5, y: tip.y-uy*size+ux*size*0.5),
                tip, CGPoint(x: tip.x-ux*size+uy*size*0.5, y: tip.y-uy*size-ux*size*0.5)]
    }
    public var freeArrowHeadBounds: CGRect {
        let head = freeArrowHead
        guard let first = head.first else { return .null }
        return head.dropFirst().reduce(CGRect(origin: first, size: .zero)) { rect, point in
            CGRect(x: min(rect.minX,point.x), y: min(rect.minY,point.y),
                   width: max(rect.maxX,point.x)-min(rect.minX,point.x), height: max(rect.maxY,point.y)-min(rect.minY,point.y))
        }
    }
}


extension InkStroke {
    /// A constrained pen stroke remains ordinary ink for copying, erasing and old notes.
    public func straightened() -> InkStroke {
        guard tool == "pen", let first = samples.first, let last = samples.last else { return self }
        var copy = self
        copy.samples = [first, last]
        return copy
    }
}
