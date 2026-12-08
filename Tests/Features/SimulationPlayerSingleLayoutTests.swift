import Foundation
import simd
import Testing
@testable import BazaarSimulator

@MainActor
private final class SingleLayoutSpyAnalysisService: AnalysisServiceProtocol {
    struct Call {
        let layouts: [Layout]
        let parameters: EventParameters
        let focus: TimeRange
    }

    private(set) var calls: [Call] = []

    func analyses(
        for layouts: [Layout],
        parameters: EventParameters,
        visitorTypes: [VisitorType],
        focus: TimeRange,
        legend: Legend,
        onLiveFrame: (@Sendable (UUID, [MeasuredVisitor], Double) -> Void)? = nil
    ) async -> [LayoutAnalysis] {
        calls.append(Call(layouts: layouts, parameters: parameters, focus: focus))
        return layouts.map { Self.stubAnalysis(for: $0, parameters: parameters, focus: focus) }
    }

    static func stubAnalysis(
        for layout: Layout,
        parameters: EventParameters,
        focus: TimeRange
    ) -> LayoutAnalysis {
        let replay = SimulationReplay(
            startMinute: focus.startMinute,
            frameIntervalSeconds: 10,
            frames: [
                SimulationReplay.Frame(
                    visitors: [ReplayVisitor(id: 1, position: SIMD2(4, 5), typeIndex: 0, people: 2)],
                    footfall: [1]
                ),
                SimulationReplay.Frame(
                    visitors: [ReplayVisitor(id: 1, position: SIMD2(5, 5), typeIndex: 0, people: 2)],
                    footfall: [2]
                )
            ],
            walkable: WalkableMask(origin: .zero, cellSizeM: 0.5, columns: 1, rows: 1, cells: [true]),
            footfallColumns: 1,
            footfallRows: 1,
            footfallTileM: 1.0
        )
        let spot = SpotMeasurement(
            number: 1,
            name: "Near B1",
            position: SIMD2(4, 5),
            densitySamples: [0.2, 0.5],
            peopleSamples: [2, 5]
        )
        return LayoutAnalysis(
            layoutID: layout.id,
            eventStartMinute: parameters.eventHours.startMinute,
            sampleIntervalSeconds: 60,
            spots: [spot],
            flowPerMinute: [2, 3],
            simulatedPeople: 10,
            totalPeople: parameters.totalVisitors,
            plan: PlanFrame(origin: .zero, size: layout.sizeM),
            replay: replay
        )
    }
}

@MainActor
@Suite
struct SimulationPlayerSingleLayoutTests {
    private struct SavedRunContext {
        let session: ProjectSession
        let projectID: UUID
        let saved: SavedAnalysis
        let expectedFocus: TimeRange
    }

    private let catalog = PresetCatalog(
        visitorTypes: TestLayouts.visitorTypes,
        bazaarTypes: [BazaarTypePreset(id: "test", name: "Test", mix: ["a": 50, "b": 50])],
        defaultTotalVisitors: 150
    )

    private func storedAnalysis(for layout: Layout, parameters: EventParameters) -> LayoutAnalysis {
        var analysis = SingleLayoutSpyAnalysisService.stubAnalysis(
            for: layout,
            parameters: parameters,
            focus: DaySchedule(parameters: parameters).window
        )
        analysis.replay = nil
        return analysis
    }

    private func assertSingleLayoutLoad(
        expectedLayout: Layout,
        layoutIDs: [UUID]? = nil,
        in context: SavedRunContext
    ) async throws {
        let spy = SingleLayoutSpyAnalysisService()
        let player = SimulationPlayerViewModel(
            projectID: context.projectID,
            layoutID: .two,
            analysisID: context.saved.id,
            layoutIDs: layoutIDs,
            session: context.session,
            analysisService: spy,
            catalog: catalog
        )
        await player.load()

        #expect(spy.calls.count == 1)
        let call = try #require(spy.calls.first)
        #expect(call.layouts == [expectedLayout])
        #expect(call.focus == context.expectedFocus)
        #expect(player.phase == .ready)
        #expect(player.layout?.id == expectedLayout.id)
    }

