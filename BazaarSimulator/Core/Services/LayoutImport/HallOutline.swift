import Foundation
import simd

/// The floor of an imported plan. The walls of a plan also enclose the lobby and the rooms behind the hall, so the box
/// around every wall is larger than the hall. The hall is the smallest box that holds most of the booths and has
/// each side on a long wall line or on the edge of that outer box.
enum HallOutline {
    struct Floor {
        var hall: [SIMD2<Double>] = []
        var lobby: [SIMD2<Double>] = []
        /// The far corner of everything the walls enclose, which the layout has to be large enough to show.
        var extent = SIMD2<Double>.zero
    }

    /// Walls on one line bound the hall when together they cover this share of the plan. Shorter lines are the
    /// partitions of rooms and tenant spaces.
    private static let minimumCover = 0.5
    /// Some plans stand a few booths in the lobby, so the hall need not hold them all.
    private static let minimumBoothShare = 0.85
    private static let lineToleranceM = 0.5
    private static let doorReachM = 1.5
    private static let runAspect = 4.0
    private static let freeGateWallClearanceM = 2.5

    static func floor(of objects: [LayoutObject]) -> Floor {
        let walls = objects.filter { $0.kind == .wall }.map { Box(LayoutGeometry.bounds(of: $0.placement)) }
        let basis = walls.isEmpty ? objects.map { Box(LayoutGeometry.bounds(of: $0.placement)) } : walls
        guard let first = basis.first else { return Floor() }
        let outer = basis.reduce(first) { Box(low: simd_min($0.low, $1.low), high: simd_max($0.high, $1.high)) }
        let booths = objects.filter { $0.kind == .booth }.map(\.placement.center)
        guard !booths.isEmpty else { return Floor(hall: outer.corners, extent: outer.high) }

        let openDoors = objects.filter { $0.kind == .door && $0.doorFlow?.direction != .disabled }
        let gateSides = freeStandingGateSides(doors: openDoors, walls: walls)
        let hallRect = smallestBox(
            holding: booths,
            sidesX: [outer.low.x, outer.high.x]
                + wallLines(walls, along: 1, minLength: outer.size.y * minimumCover) + gateSides.x,
            sidesY: [outer.low.y, outer.high.y]
                + wallLines(walls, along: 0, minLength: outer.size.x * minimumCover) + gateSides.y
        ) ?? outer
        let occupiers = objects
            .filter { $0.kind != .wall && $0.kind != .door }
            .map { Box(LayoutGeometry.bounds(of: $0.placement)) }
            .filter { hallRect.contains($0.middle) }
        let trimmed = trimEmptyMargins(hallRect, walls: walls, occupiers: occupiers)
        let hallPolygon = carvedCornerPolygon(trimmed, walls: walls, occupiers: occupiers)
        return Floor(
            hall: hallPolygon,
            lobby: lobby(beyond: trimmed, within: outer, doors: openDoors),
            extent: outer.high
        )
    }

    /// Doors standing clear of every wall (such as a GATE bar across an open concourse) act as hall boundaries.
    private static func freeStandingGateSides(doors: [LayoutObject], walls: [Box]) -> (x: [Double], y: [Double]) {
        guard !walls.isEmpty else { return ([], []) }
        var sidesX: [Double] = []
        var sidesY: [Double] = []
        for door in doors {
            let center = door.placement.center
            guard walls.allSatisfy({ $0.distance(to: center) > freeGateWallClearanceM }) else { continue }
            let bounds = LayoutGeometry.bounds(of: door.placement)
            if bounds.maxY - bounds.minY > bounds.maxX - bounds.minX {
                sidesX.append(center.x)
            } else {
                sidesY.append(center.y)
            }
        }
        return (sidesX, sidesY)
    }

