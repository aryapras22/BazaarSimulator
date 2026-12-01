import Foundation
import simd

struct SceneMaterialKey: Hashable, Sendable {
    let role: MaterialRole
    let tint: LegendColor?
}

struct SceneGeometry: Sendable {
    var version: Int = 0
    var meshes: [SceneMaterialKey: TriangleMesh]
}

nonisolated enum SceneGeometryBuilder {
    static func build(
        layout: Layout,
        legend: Legend
    ) -> SceneGeometry {
        var meshes: [SceneMaterialKey: TriangleMesh] = [:]
        appendFloors(from: layout, into: &meshes)
        appendPerimeterWalls(from: layout, into: &meshes)
        appendObjects(from: layout, legend: legend, into: &meshes)
        return SceneGeometry(meshes: meshes)
    }

    private static func appendFloors(
        from layout: Layout,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        var floorMesh = TriangleMesh()
        floorMesh.appendFloorPolygon(layout.hall, heightY: 0.0)
        if !layout.lobby.isEmpty {
            floorMesh.appendFloorPolygon(layout.lobby, heightY: 0.0)
        }
        appendMesh(key: SceneMaterialKey(role: .floor, tint: nil), mesh: floorMesh, into: &meshes)
    }

    private static func appendPerimeterWalls(
        from layout: Layout,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        appendWallSpans(PerimeterWalls.spans(for: layout), into: &meshes)
    }

    private static func appendWallObject(
        _ object: LayoutObject,
        layout: Layout,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        appendWallSpans(PerimeterWalls.spans(forWallObject: object, in: layout), into: &meshes)
    }

    private static func appendWallSpans(
        _ spans: [WallSpan],
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        var wallMesh = TriangleMesh()
        for span in spans {
            let spanVec = span.end - span.start
            let spanLen = length(spanVec)
            guard spanLen > 1e-4 else { continue }
            let mid = (span.start + span.end) / 2.0
            let spanH = span.top - span.bottom
            let centerY = span.bottom + spanH / 2.0
            let yaw = atan2(spanVec.y, spanVec.x)
            wallMesh.appendBox(
                center: SIMD3<Double>(mid.x, centerY, mid.y),
                size: SIMD3<Double>(spanLen, spanH, span.thickness),
                yaw: yaw
            )
        }
        appendMesh(key: SceneMaterialKey(role: .wall, tint: nil), mesh: wallMesh, into: &meshes)
    }

    private static func appendObjects(
        from layout: Layout,
        legend: Legend,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        for object in layout.objects {
            if object.kind == .booth {
                appendBooth(object, legend: legend, into: &meshes)
            } else if object.kind == .door {
                appendDoor(object, into: &meshes)
            } else if object.kind == .wall, object.catalogID == nil || object.catalogID == "wall" {
                appendWallObject(object, layout: layout, into: &meshes)
            } else {
                appendGeneric(object, into: &meshes)
            }
        }
    }

    private static func appendBooth(
        _ object: LayoutObject,
        legend: Legend,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        let primitives = BoothShape.primitives(
            size: object.placement.sizeM,
            openSides: object.openSides
        )
        let worldOffset = SIMD3<Double>(object.placement.center.x, 0, object.placement.center.y)
        let rotation = object.placement.rotationRadians
        let categoryColor = object.categoryID.flatMap { catID in
            legend.entries.first { $0.id == catID }?.color
        }

        for prim in primitives {
            let worldPrim = prim.rotated(by: rotation).translated(by: worldOffset)
            let key: SceneMaterialKey
            if prim.role == MaterialRole.fascia || prim.role == MaterialRole.counter {
                key = SceneMaterialKey(role: prim.role, tint: categoryColor)
            } else {
                key = SceneMaterialKey(role: prim.role, tint: nil)
            }
            appendPrimitive(worldPrim, key: key, into: &meshes)
        }
    }

    private static func appendDoor(
        _ object: LayoutObject,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        let worldOffset = SIMD3<Double>(object.placement.center.x, 0, object.placement.center.y)
        let rotation = object.placement.rotationRadians
        let catalogID = object.catalogID ?? "door"
        let height = object.heightM ?? 2.1
        let primitives = ObjectShapes.shape(for: catalogID, size: object.placement.sizeM, height: height)
        for prim in primitives {
            let worldPrim = prim.rotated(by: rotation).translated(by: worldOffset)
            appendPrimitive(worldPrim, key: SceneMaterialKey(role: prim.role, tint: nil), into: &meshes)
        }
    }

    private static func appendGeneric(
        _ object: LayoutObject,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        let worldOffset = SIMD3<Double>(object.placement.center.x, 0, object.placement.center.y)
        let rotation = object.placement.rotationRadians
        let primitives = primitivesForObject(object)
        for prim in primitives {
            let worldPrim = prim.rotated(by: rotation).translated(by: worldOffset)
            appendPrimitive(worldPrim, key: SceneMaterialKey(role: prim.role, tint: nil), into: &meshes)
        }
    }
}

