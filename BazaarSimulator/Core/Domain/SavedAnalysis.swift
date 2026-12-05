import Foundation

/// One finished analysis, kept so the user can come back to it from the sidebar, also after the app was closed.
/// It holds copies of the layouts, the parameters, and the measurements the Analysis page reads, so later edits to
/// the project do not change it. The simulator's replay is not kept: it is large, and it is made again from the
/// same layout and parameters when a simulator opens.
struct SavedAnalysis: Identifiable, Codable, Hashable, Sendable {
    /// A project layout outside the saved pair, kept with its measurements from the same run.
    struct MeasuredLayout: Codable, Equatable, Sendable {
        let layout: Layout
        let analysis: LayoutAnalysis

        init(layout: Layout, analysis: LayoutAnalysis) {
            self.layout = layout
            // Replays are regenerated when a simulator opens and must not affect stored-measurement equality.
            var stored = analysis
            stored.replay = nil
            self.analysis = stored
        }
    }

    let id: UUID
    var name: String
    let number: Int
    let createdAt: Date
    let parameters: EventParameters
    let layouts: [Layout]
    let analyses: [LayoutAnalysis]
    /// Minute of the day the simulation showed the venue busiest.
    let peakMinute: Int
    /// Project layouts outside the saved pair that were measured in the same run.
    var otherLayouts: [MeasuredLayout]?

    init(
        id: UUID = UUID(),
        number: Int,
        createdAt: Date = Date(),
        parameters: EventParameters,
        layouts: [Layout],
        analyses: [LayoutAnalysis],
        peakMinute: Int,
        otherLayouts: [MeasuredLayout]? = nil
    ) {
        self.id = id
        self.name = "Run \(number)"
        self.number = number
        self.createdAt = createdAt
        self.parameters = parameters
        self.layouts = layouts
        self.analyses = analyses
        self.peakMinute = peakMinute
        self.otherLayouts = otherLayouts.flatMap { $0.isEmpty ? nil : $0 }
    }

    func layout(id: Layout.ID) -> Layout? {
        layouts.first { $0.id == id }
            ?? otherLayouts?.first { $0.layout.id == id }?.layout
    }

    func analysis(for layoutID: Layout.ID) -> LayoutAnalysis? {
        analyses.first { $0.layoutID == layoutID }
            ?? otherLayouts?.first { $0.layout.id == layoutID }?.analysis
    }

    /// True when a run used the same inputs and produced the same stored measurements and peak minute.
    func matches(
        parameters: EventParameters,
        layouts: [Layout],
        analyses: [LayoutAnalysis],
        peakMinute: Int
    ) -> Bool {
        guard self.parameters == parameters,
              self.peakMinute == peakMinute,
              self.layouts.count == layouts.count,
              Set(self.layouts) == Set(layouts),
              self.analyses.count == analyses.count,
              let storedByLayoutID = Self.storedMeasurementsByLayoutID(self.analyses),
              let incomingByLayoutID = Self.storedMeasurementsByLayoutID(analyses) else {
            return false
        }
        return storedByLayoutID == incomingByLayoutID
    }

    private static func storedMeasurementsByLayoutID(_ analyses: [LayoutAnalysis]) -> [UUID: LayoutAnalysis]? {
        var byLayoutID: [UUID: LayoutAnalysis] = [:]
        byLayoutID.reserveCapacity(analyses.count)
        for var analysis in analyses {
            analysis.replay = nil
            if byLayoutID.updateValue(analysis, forKey: analysis.layoutID) != nil {
                return nil
            }
        }
        guard byLayoutID.count == analyses.count else { return nil }
        return byLayoutID
    }

    static func == (lhs: SavedAnalysis, rhs: SavedAnalysis) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
