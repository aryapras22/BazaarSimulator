import Foundation
import simd
import Testing
@testable import BazaarSimulator

@Suite
struct MockLayoutMapperTests {
    private let sampleLegend = Legend(entries: [
        LegendEntry(name: "Food & Beverage", color: LegendColor(red: 1, green: 0, blue: 0)),
        LegendEntry(name: "Fashion & Beauty", color: LegendColor(red: 0, green: 1, blue: 0))
    ])

    @Test("Annyeong maps to expected counts of every object kind, markers, and zones")
    func annyeongCounts() throws {
        let dto = try MockDataStore.load(BazaarLayoutDTO.self, from: "annyeong-market-layout")

        let layout = MockLayoutMapper.layout(from: dto, legend: sampleLegend)

        #expect(count(.booth, in: layout) == 209)
        #expect(count(.door, in: layout) == 4)
        #expect(count(.closedArea, in: layout) == 5)
        #expect(count(.block, in: layout) == 4)
        #expect(count(.entertainment, in: layout) == 1)
        #expect(count(.wall, in: layout) == 3)
        #expect(count(.table, in: layout) == 26)
        #expect(count(.seating, in: layout) == 0)
        #expect(layout.markers.count == 2)
        #expect(layout.zones.count == 2)
    }

    @Test("Beyond maps to expected counts, with the stage as entertainment and round columns as blocks")
    func beyondCounts() throws {
        let dto = try MockDataStore.load(BazaarLayoutDTO.self, from: "beyond-market-layout")

        let layout = MockLayoutMapper.layout(from: dto, legend: sampleLegend)

        #expect(count(.booth, in: layout) == 154)
        #expect(count(.door, in: layout) == 4)
        #expect(count(.closedArea, in: layout) == 7)
        #expect(count(.block, in: layout) == 34)
        let columns = layout.objects.filter { $0.label == "Column" }
        #expect(columns.count == 23)
        #expect(columns.allSatisfy { $0.placement.shape == .round && $0.catalogID == "column" })
        #expect(count(.wall, in: layout) == 3)
        #expect(count(.table, in: layout) == 136)
        #expect(count(.seating, in: layout) == 1)
        #expect(layout.zones.isEmpty)
        let entertainment = layout.objects.filter { $0.kind == .entertainment }
        #expect(entertainment.map(\.label) == ["Stage", "EXT"])
        #expect(entertainment.allSatisfy { $0.catalogID == ObjectCatalog.entertainmentID && $0.attractiveness == 5 })
    }

    @Test("Plan labels for stages, photobooths, competitions and displays read as entertainment")
    func entertainmentLabels() {
        #expect(ObjectCatalog.namesEntertainment("PHOTO BOX"))
        #expect(ObjectCatalog.namesEntertainment("Stage"))
        #expect(ObjectCatalog.namesEntertainment("Area Lomba"))
        #expect(ObjectCatalog.namesEntertainment("Product Display"))
        #expect(!ObjectCatalog.namesEntertainment("DECOR"))
    }

    @Test("A fixture's shape name maps to its footprint, and an unknown name stays a rectangle")
    func fixtureShapeNameMapsToFootprint() throws {
        let json = """
        {"meta": {"name": "Shapes", "sheet": "Shapes", "world": {"w": 10, "h": 10}},
         "hall": [[0, 0], [10, 0], [10, 10], [0, 10]], "lobby": [], "doors": [], "outerDoors": [],
         "gates": [{"id": "Entrance", "sx": 1, "sy": 1}], "exitPt": {"id": "Exit", "sx": 9, "sy": 9},
         "booths": [], "tables": [], "columns": [], "pilasters": [], "closed": [],
         "fixtures": [
           {"label": "DESK", "kind": "fixture", "x0": 2, "x1": 4, "y0": 2, "y1": 4, "shape": "Hexagon"},
           {"label": "DESK", "kind": "fixture", "x0": 6, "x1": 8, "y0": 2, "y1": 4, "shape": "star"}
         ]}
        """
        let dto = try JSONDecoder().decode(BazaarLayoutDTO.self, from: Data(json.utf8))

        let shapes = MockLayoutMapper.layout(from: dto, legend: sampleLegend).objects
            .filter { $0.label == "DESK" }.map(\.placement.shape)

        #expect(shapes == [.hexagon, .rect])
    }

    @Test("A rect maps to the right center and size")
    func rectMapsToCenterAndSize() {
        let rect = BazaarRectDTO(minX: 10.0, maxX: 16.0, minY: 20.0, maxY: 24.0)

        let placement = MockLayoutMapper.placement(from: rect)

        #expect(placement.center == SIMD2<Double>(13.0, 22.0))
        #expect(placement.sizeM == SIMD2<Double>(6.0, 4.0))
    }

    @Test("An outer door keeps its along-wall length as width and maps direction from nearest marker")
    func outerDoorKeepsAlongWallWidth() throws {
        let dto = try TestFixtureLoader.load(BazaarLayoutDTO.self, from: "small-layout")

        let layout = MockLayoutMapper.layout(from: dto, legend: sampleLegend)
        let outerDoors = layout.objects.filter {
            $0.kind == .door && $0.doorFlow?.connection == .lobbyToOutside
        }

        #expect(outerDoors.count == 2)
        let first = try #require(outerDoors.first { $0.label == "Outer Door 1" })
        let second = try #require(outerDoors.first { $0.label == "Outer Door 2" })

        #expect(abs(first.placement.sizeM.x - 2.0) < 1e-6)
        #expect(first.placement.rotationDegrees == 90)
        #expect(first.doorFlow?.direction == .entrance)
        #expect(second.doorFlow?.direction == .exit)
    }

    @Test("An upright wall and its doors turn a quarter so their length runs along x, and an exit role maps to exit")
    func uprightWallAndDoorsTurnAQuarter() throws {
        let dto = try MockDataStore.load(BazaarLayoutDTO.self, from: "more-market-i-layout")

        let layout = MockLayoutMapper.layout(from: dto, legend: sampleLegend)
        let wall = try #require(layout.objects.first { $0.kind == .wall && $0.label == "Lobby wall" })
        let exitDoor = try #require(layout.objects.first { $0.kind == .door && $0.label == "Door B" })

        #expect(abs(wall.placement.sizeM.x - 31.71) < 1e-6)
        #expect(wall.placement.rotationDegrees == 90)
        #expect(abs(exitDoor.placement.sizeM.x - 3.0) < 1e-6)
        #expect(exitDoor.placement.rotationDegrees == 90)
        #expect(exitDoor.doorFlow?.direction == .exit)
    }

    private func count(_ kind: LayoutObjectKind, in layout: Layout) -> Int {
        layout.objects.filter { $0.kind == kind }.count
    }
}
