import Foundation
import Testing
@testable import BazaarSimulator

@Suite("ProjectScreenFactoryTests")
@MainActor
struct ProjectScreenFactoryTests {
    @Test("makeSetupViewModel(projectID:) returns the same instance on second call with the same ID")
    func returnsSameInstanceForSameID() {
        let services = AppServices()
        let router = AppRouter()
        let factory = ProjectScreenFactory(services: services, router: router)
        let id = UUID()

        let first = factory.makeSetupViewModel(projectID: id)
        let second = factory.makeSetupViewModel(projectID: id)

        #expect(first === second)
    }

    @Test("makeSetupViewModel(projectID:) returns a new instance for a different ID")
    func returnsDifferentInstanceForDifferentID() {
        let services = AppServices()
        let router = AppRouter()
        let factory = ProjectScreenFactory(services: services, router: router)
        let id1 = UUID()
        let id2 = UUID()

        let first = factory.makeSetupViewModel(projectID: id1)
        let second = factory.makeSetupViewModel(projectID: id2)

        #expect(first !== second)
    }

    @Test("makeLayoutEditorViewModel(projectID:) caches per project ID")
    func cachesLayoutEditorViewModelPerProjectID() {
        let services = AppServices()
        let router = AppRouter()
        let factory = ProjectScreenFactory(services: services, router: router)
        let id1 = UUID()
        let id2 = UUID()

        let first = factory.makeLayoutEditorViewModel(projectID: id1)
        let second = factory.makeLayoutEditorViewModel(projectID: id1)
        let other = factory.makeLayoutEditorViewModel(projectID: id2)

        #expect(first === second)
        #expect(first !== other)
    }

    @Test("AppServices starts empty by default")
    func appServicesStartsEmptyByDefault() {
        let services = AppServices()

        #expect(services.projectSession.projects.isEmpty)
        #expect(services.initialDestination == .empty)
    }

    @Test("AppServices seeds a mock project when asked")
    func appServicesSeedsMockProjectWhenAsked() throws {
        let services = AppServices(seedsMockProject: true)
        let activeID = try #require(services.projectSession.activeProjectID)
        let draft = try #require(services.projectSession.draft(for: activeID))

        #expect(services.projectSession.projects.count == 3)
        #expect(services.initialDestination == .setup(projectID: activeID))
        #expect(services.projectSession.project(named: "Studio Showcase Day")?.id == activeID)
        #expect(draft.layouts.count == 1)
        #expect(draft.layouts.allSatisfy { !$0.objects.isEmpty })
        #expect(services.importQueue.legend(for: activeID) != nil)
        #expect(services.importQueue.files(for: activeID).filter { $0.kind == .floorPlan }.count == 1)

        let riverside = try #require(services.projectSession.project(named: "Riverside Weekend Bazaar"))
        #expect(services.projectSession.draft(for: riverside.id)?.layouts.count == 5)

        let first = try #require(services.projectSession.project(named: "Lantern Night Market"))
        let firstDraft = try #require(services.projectSession.draft(for: first.id))
        #expect(firstDraft.layouts.count == 3)
    }

    @Test("Selecting project routes to setup when no layouts exist")
    func selectingProjectWithoutLayoutsRoutesToSetup() {
        let services = AppServices()
        let router = AppRouter()
        let factory = ProjectScreenFactory(services: services, router: router)
        let libraryVM = factory.makeLibraryViewModel()

        libraryVM.createProject()
        guard let project = services.projectSession.projects.first else {
            Issue.record("Expected created project")
            return
        }

        #expect(router.destination == .setup(projectID: project.id))

        let setupVM = factory.makeSetupViewModel(projectID: project.id)
        #expect(setupVM.projectName == "Untitled")
        _ = setupVM.statusText
        _ = setupVM.legendEntries
        _ = setupVM.planRows
        _ = setupVM.floorPlanFiles

        let view = ProjectSetupView(viewModel: setupVM)
        _ = view.body
    }

    @Test("ProjectSetupView with seeded mock project")
    func projectSetupViewWithSeededMockProject() {
        let services = AppServices(seedsMockProject: true)
        let router = AppRouter()
        let factory = ProjectScreenFactory(services: services, router: router)
        let activeID = services.projectSession.activeProjectID!

        let setupVM = factory.makeSetupViewModel(projectID: activeID)
        let view = ProjectSetupView(viewModel: setupVM)
        _ = view.body
    }

    @Test("Saved analysis Parameters view model seeds from saved run and applies to analysis")
    func savedAnalysisParametersViewModelPrefillsSavedRunAndApplies() throws {
        let services = AppServices()
        let router = AppRouter()
        let factory = ProjectScreenFactory(services: services, router: router)
        let session = services.projectSession
        let project = session.createProject(named: "Bazaar")
        let layout = TestLayouts.hall()
        var savedParams = services.presetCatalog.defaultParameters()
        savedParams.totalVisitors = 250
        let analysis = LayoutAnalysis(
            layoutID: layout.id,
            eventStartMinute: savedParams.eventHours.startMinute,
            sampleIntervalSeconds: 15,
            spots: [],
            flowPerMinute: [1],
            simulatedPeople: 250,
            totalPeople: 250
        )
        let saved = try #require(session.recordAnalysis(
            layouts: [layout], analyses: [analysis], parameters: savedParams, peakMinute: 600, in: project.id
        ))

        var latestParams = savedParams
        latestParams.totalVisitors = 900
        session.setEventParameters(latestParams, for: project.id)
        router.showSavedAnalysis(projectID: project.id, analysisID: saved.id)

        let savedDashboard = factory.makeSavedDashboardViewModel(projectID: project.id, analysisID: saved.id)
        savedDashboard.openParameters()
        #expect(router.parametersProjectID == project.id)
        #expect(router.parametersAnalysisID == saved.id)

        let latestDashboard = factory.makeDashboardViewModel(projectID: project.id)
        latestDashboard.openParameters()
        #expect(router.parametersProjectID == project.id)
        #expect(router.parametersAnalysisID == nil)

        var closed = false
        let paramsVM = factory.makeParametersViewModel(
            projectID: project.id,
            analysisID: saved.id,
            onClose: { closed = true },
            onApply: { router.showAnalysis(projectID: project.id) }
        )
        #expect(paramsVM.totalVisitorsText == "250")

        paramsVM.commitTotalVisitors("500")
        paramsVM.apply()

        #expect(closed)
        #expect(session.eventParameters(for: project.id)?.totalVisitors == 500)
        #expect(router.destination == .analysis(projectID: project.id))
    }
}
