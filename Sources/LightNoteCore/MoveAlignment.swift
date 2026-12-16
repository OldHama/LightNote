import CoreGraphics
import Foundation

/// The grid is anchored at the paper origin, independent of the viewport.
struct GridSnap: Equatable {
    let spacing: CGFloat
    let radius: CGFloat

    init?(paper: PaperStyle, spacing: CGFloat, scale: CGFloat) {
        guard paper == .grid, spacing.isFinite, spacing > 0, scale.isFinite, scale > 0 else { return nil }
        self.spacing = spacing
        // Leave room for free placement between lines even when zoomed out.
        radius = min(5 / scale, spacing * 0.4)
    }

    func coordinate(_ value: CGFloat) -> CGFloat? {
        let nearest = (value / spacing).rounded() * spacing
        guard abs(nearest) <= NoteFile.maximumY, abs(nearest - value) <= radius else { return nil }
        return nearest
    }

    func snap(_ point: CGPoint) -> CGPoint {
        CGPoint(x: coordinate(point.x) ?? point.x, y: coordinate(point.y) ?? point.y)
    }

    func line(from start: CGPoint, to end: CGPoint) -> (CGPoint, CGPoint) {
        let a = snap(start), b = snap(end)
        // Do not collapse a short line or erase an arrowhead at an intersection.
        if start != end && hypot(b.x - a.x, b.y - a.y) < 1 { return (start, end) }
        return (a, b)
    }

    func rectangle(from start: CGPoint, to end: CGPoint, square: Bool) -> (CGPoint, CGPoint) {
        let a = snap(start)
        var b = snap(end)
        if square {
            // The pointer may be on a different grid line than the visible corner.
            // Preserve the original quadrant even if the shorter axis snapped to zero.
            var side = max(abs(b.x - a.x), abs(b.y - a.y))
            if side == 0, start != end {
                side = max(abs(end.x - start.x), abs(end.y - start.y))
            }
            b = CGPoint(x: a.x + (end.x < start.x ? -side : side),
                        y: a.y + (end.y < start.y ? -side : side))
        } else {
            // Keep the first corner anchored. If both edges snap to one line,
            // retain the user's signed drag distance on that axis alone.
            if a.x == b.x { b.x = a.x + (end.x - start.x) }
            if a.y == b.y { b.y = a.y + (end.y - start.y) }
        }
        return (a, b)
    }
}

/// One drag's visible targets, in canvas coordinates. The pointer always stays
/// relative to the original selection, so snapping never accumulates drift.
struct MoveAlignment {
    struct Guide: Equatable {
        let start: CGPoint
        let end: CGPoint
    }

    private struct Target {
        let position: CGFloat
        let isCenter: Bool
        let bounds: CGRect
    }
    private struct Match {
        let target: Target
        let anchor: Int
    }
    private struct Axis {
        let targets: [Target]
        let vertical: Bool
        var match: Match?
        var gridPosition: CGFloat?

        init(_ rects: [CGRect], vertical: Bool) {
            self.vertical = vertical
            var anchors: [Target] = []
            anchors.reserveCapacity(3 * rects.count)
            for rect in rects {
                anchors.append(Target(position: vertical ? rect.minX : rect.minY, isCenter: false, bounds: rect))
                anchors.append(Target(position: vertical ? rect.midX : rect.midY, isCenter: true, bounds: rect))
                anchors.append(Target(position: vertical ? rect.maxX : rect.maxY, isCenter: false, bounds: rect))
            }
            targets = anchors.sorted { $0.position < $1.position }
        }

        mutating func correction(box: CGRect, minimum: CGFloat, scale: CGFloat,
                                 grid: GridSnap?, gridBox: CGRect) -> CGFloat {
            let anchors = vertical ? [box.minX, box.midX, box.maxX] : [box.minY, box.midY, box.maxY]
            let perpendicular = vertical ? box.midY : box.midX
            gridPosition = nil
            // A slightly wider release distance prevents flicker between close guides.
            if let match {
                let delta = match.target.position - anchors[match.anchor]
                if abs(delta) <= 8 / scale && delta >= minimum { return delta }
            }
            match = nil
            let radius = 5 / scale
            var best: CGFloat = .infinity
            var bestDistance: CGFloat = .infinity
            for anchor in [1, 0, 2] {
                let position = anchors[anchor]
                var low = 0, high = targets.count
                while low < high {
                    let mid = (low + high) / 2
                    if targets[mid].position < position - radius { low = mid + 1 }
                    else { high = mid }
                }
                for target in targets[low...] {
                    let delta = target.position - position
                    if delta > radius { break }
                    guard target.isCenter == (anchor == 1), delta >= minimum else { continue }
                    let distance = abs(perpendicular - (vertical ? target.bounds.midY : target.bounds.midX))
                    if abs(delta) < abs(best) || (abs(delta) == abs(best) && distance < bestDistance) {
                        best = delta
                        bestDistance = distance
                        match = Match(target: target, anchor: anchor)
                    }
                }
            }
            // An object guide has priority on its own axis. The other axis can
            // still snap to the grid, even when there are no other objects.
            if let grid, match == nil {
                let positions = vertical ? [gridBox.midX, gridBox.minX, gridBox.maxX]
                                         : [gridBox.midY, gridBox.minY, gridBox.maxY]
                let thin = positions[2] - positions[1] <= 2 * grid.radius
                for position in positions.prefix(thin ? 1 : 3) {
                    guard let line = grid.coordinate(position) else { continue }
                    let delta = line - position
                    if delta >= minimum && abs(delta) < abs(best) {
                        best = delta
                        gridPosition = line
                    }
                }
            }
            return best.isFinite ? best : 0
        }
    }

    private var vertical: Axis
    private var horizontal: Axis
    private(set) var guides: [Guide] = []

    init(targets: [CGRect]) {
        vertical = Axis(targets, vertical: true)
        horizontal = Axis(targets, vertical: false)
    }

    mutating func offset(for source: CGRect, proposed: CGSize, minimum: CGSize,
                         scale: CGFloat, bypass: Bool, grid: GridSnap? = nil, gridSource: CGRect? = nil) -> CGSize {
        guides.removeAll(keepingCapacity: true)
        var delta = CGSize(width: max(minimum.width, proposed.width), height: max(minimum.height, proposed.height))
        guard !bypass, proposed != .zero else {
            vertical.match = nil
            horizontal.match = nil
            return proposed == .zero ? .zero : delta
        }
        let box = source.offsetBy(dx: delta.width, dy: delta.height)
        let gridBox = gridSource?.offsetBy(dx: delta.width, dy: delta.height) ?? box
        delta.width += vertical.correction(box: box, minimum: minimum.width - delta.width,
                                          scale: scale, grid: grid, gridBox: gridBox)
        delta.height += horizontal.correction(box: box, minimum: minimum.height - delta.height,
                                             scale: scale, grid: grid, gridBox: gridBox)
        let moved = source.offsetBy(dx: delta.width, dy: delta.height)
        if let x = vertical.match?.target.position ?? vertical.gridPosition {
            let span = vertical.match?.target.bounds.union(moved) ?? moved
            guides.append(Guide(start: CGPoint(x: x, y: span.minY), end: CGPoint(x: x, y: span.maxY)))
        }
        if let y = horizontal.match?.target.position ?? horizontal.gridPosition {
            let span = horizontal.match?.target.bounds.union(moved) ?? moved
            guides.append(Guide(start: CGPoint(x: span.minX, y: y), end: CGPoint(x: span.maxX, y: y)))
        }
        return delta
    }
}