    /// Where the long wall lines running along one axis sit on the other axis.
    private static func wallLines(_ walls: [Box], along: Int, minLength: Double) -> [Double] {
        let across = 1 - along
        let runs = walls
            .filter { $0.size[along] > $0.size[across] * runAspect }
            .sorted { $0.middle[across] < $1.middle[across] }
        var lines: [[Box]] = []
        for run in runs {
            if let start = lines.last?.first, run.middle[across] - start.middle[across] <= lineToleranceM {
                lines[lines.count - 1].append(run)
            } else {
                lines.append([run])
            }
        }
        return lines.compactMap { line in
            let cover = coveredLength(line.map { ($0.low[along], $0.high[along]) })
            guard cover >= minLength else { return nil }
            return line.map { $0.middle[across] }.reduce(0, +) / Double(line.count)
        }
    }

    /// The length the spans cover together, counting an overlap once.
    private static func coveredLength(_ spans: [(low: Double, high: Double)]) -> Double {
        var covered = 0.0
        var reached = -Double.infinity
        for span in spans.sorted(by: { $0.low < $1.low }) where span.high > reached {
            covered += span.high - max(span.low, reached)
            reached = span.high
        }
        return covered
    }

    private static func smallestBox(holding points: [SIMD2<Double>], sidesX: [Double], sidesY: [Double]) -> Box? {
        func pairs(_ sides: [Double]) -> [(Double, Double)] {
            sides.flatMap { low in sides.filter { $0 > low }.map { (low, $0) } }
        }
        let needed = Int((Double(points.count) * minimumBoothShare).rounded(.up))
        var best: Box?
        for (left, right) in pairs(sidesX) {
            for (top, bottom) in pairs(sidesY) {
                let box = Box(low: SIMD2(left, top), high: SIMD2(right, bottom))
                guard box.area < best?.area ?? .infinity, points.filter(box.contains).count >= needed else { continue }
                best = box
            }
        }
        return best
    }

    /// The strip between the hall and the outer box, on the side of the hall whose open doors are widest in total.
    /// Visitors reach the hall through it, so it has to be floor. A door counts for a side when it stands anywhere in
    /// that strip, because a door drawn on the far face of a thick wall is metres from the hall edge.
    private static func lobby(beyond hall: Box, within outer: Box, doors: [LayoutObject]) -> [SIMD2<Double>] {
        var widest = 0.0
        var lobby: Box?
        for across in [0, 1] {
            let sides = [(hall.low[across], outer.low[across]), (hall.high[across], outer.high[across])]
            for (edge, limit) in sides where abs(edge - limit) > lineToleranceM {
                let strip = (min(edge, limit) - doorReachM)...(max(edge, limit) + doorReachM)
                let width = doors
                    .filter { strip.contains($0.placement.center[across]) }
                    .map { max($0.placement.sizeM.x, $0.placement.sizeM.y) }
                    .reduce(0, +)
                guard width > widest else { continue }
                widest = width
                var box = outer
                box.low[across] = min(edge, limit)
                box.high[across] = max(edge, limit)
                lobby = box
            }
        }
        return lobby?.corners ?? []
    }
}

extension HallOutline {
    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    private static let trimCoverShare = 0.4
    private static let cutoutMinAreaShare = 0.15
    private static let cutoutSpanRange = 0.25...0.75
    private static let cutoutWallCoverShare = 0.45
    private static let cutoutPadM = 1.0

    /// Pulls in any edge whose outer strip holds no floor objects and is bounded by a wall line.
    private static func trimEmptyMargins(_ rect: Box, walls: [Box], occupiers: [Box]) -> Box {
        guard !occupiers.isEmpty else { return rect }
        var trimmed = rect
        let verticalLines = wallLines(walls, along: 1, minLength: rect.size.y * trimCoverShare)
            .filter { $0 > rect.low.x + cutoutPadM && $0 < rect.high.x - cutoutPadM }
        for line in verticalLines.sorted(by: >)
        where !occupiers.contains(where: { $0.low.x < line - lineToleranceM }) && trimmed.high.x - line > cutoutPadM {
            trimmed.low.x = line
            break
        }
        for line in verticalLines.sorted()
        where !occupiers.contains(where: { $0.high.x > line + lineToleranceM }) && line - trimmed.low.x > cutoutPadM {
            trimmed.high.x = line
            break
        }
        let horizontalLines = wallLines(walls, along: 0, minLength: rect.size.x * trimCoverShare)
            .filter { $0 > rect.low.y + cutoutPadM && $0 < rect.high.y - cutoutPadM }
        for line in horizontalLines.sorted(by: >)
        where !occupiers.contains(where: { $0.low.y < line - lineToleranceM }) && trimmed.high.y - line > cutoutPadM {
            trimmed.low.y = line
            break
        }
        for line in horizontalLines.sorted()
        where !occupiers.contains(where: { $0.high.y > line + lineToleranceM }) && line - trimmed.low.y > cutoutPadM {
            trimmed.high.y = line
            break
        }
        return trimmed
    }

