import Foundation
import simd

enum ExtractedLayoutMapper {
    private static let hallClasses: Set<String> = ["blocked", "entrance", "exit"]

    static let marginM = 1.0
    static let minWallThicknessM = 0.2
    static let minBoothSideM = 0.8
    private static let floorBoothMarginM = 0.5
    private static let floorBoothMinShare = 0.8
    /// The extractor reads no scale. Booths measure 2 to 3 m on the sample plans, so the median booth is taken as 2.5 m
    /// until the user calibrates.
    static let assumedBoothSideM = 2.5

    /// Legend classes that describe the hall, not a booth category. They stay out of the project legend.
    static func isHallClass(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return hallClasses.contains(lowered) || lowered.contains("stage")
    }

    static func assumedPixelsPerMetre(for plan: DetectedPlan) -> Double? {
        let sides = plan.items
            .filter(\.isBooth)
            .map { ($0.box[2] + $0.box[3]) / 2 }
            .sorted()
        guard !sides.isEmpty else { return nil }
        return sides[sides.count / 2] / assumedBoothSideM
    }

    static func layout(
        from plan: DetectedPlan,
        legend: Legend,
        pixelsPerMetre: Double,
        id: UUID = UUID(),
        name: String,
        scaleBasis: String = "booth size"
    ) -> Layout {
        let origin = SIMD2<Double>(
            plan.items.map { $0.box[0] }.min() ?? 0,
            plan.items.map { $0.box[1] }.min() ?? 0
        )
        func metres(_ pxX: Double, _ pxY: Double) -> SIMD2<Double> {
            SIMD2<Double>((pxX - origin.x) / pixelsPerMetre + marginM, (pxY - origin.y) / pixelsPerMetre + marginM)
        }

        let zeroPrefixes = zeroPaddedBoothPrefixes(in: plan.items)
        var unlabeled = 0
        var unlabeledBoothIDs: Set<UUID> = []
        var objects: [LayoutObject] = []
        var markers: [LayoutMarker] = []
        for item in plan.items where item.cls != "door" {
            let frame = rect(of: item, metres: metres, pixelsPerMetre: pixelsPerMetre)
            if let symbolClass = item.symbolClass,
               case .marker(let kind, let label) = SymbolClassMapping.outcome(for: symbolClass) {
                markers.append(LayoutMarker(kind: kind, label: label, position: frame.center))
                continue
            }
            if let object = object(for: item, legend: legend, placement: frame, unlabeled: &unlabeled) {
                if object.kind == .booth, item.validBoothID == nil {
                    unlabeledBoothIDs.insert(object.id)
                }
                objects.append(normalizedBoothLabel(object, zeroPaddedPrefixes: zeroPrefixes))
            }
        }

        let swingFrames = swingDoorsNotOnOpenings(in: plan.items).map {
            rect(of: $0, metres: metres, pixelsPerMetre: pixelsPerMetre)
        }
        let readWalls = objects.filter { $0.kind == .wall }.map(\.placement)
        objects += joinedDoorRows(swingFrames, walls: readWalls).map(swingDoor(from:))
        objects = WallConnections.apply(to: WallCleanup.apply(to: objects))
        objects += gateDoors(in: plan.items) { rect(of: $0, metres: metres, pixelsPerMetre: pixelsPerMetre) }
        objects += furniture(from: plan.items) { rect(of: $0, metres: metres, pixelsPerMetre: pixelsPerMetre) }
        objects = closingSideDoors(TableSpacing.apply(to: objects))
        let floor = HallOutline.floor(of: objects)
        objects = dropExteriorBooths(in: objects, floor: floor, unlabeledBoothIDs: unlabeledBoothIDs)
        return buildLayout(
            id: id,
            floor: floor,
            objects: objects,
            markers: markers,
            source: LayoutSource(
                name: name,
                note: "Read from the PDF. Scale taken from \(scaleBasis) "
                    + "(\(DimensionInput.text(for: pixelsPerMetre)) px/m)."
            )
        )
    }

