import Foundation
import Testing
@testable import BazaarSimulator

@MainActor
@Suite("SavedRunLayoutSwitchTests")
struct SavedRunLayoutSwitchTests {
    private let catalog = PresetCatalog(
        visitorTypes: TestLayouts.visitorTypes,
        bazaarTypes: [BazaarTypePreset(id: "test", name: "Test", mix: ["a": 50, "b": 50])],
        defaultTotalVisitors: 150
    )

    private var threeLayouts: [Layout] {
        [TestLayouts.hall(booths: 3), TestLayouts.hall(booths: 6), TestLayouts.hall(booths: 9)]
    }

    private func rankedService(for layouts: [Layout]) -> GatedAnalysisService {
        GatedAnalysisService { layout, params in
            let rank = layouts.firstIndex { $0.id == layout.id } ?? layouts.count
            let count = max(params.eventHours.endMinute - params.eventHours.startMinute, 1)
            let density = 0.2 + Float(rank) * 0.4
            let people = 2 + rank * 4
            let spot = SpotMeasurement(
                number: 1,
                name: "Near B1",
                position: SIMD2(4, 5),
                densitySamples: Array(repeating: density, count: count),
                peopleSamples: Array(repeating: people, count: count)
            )
            var measured = LayoutAnalysis(
                layoutID: layout.id,
                eventStartMinute: params.eventHours.startMinute,
                sampleIntervalSeconds: 60,
                spots: [spot],
                flowPerMinute: Array(repeating: Double(people), count: count),
                simulatedPeople: people * 10,
                totalPeople: params.totalVisitors
            )
            measured.plan = PlanFrame(origin: .zero, size: layout.sizeM)
            return measured
        }
    }

    private struct PersistedRunFixture {
        let store: FileSavedAnalysisStore
        let session: ProjectSession
        let projectID: UUID
        let layouts: [Layout]
        let savedID: SavedAnalysis.ID
    }