    /// Carves the largest wall-backed empty corner from a multi-wing hall into a 6-vertex L polygon.
    private static func carvedCornerPolygon(_ rect: Box, walls: [Box], occupiers: [Box]) -> [SIMD2<Double>] {
        guard !occupiers.isEmpty else { return rect.corners }
        let spanX = (rect.low.x + rect.size.x * cutoutSpanRange.lowerBound)...(
            rect.low.x + rect.size.x * cutoutSpanRange.upperBound
        )
        let spanY = (rect.low.y + rect.size.y * cutoutSpanRange.lowerBound)...(
            rect.low.y + rect.size.y * cutoutSpanRange.upperBound
        )
        let splitsY = wallLines(walls, along: 0, minLength: rect.size.x * 0.2).filter { spanY.contains($0) }
        let wallSplitsX = wallLines(walls, along: 1, minLength: rect.size.y * 0.15).filter { spanX.contains($0) }
        var best: (corner: Corner, cut: Box)?
        for corner in Corner.allCases {
            for splitY in splitsY {
                let candidatesX = wallSplitsX + tightSplitX(
                    for: corner, splitY: splitY, rect: rect, occupiers: occupiers
                ).filter { spanX.contains($0) }
                for splitX in candidatesX {
                    let cut = cornerBox(corner, splitX: splitX, splitY: splitY, rect: rect)
                    guard isValidCutout(cut, in: rect, corner: corner, walls: walls, occupiers: occupiers),
                          cut.area > best?.cut.area ?? 0 else { continue }
                    best = (corner, cut)
                }
            }
        }
        guard let best else { return rect.corners }
        return lPolygon(rect: rect, corner: best.corner, cut: best.cut)
    }

    private static func tightSplitX(for corner: Corner, splitY: Double, rect: Box, occupiers: [Box]) -> [Double] {
        let isTop = corner == .topLeft || corner == .topRight
        let yLow = isTop ? rect.low.y - cutoutPadM : splitY - cutoutPadM
        let yHigh = isTop ? splitY + cutoutPadM : rect.high.y + cutoutPadM
        let inBand = occupiers.filter { $0.high.y >= yLow && $0.low.y <= yHigh }
        guard !inBand.isEmpty else { return [] }
        if corner == .topRight || corner == .bottomRight {
            return inBand.map(\.high.x).max().map { [$0 + cutoutPadM] } ?? []
        }
        return inBand.map(\.low.x).min().map { [$0 - cutoutPadM] } ?? []
    }

    private static func cornerBox(_ corner: Corner, splitX: Double, splitY: Double, rect: Box) -> Box {
        switch corner {
        case .topLeft: Box(low: rect.low, high: SIMD2(splitX, splitY))
        case .topRight: Box(low: SIMD2(splitX, rect.low.y), high: SIMD2(rect.high.x, splitY))
        case .bottomLeft: Box(low: SIMD2(rect.low.x, splitY), high: SIMD2(splitX, rect.high.y))
        case .bottomRight: Box(low: SIMD2(splitX, splitY), high: rect.high)
        }
    }