    /// The legend entry with the item's colour, else the one with its name.
    private static func category(for item: DetectedItem, in legend: Legend) -> LegendEntry? {
        guard item.legendRgb.count == 3 else {
            return legend.entries.first { $0.name.caseInsensitiveCompare(item.cls) == .orderedSame }
        }
        let target = item.legendRgb.map { Double($0) / 255 }
        return legend.entries.min { distance($0.color, target) < distance($1.color, target) }
    }

    private static func distance(_ color: LegendColor, _ target: [Double]) -> Double {
        let diff = SIMD3(color.red - target[0], color.green - target[1], color.blue - target[2])
        return simd_length_squared(diff)
    }

    private static func wallThickness(for item: DetectedItem, pixelsPerMetre: Double) -> Double {
        if let symbolClass = item.symbolClass, let thickness = SymbolClassMapping.wallThicknessM(for: symbolClass) {
            return thickness
        }
        return max((item.widthPx ?? 0) / pixelsPerMetre, minWallThicknessM)
    }

    private static func rect(
        of item: DetectedItem,
        metres: (Double, Double) -> SIMD2<Double>,
        pixelsPerMetre: Double
    ) -> Placement {
        let isWall = item.cls == "wall" || item.symbolClass?.hasPrefix("wall.") == true
        if isWall, let segment = item.segment, segment.count == 4 {
            let start = metres(segment[0], segment[1])
            let end = metres(segment[2], segment[3])
            let thickness = wallThickness(for: item, pixelsPerMetre: pixelsPerMetre)
            return Placement(
                center: (start + end) / 2,
                sizeM: SIMD2<Double>(simd_length(end - start), thickness),
                rotationRadians: atan2(end.y - start.y, end.x - start.x)
            )
        }
        let topLeft = metres(item.box[0], item.box[1])
        let size = SIMD2<Double>(item.box[2], item.box[3]) / pixelsPerMetre
        let center = topLeft + size / 2
        if isWall && size.y > size.x {
            return Placement(center: center, sizeM: SIMD2(size.y, size.x), rotationRadians: .pi / 2)
        }
        return Placement(center: center, sizeM: size)
    }

    private static func object(
        for item: DetectedItem,
        legend: Legend,
        placement: Placement,
        unlabeled: inout Int
    ) -> LayoutObject? {
        if let symbolClass = item.symbolClass, let outcome = SymbolClassMapping.outcome(for: symbolClass) {
            switch outcome {
            case .wall:
                return LayoutObject(kind: .wall, label: "Wall", placement: placement, reviewState: .detected)
            case .block(let label):
                return LayoutObject(kind: .block, label: label, placement: placement, reviewState: .detected)
            case .dropped, .marker:
                return nil
            case .door:
                break
            }
        }

        return classObject(for: item, legend: legend, placement: placement, unlabeled: &unlabeled)
    }

    private static func classObject(
        for item: DetectedItem,
        legend: Legend,
        placement: Placement,
        unlabeled: inout Int
    ) -> LayoutObject? {
        switch item.cls.lowercased() {
        case "wall":
            return LayoutObject(kind: .wall, label: "Wall", placement: placement, reviewState: .detected)
        case "opening":
            return LayoutObject(
                kind: .door,
                label: "Door",
                placement: placement,
                doorFlow: DoorFlow(direction: .both),
                reviewState: .detected
            )
        case "blocked":
            return LayoutObject(kind: .closedArea, label: "Blocked", placement: placement, reviewState: .detected)
        case "door", "gate", "object", "pillar", "entrance", "exit":
            return nil
        default:
            return legendObject(for: item, legend: legend, placement: placement, unlabeled: &unlabeled)
        }
    }

    private static func legendObject(
        for item: DetectedItem,
        legend: Legend,
        placement: Placement,
        unlabeled: inout Int
    ) -> LayoutObject? {
        if isHallClass(item.cls) {
            return ObjectCatalog.detectedEntertainment(label: "Stage", placement: placement)
        }
        if ObjectCatalog.namesEntertainment(item.cls) {
            return ObjectCatalog.detectedEntertainment(label: item.cls, placement: placement)
        }
        guard item.isBooth else {
            return LayoutObject(
                kind: .block,
                label: item.cls,
                placement: placement,
                categoryID: category(for: item, in: legend)?.id,
                reviewState: .detected
            )
        }
        guard min(placement.sizeM.x, placement.sizeM.y) >= minBoothSideM else { return nil }
        let label: String
        if let validID = item.validBoothID {
            label = validID
        } else {
            unlabeled += 1
            label = "U\(unlabeled)"
        }
        let matched = category(for: item, in: legend)
        return LayoutObject(
            kind: .booth,
            label: label,
            placement: placement,
            categoryID: matched?.id,
            boothType: matched?.type,
            reviewState: .detected
        )
    }
}