    private func makePersistedThreeLayoutRun() async throws -> PersistedRunFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("saved-run-layouts-\(UUID().uuidString)")
        let store = FileSavedAnalysisStore(root: root)
        let session = ProjectSession(store: store)
        let project = session.createProject(named: "P")
        let layouts = threeLayouts
        session.setDraft(ProjectDraft(name: "P", layouts: layouts), for: project.id)
        session.setEventParameters(TestLayouts.parameters, for: project.id)
        let live = DashboardViewModel(
            projectID: project.id,
            session: session,
            analysisService: rankedService(for: layouts),
            catalog: catalog
        )
        await live.runSimulation()
        let saved = try #require(session.savedAnalyses(for: project.id).first)
        return PersistedRunFixture(
            store: store, session: session, projectID: project.id, layouts: layouts, savedID: saved.id
        )
    }

    @Test("Switching a reloaded saved run to the third layout shows it at once without calling the service")
    func savedRunSwitchToThirdLayoutAfterReloadNeedsNoServiceCall() async throws {
        let fixture = try await makePersistedThreeLayoutRun()
        defer { try? FileManager.default.removeItem(at: fixture.store.rootForTesting) }

        let reloaded = ProjectSession(store: fixture.store)
        let spy = GatedAnalysisService()
        let record = DashboardViewModel(
            projectID: fixture.projectID,
            source: .saved(fixture.savedID),
            session: reloaded,
            analysisService: spy,
            catalog: catalog
        )

        record.choose(fixture.layouts[2].id, for: .two)

        #expect(record.floorPlan(for: .one)?.id == fixture.layouts[0].id)
        #expect(record.floorPlan(for: .two)?.id == fixture.layouts[2].id)
        #expect(record.simulationResult?.layouts[.two]?.id == fixture.layouts[2].id)
        #expect(record.phase == .ready)
        #expect(!record.isRunning)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(spy.calls.isEmpty)
    }

    @Test("Editing the third layout after a run keeps the saved copy on the card and in the simulation player")
    func editedThirdLayoutUsesSavedCopyOnCardAndInPlayer() async throws {
        let fixture = try await makePersistedThreeLayoutRun()
        defer { try? FileManager.default.removeItem(at: fixture.store.rootForTesting) }
        let savedThird = fixture.layouts[2]
        var editedThird = savedThird
        editedThird.name = "Edited Third"
        editedThird.sizeM.x += 4
        editedThird.objects.append(LayoutObject(
            kind: .booth,
            label: "B10",
            placement: Placement(center: SIMD2(25, 2.5), sizeM: SIMD2(3, 2)),
            openSides: [.bottom]
        ))
        fixture.session.updateLayout(editedThird, in: fixture.projectID)

        let reloaded = ProjectSession(store: fixture.store)
        let spy = GatedAnalysisService()
        let record = DashboardViewModel(
            projectID: fixture.projectID,
            source: .saved(fixture.savedID),
            session: reloaded,
            analysisService: spy,
            catalog: catalog
        )

        record.choose(savedThird.id, for: .two)

        #expect(record.floorPlan(for: .two) == savedThird)
        #expect(record.simulationResult?.layouts[.two] == savedThird)
        #expect(record.phase == .ready)
        #expect(!record.isRunning)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(spy.calls.isEmpty)

        let playerService = GatedAnalysisService()
        let player = SimulationPlayerViewModel(
            projectID: fixture.projectID,
            layoutID: .two,
            analysisID: fixture.savedID,
            layoutIDs: [fixture.layouts[0].id, savedThird.id],
            session: reloaded,
            analysisService: playerService,
            catalog: catalog
        )
        await player.load()

        let requestedThird = playerService.calls.flatMap(\.layouts).filter { $0.id == savedThird.id }
        #expect(!requestedThird.isEmpty)
        #expect(requestedThird.allSatisfy { $0 == savedThird })
        #expect(player.layout == savedThird)
    }

    @Test("A live run on the same pair after adding a third layout updates the stored run without making a new one")
    func liveRunAfterAddingThirdLayoutUpdatesStoredRunOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("saved-run-added-layout-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileSavedAnalysisStore(root: root)
        let session = ProjectSession(store: store)
        let project = session.createProject(named: "P")
        let first = TestLayouts.hall(booths: 3)
        let second = TestLayouts.hall(booths: 6)
        let third = TestLayouts.hall(booths: 9)
        let allLayouts = [first, second, third]
        let parameters = TestLayouts.parameters
        session.setDraft(ProjectDraft(name: "P", layouts: [first, second]), for: project.id)
        session.setEventParameters(parameters, for: project.id)

        let liveService = rankedService(for: allLayouts)
        let initialLive = DashboardViewModel(
            projectID: project.id, session: session, analysisService: liveService, catalog: catalog
        )
        await initialLive.runSimulation()
        let initialSaved = try #require(session.savedAnalyses(for: project.id).first)
        #expect(session.savedAnalyses(for: project.id).count == 1)

        session.setDraft(ProjectDraft(name: "P", layouts: allLayouts), for: project.id)
        let secondLive = DashboardViewModel(
            projectID: project.id, session: session, analysisService: liveService, catalog: catalog
        )
        await secondLive.runSimulation()
        #expect(session.savedAnalyses(for: project.id).map(\.id) == [initialSaved.id])

        let reloaded = ProjectSession(store: FileSavedAnalysisStore(root: root))
        #expect(reloaded.savedAnalyses(for: project.id).map(\.id) == [initialSaved.id])
        let spy = GatedAnalysisService()
        let record = DashboardViewModel(
            projectID: project.id,
            source: .saved(initialSaved.id),
            session: reloaded,
            analysisService: spy,
            catalog: catalog
        )

        record.choose(third.id, for: .two)

        #expect(record.floorPlan(for: .two)?.id == third.id)
        #expect(record.simulationResult?.layouts[.two]?.id == third.id)
        #expect(record.phase == .ready)
        #expect(!record.isRunning)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(spy.calls.isEmpty)
    }
}
