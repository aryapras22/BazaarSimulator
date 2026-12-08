import Foundation

@MainActor
protocol AnalysisServiceProtocol: AnyObject {
    /// One `LayoutAnalysis` per layout, in the same order. Returns fewer if the task is cancelled.
    func analyses(
        for layouts: [Layout],
        parameters: EventParameters,
        visitorTypes: [VisitorType],
        focus: TimeRange,
        legend: Legend,
        onLiveFrame: (@Sendable (UUID, [MeasuredVisitor], Double) -> Void)?
    ) async -> [LayoutAnalysis]

    func cancelAll()
}

extension AnalysisServiceProtocol {
    func analyses(
        for layouts: [Layout],
        parameters: EventParameters,
        visitorTypes: [VisitorType],
        focus: TimeRange
    ) async -> [LayoutAnalysis] {
        await analyses(
            for: layouts,
            parameters: parameters,
            visitorTypes: visitorTypes,
            focus: focus,
            legend: Legend(),
            onLiveFrame: nil
        )
    }

    func analyses(
        for layouts: [Layout],
        parameters: EventParameters,
        visitorTypes: [VisitorType],
        focus: TimeRange,
        legend: Legend
    ) async -> [LayoutAnalysis] {
        await analyses(
            for: layouts,
            parameters: parameters,
            visitorTypes: visitorTypes,
            focus: focus,
            legend: legend,
            onLiveFrame: nil
        )
    }

    func cancelAll() {}
}

/// Aggregates live simulation progress across all layouts of a single `AnalysisService.analyses` call
/// so the progress bar tracks every layout and never stalls at 100% while another layout finishes.
private nonisolated final class RunProgressAggregator: @unchecked Sendable {
    private let lock = NSLock()
    private let layoutIDs: [UUID]
    private var progressByLayout: [UUID: Double]
    private var lastReportedProgress = -1.0

    init(layoutIDs: [UUID], cachedLayoutIDs: Set<UUID>) {
        self.layoutIDs = layoutIDs
        var initial: [UUID: Double] = [:]
        for layoutID in layoutIDs {
            initial[layoutID] = cachedLayoutIDs.contains(layoutID) ? 1.0 : 0.0
        }
        self.progressByLayout = initial
    }

    func update(layoutID: UUID, progress: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let clamped = min(max(progress, 0.0), 0.98)
        progressByLayout[layoutID] = max(progressByLayout[layoutID] ?? 0.0, clamped)
        return overallProgressLocked(maxCap: 0.98)
    }

    func finish(layoutID: UUID) -> Double {
        lock.lock()
        defer { lock.unlock() }
        progressByLayout[layoutID] = 1.0
        return overallProgressLocked(maxCap: 0.99)
    }

    private func overallProgressLocked(maxCap: Double) -> Double {
        guard !layoutIDs.isEmpty else { return maxCap }
        let sum = layoutIDs.reduce(0.0) { $0 + (progressByLayout[$1] ?? 0.0) }
        let average = min(maxCap, sum / Double(layoutIDs.count))
        lastReportedProgress = max(lastReportedProgress, average)
        return lastReportedProgress
    }
}

/// Runs the crowd simulation for each layout and remembers the results. Changing the layout, the
/// parameters, or the busiest window makes the next request run again.
///
/// Each run happens away from the main thread, so the interface keeps responding while it works.
@MainActor
final class AnalysisService: AnalysisServiceProtocol {
    private struct PreparedEntry {
        let input: SimulationInput
        let grid: NavigationGrid
        let setup: CrowdMeasuringSetup?
    }

    private struct ScheduledRun {
        let input: SimulationInput
        let grid: NavigationGrid
        let task: Task<CrowdMeasurements, Never>?
    }

    private struct LiveProgressContext {
        let previewLayoutID: UUID?
        let tracker: RunProgressAggregator
        let onLiveFrame: (@Sendable (UUID, [MeasuredVisitor], Double) -> Void)?
    }

    private let replayCache: (any ReplayCacheStoring)?
    private var cache: [SimulationInput: LayoutAnalysis] = [:]
    /// A run is the same whatever window is in focus, so it is kept without one. Asking for another window
    /// reads the spots again from the same run instead of simulating the event a second time.
    private var measuredRuns: [SimulationInput: (measured: CrowdMeasurements, replay: SimulationReplay?)] = [:]
    private var activeBatches: [UUID: [Task<CrowdMeasurements, Never>]] = [:]

    init(replayCache: (any ReplayCacheStoring)? = nil) {
        self.replayCache = replayCache
    }

    func cancelAll() {
        for tasks in activeBatches.values {
            tasks.forEach { $0.cancel() }
        }
        activeBatches.removeAll()
    }

    func analyses(
        for layouts: [Layout],
        parameters: EventParameters,
        visitorTypes: [VisitorType],
        focus: TimeRange,
        legend: Legend,
        onLiveFrame: (@Sendable (UUID, [MeasuredVisitor], Double) -> Void)? = nil
    ) async -> [LayoutAnalysis] {
        let inputs = layouts.map {
            SimulationInput(
                layout: $0, parameters: parameters, visitorTypes: visitorTypes, legend: legend, focus: focus
            )
        }
        let batchID = UUID()
        activeBatches[batchID] = []
        defer { activeBatches.removeValue(forKey: batchID) }

        let (prepared, cachedLayoutIDs) = await prepareEntries(for: inputs, batchID: batchID)
        if isBatchCancelled(batchID) {
            return partialResults(from: prepared)
        }

        let live = LiveProgressContext(
            previewLayoutID: prepared.first { $0.setup != nil }?.input.layout.id ?? layouts.first?.id,
            tracker: RunProgressAggregator(layoutIDs: layouts.map(\.id), cachedLayoutIDs: cachedLayoutIDs),
            onLiveFrame: onLiveFrame
        )
        let runs = scheduleRuns(prepared: prepared, live: live)

        let tasks = runs.compactMap(\.task)
        activeBatches[batchID] = tasks

        return await collectResults(runs: runs, tasks: tasks, batchID: batchID, live: live)
    }

