import Foundation
import CoreGraphics

/// Page-independent, in paper coordinates. Cells store stable IDs so an erase
/// or undo in the middle need only update the affected document offsets.
struct StrokeSpatialIndex {
    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }
    struct Entry {
        var offset: Int
        let bounds: CGRect
    }
    private var entries: [UUID: Entry] = [:]
    private var cells: [Cell: Set<UUID>] = [:]
    private var oversized: Set<UUID> = []
    private static let cellsPerStroke = 128
    private(set) var extent = CGRect.null

    init(_ strokes: [InkStroke]) {
        entries.reserveCapacity(strokes.count)
        for (offset, stroke) in strokes.enumerated() {
            insert(stroke, at: offset)
        }
    }

    subscript(id: UUID) -> Entry? { entries[id] }

    /// Limit both the memory spent on a single huge object and the work of
    /// enumerating empty cells in a document-sized query.
    private static func visit(_ rect: CGRect, limit: Int, _ body: (Cell) -> Void) -> Bool {
        let size: CGFloat = 128
        guard let x0 = Int(exactly: floor(rect.minX / size)),
              let x1 = Int(exactly: floor(rect.maxX / size)),
              let y0 = Int(exactly: floor(rect.minY / size)),
              let y1 = Int(exactly: floor(rect.maxY / size)),
              (CGFloat(x1) - CGFloat(x0) + 1) * (CGFloat(y1) - CGFloat(y0) + 1) <= CGFloat(limit) else { return false }
        for y in y0...y1 {
            for x in x0...x1 { body(Cell(x: x, y: y)) }
        }
        return true
    }

    private mutating func insert(_ stroke: InkStroke, at offset: Int) {
        let bounds = stroke.bounds
        entries[stroke.id] = Entry(offset: offset, bounds: bounds)
        extent = extent.union(bounds)
        let tiled = Self.visit(bounds, limit: Self.cellsPerStroke) { cells[$0, default: []].insert(stroke.id) }
        if !tiled { oversized.insert(stroke.id) }
    }

    private mutating func remove(_ id: UUID) -> Int? {
        guard let old = entries.removeValue(forKey: id) else { return nil }
        if oversized.remove(id) == nil {
            _ = Self.visit(old.bounds, limit: Self.cellsPerStroke) { cell in
                cells[cell]?.remove(id)
                if cells[cell]?.isEmpty == true { cells[cell] = nil }
            }
        }
        return old.offset
    }

    /// Apply the same edit as the document. Ordinary pen input adds one entry.
    /// The workspace only grows, so its extent need not shrink on removal.
    mutating func apply(_ delta: RecoveryDelta, strokes: [InkStroke]) {
        var shifted = strokes.count
        for id in delta.removed {
            if let offset = remove(id) { shifted = min(shifted, offset) }
        }
        for put in delta.puts {
            let old = remove(put.stroke.id)
            if old != put.index { shifted = min(shifted, old ?? put.index, put.index) }
            insert(put.stroke, at: put.index)
        }
        for offset in shifted..<strokes.count {
            entries[strokes[offset].id]?.offset = offset
        }
    }

    /// Query before decoding images or constructing paths. A drag preview may
    /// enter the dirty area from anywhere. Paint each object once, in file order.
    func offsets(in rect: CGRect, selected: Set<UUID> = [], transform: CGAffineTransform = .identity,
                 resizing strokes: [InkStroke]? = nil) -> [Int] {
        guard !rect.isNull else { return [] }
        var candidates = oversized
        let tiled = Self.visit(rect, limit: 4096) { cell in
            if let bucket = cells[cell] { candidates.formUnion(bucket) }
        }
        if !tiled { candidates = Set(entries.keys) }
        if !transform.isIdentity { candidates.formUnion(selected) }
        return candidates.compactMap { id -> Int? in
            guard let entry = entries[id] else { return nil }
            var bounds = entry.bounds
            if !transform.isIdentity && selected.contains(id) {
                bounds = strokes?[entry.offset].resizedBounds(bounds, using: transform) ?? bounds.applying(transform)
            }
            return bounds.intersects(rect) ? entry.offset : nil
        }.sorted()
    }
}
