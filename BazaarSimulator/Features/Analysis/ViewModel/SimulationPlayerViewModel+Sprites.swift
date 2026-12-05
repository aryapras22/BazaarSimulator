import Foundation

extension SimulationPlayerViewModel {
    /// Converts interpolated `DrawnVisitor`s into world-metre `SimulatedVisitor`s for `Simulation2DSpriteView`.
    func spriteVisitors(at playback: Double) -> [SimulatedVisitor] {
        let plan = plan
        let states: [VisitorState] = [.walking, .seated, .queueing, .browsing]
        return visitors(at: playback).map { drawn in
            SimulatedVisitor(
                id: drawn.id,
                position: SIMD2(
                    plan.origin.x + Double(drawn.point.x) * plan.size.x,
                    plan.origin.y + Double(drawn.point.y) * plan.size.y
                ),
                state: states[max(0, drawn.typeIndex) % states.count],
                peopleCount: UInt8(clamping: max(1, drawn.people))
            )
        }
    }

    /// Computes 1m x 1m Gaussian KDE density cells for the 2D SpriteKit view with heightened sensitivity
    /// so crowded spots clearly reach orange and red.
    func spriteDensityCells(at playback: Double) -> [DensityCell] {
        guard let layout else { return [] }
        let cols = max(1, Int(ceil(layout.sizeM.x)))
        let rows = max(1, Int(ceil(layout.sizeM.y)))
        var grid = [Double](repeating: 0, count: cols * rows)
        let sensitivity = CrowdParameters.replayHeatmapSensitivity
        let twoSigmaSq = 2.0 * 1.05 * 1.05

        var kernel: [(dx: Int, dy: Int, weight: Double)] = []
        for dy in -2...2 {
            for dx in -2...2 {
                kernel.append((dx, dy, exp(-Double(dx * dx + dy * dy) / twoSigmaSq)))
            }
        }
        let kernelSum = kernel.reduce(0.0) { $0 + $1.weight }

        for visitor in spriteVisitors(at: playback) {
            let col = min(max(Int(floor(visitor.position.x)), 0), cols - 1)
            let row = min(max(Int(floor(visitor.position.y)), 0), rows - 1)
            let people = Double(visitor.peopleCount) * sensitivity
            for item in kernel {
                let nCol = col + item.dx
                let nRow = row + item.dy
                guard nCol >= 0, nRow >= 0, nCol < cols, nRow < rows else { continue }
                grid[nRow * cols + nCol] += people * (item.weight / kernelSum)
            }
        }

        var cells: [DensityCell] = []
        for key in grid.indices where grid[key] >= CrowdParameters.heatmapMinActiveDensity {
            let center = SIMD2(Double(key % cols) + 0.5, Double(key / cols) + 0.5)
            cells.append(DensityCell(id: key, center: center, peoplePerSquareMetre: grid[key]))
        }
        return cells
    }

    /// Converts cumulative footfall tiles or congestion spots into `DensityCell`s for the 2D SpriteKit overlay.
    func spriteOverlayCells(at playback: Double) -> [DensityCell] {
        switch mode {
        case .density:
            return spriteDensityCells(at: playback)
        case .footfall:
            guard let replay else { return [] }
            let normalized = Self.normalizedFootfall(for: footfall(at: playback))
            let tileM = replay.footfallTileM
            let cols = max(replay.footfallColumns, 1)
            let origin = plan.origin
            var cells: [DensityCell] = []
            for index in normalized.indices where normalized[index] > 0 {
                let col = index % cols
                let row = index / cols
                let center = SIMD2(
                    origin.x + (Double(col) + 0.5) * tileM,
                    origin.y + (Double(row) + 0.5) * tileM
                )
                cells.append(DensityCell(id: index, center: center, peoplePerSquareMetre: normalized[index]))
            }
            return cells
        case .congestion:
            guard let spots = outcome?.spots else { return [] }
            let plan = plan
            return spots.compactMap { spot in
                guard isCongestedSpot(spot, at: playback) else { return nil }
                let density = max(0.35, spotDensity(for: spot, at: playback))
                let center = SIMD2(
                    plan.origin.x + Double(spot.location.x) * plan.size.x,
                    plan.origin.y + Double(spot.location.y) * plan.size.y
                )
                return DensityCell(id: spot.number, center: center, peoplePerSquareMetre: density)
            }
        }
    }
}