    private func isBatchCancelled(_ batchID: UUID) -> Bool {
        Task.isCancelled || activeBatches[batchID] == nil
    }

    private func partialResults(from prepared: [PreparedEntry]) -> [LayoutAnalysis] {
        prepared.prefix { $0.setup == nil }.compactMap { cache[$0.input] }
    }

    private func prepareEntries(for inputs: [SimulationInput], batchID: UUID) async -> ([PreparedEntry], Set<UUID>) {
        var cachedLayoutIDs: Set<UUID> = []
        var prepared: [PreparedEntry] = []
        for input in inputs {
            if isBatchCancelled(batchID) { break }
            let grid = NavigationGrid(layout: input.layout)
            let cached = await resolveCachedAnalysis(for: input, grid: grid)
            if isBatchCancelled(batchID) { break }
            if cached != nil {
                cachedLayoutIDs.insert(input.layout.id)
                prepared.append(PreparedEntry(input: input, grid: grid, setup: nil))
            } else {
                let setup = CrowdAnalysisBuilder.setup(for: input, grid: grid)
                prepared.append(PreparedEntry(input: input, grid: grid, setup: setup))
            }
        }
        return (prepared, cachedLayoutIDs)
    }

    private func resolveCachedAnalysis(for input: SimulationInput, grid: NavigationGrid) async -> LayoutAnalysis? {
        if let existing = cache[input] { return existing }
        let baseInput = Self.withoutFocus(input)
        if let run = measuredRuns[baseInput] {
            let analysis = CrowdAnalysisBuilder.analysis(
                for: input, grid: grid, measured: run.measured, replay: run.replay
            )
            cache[input] = analysis
            return analysis
        }
        guard let replayCache, let key = ReplayCacheKey.key(for: input) else { return nil }
        guard let cached = await Self.loadFromDisk(key: key, cache: replayCache) else { return nil }
        if let existing = cache[input] { return existing }
        let run = cached.asMeasuredRun
        measuredRuns[baseInput] = run
        let analysis = CrowdAnalysisBuilder.analysis(
            for: input, grid: grid, measured: run.measured, replay: run.replay
        )
        cache[input] = analysis
        return analysis
    }

    private func scheduleRuns(prepared: [PreparedEntry], live: LiveProgressContext) -> [ScheduledRun] {
        prepared.map { entry in
            guard let setup = entry.setup else {
                return ScheduledRun(input: entry.input, grid: entry.grid, task: nil)
            }
            let layoutID = entry.input.layout.id
            let isPreview = layoutID == live.previewLayoutID
            let tracker = live.tracker
            let liveFrameCallback: (@Sendable ([MeasuredVisitor], Double) -> Void)? = live.onLiveFrame.map { callback in
                { @Sendable visitors, rawProgress in
                    let overall = tracker.update(layoutID: layoutID, progress: rawProgress)
                    callback(layoutID, isPreview ? visitors : [], overall)
                }
            }
            let task = Task.detached(priority: .userInitiated) {
                CrowdMeasuringRun(setup: setup).run(
                    onLiveFrame: liveFrameCallback,
                    isCancelled: { Task.isCancelled }
                )
            }
            return ScheduledRun(input: entry.input, grid: entry.grid, task: task)
        }
    }

    private func collectResults(
        runs: [ScheduledRun],
        tasks: [Task<CrowdMeasurements, Never>],
        batchID: UUID,
        live: LiveProgressContext
    ) async -> [LayoutAnalysis] {
        var results: [LayoutAnalysis] = []
        for run in runs {
            if isBatchCancelled(batchID) { return results }
            if let task = run.task {
                let measured = await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    tasks.forEach { $0.cancel() }
                }
                if isBatchCancelled(batchID) || task.isCancelled { return results }
                await recordCompletedRun(measured, for: run, live: live)
            }
            if let analysis = cache[run.input] { results.append(analysis) }
        }
        return results
    }

    private func recordCompletedRun(
        _ measured: CrowdMeasurements,
        for run: ScheduledRun,
        live: LiveProgressContext
    ) async {
        let analysis = CrowdAnalysisBuilder.analysis(for: run.input, grid: run.grid, measured: measured)
        cache[run.input] = analysis
        var kept = measured
        kept.frames = []
        measuredRuns[Self.withoutFocus(run.input)] = (kept, analysis.replay)
        if let replayCache, let key = ReplayCacheKey.key(for: run.input) {
            let cachedRun = CachedMeasuredRun(measured: kept, replay: analysis.replay)
            await Self.saveToDisk(cachedRun, forKey: key, cache: replayCache)
        }
        if let onLiveFrame = live.onLiveFrame, let previewLayoutID = live.previewLayoutID {
            let overall = live.tracker.finish(layoutID: run.input.layout.id)
            onLiveFrame(previewLayoutID, [], overall)
        }
    }

    private static func loadFromDisk(key: String, cache: any ReplayCacheStoring) async -> CachedMeasuredRun? {
        await Task.detached(priority: .userInitiated) {
            cache.load(forKey: key)
        }.value
    }

    private static func saveToDisk(
        _ run: CachedMeasuredRun, forKey key: String, cache: any ReplayCacheStoring
    ) async {
        await Task.detached(priority: .userInitiated) {
            cache.save(run, forKey: key)
        }.value
    }

    private static func withoutFocus(_ input: SimulationInput) -> SimulationInput {
        var copy = input
        copy.focus = nil
        return copy
    }
}