    @Test("Saved-run player requests only the played layout at the saved peak minute")
    func savedRunPlayerRequestsOnlyPlayedLayoutWithSavedPeakMinute() async throws {
        let session = ProjectSession()
        let project = session.createProject(named: "P")
        let layout1 = TestLayouts.hall(booths: 3)
        let layout2 = TestLayouts.hall(booths: 5)
        let layout3 = TestLayouts.hall(booths: 7)
        let parameters = TestLayouts.parameters
        let savedPeakMinute = 630
        session.setDraft(ProjectDraft(name: "P", layouts: [layout1, layout2, layout3]), for: project.id)
        session.setEventParameters(parameters, for: project.id)

        let saved = try #require(session.recordAnalysis(
            layouts: [layout1, layout2],
            analyses: [
                storedAnalysis(for: layout1, parameters: parameters),
                storedAnalysis(for: layout2, parameters: parameters)
            ],
            parameters: parameters,
            peakMinute: savedPeakMinute,
            otherLayouts: [
                SavedAnalysis.MeasuredLayout(
                    layout: layout3,
                    analysis: storedAnalysis(for: layout3, parameters: parameters)
                )
            ],
            in: project.id
        ))
        let context = SavedRunContext(
            session: session,
            projectID: project.id,
            saved: saved,
            expectedFocus: DaySchedule(parameters: parameters, peakMinute: savedPeakMinute).window
        )

        try await assertSingleLayoutLoad(expectedLayout: layout2, in: context)
        try await assertSingleLayoutLoad(
            expectedLayout: layout3,
            layoutIDs: [layout1.id, layout3.id],
            in: context
        )
    }

    @Test("Saved-run player with a missing layout slot enters needsLayouts without calling the service")
    func savedRunPlayerWithMissingLayoutSlotEntersNeedsLayoutsWithoutCallingService() async throws {
        let session = ProjectSession()
        let project = session.createProject(named: "P")
        let onlyLayout = TestLayouts.hall(booths: 3)
        let parameters = TestLayouts.parameters
        session.setDraft(ProjectDraft(name: "P", layouts: [onlyLayout]), for: project.id)
        session.setEventParameters(parameters, for: project.id)

        let saved = try #require(session.recordAnalysis(
            layouts: [onlyLayout],
            analyses: [storedAnalysis(for: onlyLayout, parameters: parameters)],
            parameters: parameters,
            peakMinute: 630,
            in: project.id
        ))

        let spy = SingleLayoutSpyAnalysisService()
        let player = SimulationPlayerViewModel(
            projectID: project.id,
            layoutID: .two,
            analysisID: saved.id,
            session: session,
            analysisService: spy,
            catalog: catalog
        )
        await player.load()

        #expect(player.phase == .needsLayouts)
        #expect(spy.calls.isEmpty)
    }

    @Test("Saved-run player with an unmeasured layout in a derived pair loads the whole pair")
    func savedRunPlayerWithUnmeasuredDerivedLayoutLoadsWholePair() async throws {
        let session = ProjectSession()
        let project = session.createProject(named: "P")
        let layout1 = TestLayouts.hall(booths: 3)
        let layout2 = TestLayouts.hall(booths: 5)
        let layout3 = TestLayouts.hall(booths: 7)
        let parameters = TestLayouts.parameters
        session.setDraft(ProjectDraft(name: "P", layouts: [layout1, layout2, layout3]), for: project.id)
        session.setEventParameters(parameters, for: project.id)

        let saved = try #require(session.recordAnalysis(
            layouts: [layout1, layout2],
            analyses: [
                storedAnalysis(for: layout1, parameters: parameters),
                storedAnalysis(for: layout2, parameters: parameters)
            ],
            parameters: parameters,
            peakMinute: 630,
            in: project.id
        ))

        let spy = SingleLayoutSpyAnalysisService()
        let player = SimulationPlayerViewModel(
            projectID: project.id,
            layoutID: .two,
            analysisID: saved.id,
            layoutIDs: [layout1.id, layout3.id],
            session: session,
            analysisService: spy,
            catalog: catalog
        )
        await player.load()

        #expect(!spy.calls.isEmpty)
        #expect(spy.calls.allSatisfy { $0.layouts == [layout1, layout3] })
        #expect(spy.calls.allSatisfy { $0.parameters == parameters })
        #expect(player.phase == .ready)
        #expect(player.layout?.id == layout3.id)
    }
}