extension ExtractedLayoutMapper {
    /// Collects single-letter prefixes whose IDs use a leading `0` (such as `N01`), so `NO4` is fixed to `N04`.
    private static func zeroPaddedBoothPrefixes(in items: [DetectedItem]) -> Set<Character> {
        var prefixes: Set<Character> = []
        for item in items {
            guard let id = item.validBoothID,
                  let match = id.wholeMatch(of: #/([A-Z])0[0-9]+[A-Z]?/#),
                  let first = match.1.first else { continue }
            prefixes.insert(first)
        }
        return prefixes
    }

    private static func normalizedBoothLabel(
        _ object: LayoutObject,
        zeroPaddedPrefixes: Set<Character>
    ) -> LayoutObject {
        guard object.kind == .booth,
              let match = object.label.wholeMatch(of: #/([A-Z])O([0-9]+[A-Z]?)/#),
              let first = match.1.first,
              zeroPaddedPrefixes.contains(first) else { return object }
        var normalized = object
        normalized.label = "\(first)0\(match.2)"
        return normalized
    }

    /// Drops unlabeled booth artifacts detected outside walled hall/lobby boundaries when most booths sit inside.
    private static func dropExteriorBooths(
        in objects: [LayoutObject],
        floor: HallOutline.Floor,
        unlabeledBoothIDs: Set<UUID>
    ) -> [LayoutObject] {
        guard objects.contains(where: { $0.kind == .wall }), !floor.hall.isEmpty else { return objects }
        let booths = objects.filter { $0.kind == .booth }
        guard !booths.isEmpty else { return objects }
        func isOnFloor(_ point: SIMD2<Double>) -> Bool {
            isPointOnFloor(point, polygon: floor.hall) || isPointOnFloor(point, polygon: floor.lobby)
        }
        let onFloorCount = booths.count { isOnFloor($0.placement.center) }
        guard Double(onFloorCount) / Double(booths.count) >= floorBoothMinShare else { return objects }
        return objects.filter { object in
            guard object.kind == .booth, unlabeledBoothIDs.contains(object.id) else { return true }
            return isOnFloor(object.placement.center)
        }
    }

    private static func isPointOnFloor(_ point: SIMD2<Double>, polygon: [SIMD2<Double>]) -> Bool {
        guard polygon.count >= 3 else { return false }
        if LayoutGeometry.polygonContains(polygon, point: point) { return true }
        return distanceToPolygon(point, polygon: polygon) <= floorBoothMarginM
    }

    private static func distanceToPolygon(_ point: SIMD2<Double>, polygon: [SIMD2<Double>]) -> Double {
        var best = Double.infinity
        for index in polygon.indices {
            let start = polygon[index]
            let end = polygon[(index + 1) % polygon.count]
            let edge = end - start
            let lengthSquared = simd_length_squared(edge)
            let projection = lengthSquared > 1e-12
                ? min(max(simd_dot(point - start, edge) / lengthSquared, 0), 1) : 0
            best = min(best, simd_distance(point, start + edge * projection))
        }
        return best
    }

    private static func buildLayout(
        id: UUID,
        floor: HallOutline.Floor,
        objects: [LayoutObject],
        markers: [LayoutMarker],
        source: LayoutSource
    ) -> Layout {
        var layout = Layout(
            id: id,
            name: source.name,
            sizeM: floor.extent + SIMD2<Double>(repeating: marginM),
            hall: floor.hall,
            lobby: floor.lobby,
            objects: objects,
            markers: markers,
            source: source
        )
        for index in layout.objects.indices where layout.objects[index].kind.hasOpenSides {
            layout.objects[index].openSides = OpenSideInference.defaultSide(for: layout.objects[index], in: layout)
        }
        return layout
    }
}