    private static func isValidCutout(
        _ cut: Box,
        in rect: Box,
        corner: Corner,
        walls: [Box],
        occupiers: [Box]
    ) -> Bool {
        guard cut.area >= rect.area * cutoutMinAreaShare else { return false }
        let padded = Box(low: cut.low - SIMD2(repeating: cutoutPadM), high: cut.high + SIMD2(repeating: cutoutPadM))
        guard !occupiers.contains(where: { padded.intersects($0) }) else { return false }
        let edgeY = (corner == .topLeft || corner == .topRight) ? cut.high.y : cut.low.y
        let edgeX = (corner == .topLeft || corner == .bottomLeft) ? cut.high.x : cut.low.x
        let coverX = wallCoverage(walls, axis: 0, position: edgeY, span: (cut.low.x, cut.high.x)) / cut.size.x
        let coverY = wallCoverage(walls, axis: 1, position: edgeX, span: (cut.low.y, cut.high.y)) / cut.size.y
        return max(coverX, coverY) >= cutoutWallCoverShare
    }

    private static func wallCoverage(
        _ walls: [Box],
        axis: Int,
        position: Double,
        span: (low: Double, high: Double)
    ) -> Double {
        let across = 1 - axis
        let spans: [(Double, Double)] = walls.compactMap { wall in
            guard wall.size[axis] > wall.size[across] * 2,
                  abs(wall.middle[across] - position) <= cutoutPadM else { return nil }
            let low = max(span.low, wall.low[axis])
            let high = min(span.high, wall.high[axis])
            return high > low ? (low, high) : nil
        }
        return coveredLength(spans)
    }

    private static func lPolygon(rect: Box, corner: Corner, cut: Box) -> [SIMD2<Double>] {
        switch corner {
        case .topLeft:
            [
                SIMD2(cut.high.x, rect.low.y), SIMD2(rect.high.x, rect.low.y), rect.high,
                SIMD2(rect.low.x, rect.high.y), SIMD2(rect.low.x, cut.high.y), SIMD2(cut.high.x, cut.high.y)
            ]
        case .topRight:
            [
                rect.low, SIMD2(cut.low.x, rect.low.y), SIMD2(cut.low.x, cut.high.y),
                SIMD2(rect.high.x, cut.high.y), rect.high, SIMD2(rect.low.x, rect.high.y)
            ]
        case .bottomRight:
            [
                rect.low, SIMD2(rect.high.x, rect.low.y), SIMD2(rect.high.x, cut.low.y),
                SIMD2(cut.low.x, cut.low.y), SIMD2(cut.low.x, rect.high.y), SIMD2(rect.low.x, rect.high.y)
            ]
        case .bottomLeft:
            [
                rect.low, SIMD2(rect.high.x, rect.low.y), rect.high,
                SIMD2(cut.high.x, rect.high.y), SIMD2(cut.high.x, cut.low.y), SIMD2(rect.low.x, cut.low.y)
            ]
        }
    }
}

private struct Box {
    var low: SIMD2<Double>
    var high: SIMD2<Double>

    var size: SIMD2<Double> { high - low }
    var middle: SIMD2<Double> { (low + high) / 2 }
    var area: Double { size.x * size.y }
    var corners: [SIMD2<Double>] { [low, SIMD2(high.x, low.y), high, SIMD2(low.x, high.y)] }

    init(low: SIMD2<Double>, high: SIMD2<Double>) {
        self.low = low
        self.high = high
    }

    init(_ bounds: BoundingBox) {
        low = SIMD2(bounds.minX, bounds.minY)
        high = SIMD2(bounds.maxX, bounds.maxY)
    }

    func contains(_ point: SIMD2<Double>) -> Bool {
        point.x >= low.x && point.x <= high.x && point.y >= low.y && point.y <= high.y
    }

    func intersects(_ other: Box) -> Bool {
        low.x < other.high.x && high.x > other.low.x && low.y < other.high.y && high.y > other.low.y
    }

    func distance(to point: SIMD2<Double>) -> Double {
        simd_distance(point, simd_clamp(point, low, high))
    }
}
