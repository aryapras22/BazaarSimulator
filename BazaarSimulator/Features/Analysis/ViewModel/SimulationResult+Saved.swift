import Foundation

extension SimulationResult {
    /// The page for a saved analysis: its first one or two layouts, read from the stored measurements.
    /// Nil when it has none. It carries no replay: a simulator makes its own from the project's layouts.
    init?(saved: SavedAnalysis, visitorTypes: [VisitorType], projectLayouts: [Layout] = []) {
        let count = min(saved.layouts.count, saved.analyses.count, LayoutID.allCases.count)
        guard count >= 1 else { return nil }
        self.init(
            layouts: Array(saved.layouts.prefix(count)),
            analyses: Array(saved.analyses.prefix(count)),
            saved: saved,
            visitorTypes: visitorTypes,
            projectLayouts: projectLayouts
        )
    }

    /// The page for a layout pair built from a saved run's stored measurements.
    /// Nil when any layout in `pair` was not measured by `saved`.
    init?(saved: SavedAnalysis, pair: [Layout], visitorTypes: [VisitorType], projectLayouts: [Layout] = []) {
        let measured = Array(pair.prefix(LayoutID.allCases.count))
        guard !measured.isEmpty else { return nil }
        let analyses = measured.compactMap { layout -> LayoutAnalysis? in
            guard saved.layout(id: layout.id) == layout else { return nil }
            return saved.analysis(for: layout.id)
        }
        guard analyses.count == measured.count else { return nil }
        self.init(
            layouts: measured,
            analyses: analyses,
            saved: saved,
            visitorTypes: visitorTypes,
            projectLayouts: projectLayouts
        )
    }

    private init?(
        layouts pair: [Layout],
        analyses pairAnalyses: [LayoutAnalysis],
        saved: SavedAnalysis,
        visitorTypes: [VisitorType],
        projectLayouts: [Layout]
    ) {
        let count = min(pair.count, pairAnalyses.count, LayoutID.allCases.count)
        guard count >= 1 else { return nil }
        let schedule = DaySchedule(parameters: saved.parameters, peakMinute: saved.peakMinute)
        var outcomes: [LayoutID: LayoutOutcome] = [:]
        var layouts: [LayoutID: Layout] = [:]
        var analyses: [LayoutID: LayoutAnalysis] = [:]
        for (index, id) in LayoutID.allCases.prefix(count).enumerated() {
            let name = LayoutNames.name(of: pair[index], in: projectLayouts, place: id)
            outcomes[id] = OutcomeBuilder.build(
                layoutID: id, name: name, analysis: pairAnalyses[index], schedule: schedule
            )
            layouts[id] = pair[index]
            analyses[id] = pairAnalyses[index]
        }
        self.init(
            outcomes: outcomes, layouts: layouts, analyses: analyses, visitorTypes: visitorTypes, schedule: schedule
        )
    }
}