extension SceneGeometryBuilder {
    private static func appendMesh(
        key: SceneMaterialKey,
        mesh: TriangleMesh,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        if meshes[key] != nil {
            meshes[key]?.append(mesh)
        } else {
            meshes[key] = mesh
        }
    }

    private static func appendPrimitive(
        _ primitive: ShapePrimitive,
        key: SceneMaterialKey,
        into meshes: inout [SceneMaterialKey: TriangleMesh]
    ) {
        var mesh = meshes[key] ?? TriangleMesh()
        switch primitive {
        case let .box(center, size, yaw, _):
            mesh.appendBox(center: center, size: size, yaw: yaw)
        case let .cylinder(center, radii, height, yaw, segments, _):
            mesh.appendCylinder(center: center, radii: radii, height: height, yaw: yaw, segments: segments)
        }
        meshes[key] = mesh
    }

    private static func primitivesForObject(_ object: LayoutObject) -> [ShapePrimitive] {
        if let pointCount = object.placement.shape.ovalPointCount {
            return ovalPrimitives(object, pointCount: pointCount)
        }
        let catalogItem = object.catalogID.flatMap(ObjectCatalog.item)
            ?? ObjectCatalog.defaultItemID(for: object.kind).flatMap(ObjectCatalog.item)

        if let catalogItem {
            let height = object.heightM ?? catalogItem.heightM
            return catalogItem.shape(size: object.placement.sizeM, height: height)
        }
        return kindDefaultPrimitives(object)
    }

    private static func ovalPrimitives(_ object: LayoutObject, pointCount: Int) -> [ShapePrimitive] {
        let catalogItem = object.catalogID.flatMap(ObjectCatalog.item)
        let height = object.heightM ?? catalogItem?.heightM ?? (object.kind == .closedArea ? 0.05 : 0.8)
        let role: MaterialRole = object.isColumn ? .pillar : .slab
        return [.cylinder(
            center: SIMD3(0, height / 2.0, 0), radii: object.placement.sizeM / 2.0,
            height: height, yaw: 0, segments: pointCount, role: role
        )]
    }

    private static func kindDefaultPrimitives(_ object: LayoutObject) -> [ShapePrimitive] {
        let size = object.placement.sizeM
        switch object.kind {
        case .wall:
            let wallH = object.heightM ?? 3.0
            return [.box(center: SIMD3(0, wallH / 2.0, 0), size: SIMD3(size.x, wallH, size.y), yaw: 0, role: .wall)]
        case .block:
            let blockH = object.heightM ?? 0.8
            return [.box(center: SIMD3(0, blockH / 2.0, 0), size: SIMD3(size.x, blockH, size.y), yaw: 0, role: .slab)]
        case .closedArea:
            let slabH = object.heightM ?? 0.05
            return [.box(center: SIMD3(0, slabH / 2.0, 0), size: SIMD3(size.x, slabH, size.y), yaw: 0, role: .slab)]
        default:
            let defH = object.heightM ?? 1.0
            return [.box(center: SIMD3(0, defH / 2.0, 0), size: SIMD3(size.x, defH, size.y), yaw: 0, role: .counter)]
        }
    }
}
