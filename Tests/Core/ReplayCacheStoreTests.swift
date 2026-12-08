import Foundation
import Testing
@testable import BazaarSimulator

private nonisolated final class LiveFrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@MainActor
@Suite
struct ReplayCacheStoreTests {
    private let defaultFocus = TimeRange(startMinute: 11 * 60, endMinute: 11 * 60 + 10)

    private func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("replay-cache-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeInput(
        layout: Layout,
        parameters: EventParameters? = nil,
        focus: TimeRange? = nil
    ) -> SimulationInput {
        SimulationInput(
            layout: layout,
            parameters: parameters ?? TestLayouts.parameters,
            visitorTypes: TestLayouts.visitorTypes,
            legend: Legend(),
            focus: focus ?? defaultFocus
        )
    }

    private func runAnalyses(
        _ service: AnalysisService,
        layout: Layout,
        parameters: EventParameters? = nil,
        focus: TimeRange? = nil,
        counter: LiveFrameCounter? = nil
    ) async -> [LayoutAnalysis] {
        let onLiveFrame: (@Sendable (UUID, [MeasuredVisitor], Double) -> Void)? = counter.map { box in
            { @Sendable _, _, _ in box.increment() }
        }
        return await service.analyses(
            for: [layout],
            parameters: parameters ?? TestLayouts.parameters,
            visitorTypes: TestLayouts.visitorTypes,
            focus: focus ?? defaultFocus,
            legend: Legend(),
            onLiveFrame: onLiveFrame
        )
    }

    private func fileSize(at url: URL) -> Int? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]) else { return nil }
        return values.fileSize
    }

    private func directoryTotalBytes(at directory: URL) -> Int {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return urls.reduce(0) { total, url in
            total + (fileSize(at: url) ?? 0)
        }
    }

    private func setModificationDate(_ date: Date, at url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func syntheticRun(seed: UInt64, sampleCount: Int) -> CachedMeasuredRun {
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        var samples: [Float] = []
        samples.reserveCapacity(sampleCount)
        for _ in 0..<sampleCount {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            samples.append(Float(state >> 40) / Float(1 << 24))
        }
        var measured = CrowdMeasurements()
        measured.blockColumns = 4
        measured.blockCount = 8
        measured.blockArea = Array(repeating: 9.0, count: 8)
        measured.blockSamples = samples
        measured.flowPerMinute = [1, 2, 3]
        measured.enteredPeople = Int(seed) * 10
        return CachedMeasuredRun(measured: measured, replay: nil)
    }

    @Test("A second AnalysisService returns cached analyses and replay without simulating")
    func secondAnalysisServiceReturnsCachedAnalysesAndReplayWithoutSimulating() async throws {
        let dir = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layout = TestLayouts.hall()
        let focusA = defaultFocus
        let focusB = TimeRange(startMinute: 11 * 60 + 30, endMinute: 11 * 60 + 40)

        let firstService = AnalysisService(replayCache: FileReplayCacheStore(root: dir))
        let firstResults = await runAnalyses(firstService, layout: layout, focus: focusA)
        let expectedFocusB = await runAnalyses(firstService, layout: layout, focus: focusB)
        #expect(firstResults.first?.replay != nil)

        let sameFocusCounter = LiveFrameCounter()
        let secondService = AnalysisService(replayCache: FileReplayCacheStore(root: dir))
        let secondResults = await runAnalyses(
            secondService, layout: layout, focus: focusA, counter: sameFocusCounter
        )
        #expect(secondResults == firstResults)
        #expect(secondResults.first?.replay != nil)
        #expect(sameFocusCounter.value == 0)

        let otherFocusCounter = LiveFrameCounter()
        let thirdService = AnalysisService(replayCache: FileReplayCacheStore(root: dir))
        let thirdResults = await runAnalyses(
            thirdService, layout: layout, focus: focusB, counter: otherFocusCounter
        )
        #expect(thirdResults == expectedFocusB)
        #expect(thirdResults.first?.replay != nil)
        #expect(otherFocusCounter.value == 0)
    }

    @Test("Changing parameters or layout misses the disk cache and runs the simulation")
    func changingParametersOrLayoutMissesDiskCache() async throws {
        let dir = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let baseLayout = TestLayouts.hall()
        var editedLayout = baseLayout
        editedLayout.objects.removeAll { $0.kind == .booth }
        var editedParameters = TestLayouts.parameters
        editedParameters.totalVisitors = 350

        let baseKey = try #require(ReplayCacheKey.key(for: makeInput(layout: baseLayout)))
        let otherFocus = TimeRange(startMinute: 12 * 60, endMinute: 12 * 60 + 10)
        let otherFocusKey = try #require(ReplayCacheKey.key(for: makeInput(layout: baseLayout, focus: otherFocus)))
        let editedParamsKey = try #require(
            ReplayCacheKey.key(for: makeInput(layout: baseLayout, parameters: editedParameters))
        )
        let editedLayoutKey = try #require(ReplayCacheKey.key(for: makeInput(layout: editedLayout)))

        #expect(baseKey == otherFocusKey)
        #expect(baseKey != editedParamsKey)
        #expect(baseKey != editedLayoutKey)
        #expect(editedParamsKey != editedLayoutKey)

        let store = FileReplayCacheStore(root: dir)
        let baseResults = await runAnalyses(AnalysisService(replayCache: store), layout: baseLayout)

        let paramsCounter = LiveFrameCounter()
        let paramsResults = await runAnalyses(
            AnalysisService(replayCache: FileReplayCacheStore(root: dir)),
            layout: baseLayout,
            parameters: editedParameters,
            counter: paramsCounter
        )
        #expect(paramsCounter.value > 0)
        #expect(paramsResults != baseResults)
        #expect(paramsResults.first?.totalPeople == 350)
        #expect(store.load(forKey: editedParamsKey) != nil)

        let layoutCounter = LiveFrameCounter()
        let layoutResults = await runAnalyses(
            AnalysisService(replayCache: FileReplayCacheStore(root: dir)),
            layout: editedLayout,
            counter: layoutCounter
        )
        #expect(layoutCounter.value > 0)
        #expect(layoutResults != baseResults)
        #expect(store.load(forKey: editedLayoutKey) != nil)
    }

    @Test("A corrupt cache file is treated as a miss, deleted, and replaced on recovery")
    func corruptCacheFileIsTreatedAsMissAndDeleted() async throws {
        let dir = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layout = TestLayouts.hall()
        let key = try #require(ReplayCacheKey.key(for: makeInput(layout: layout)))
        let store = FileReplayCacheStore(root: dir)
        let cacheFile = store.fileURL(forKey: key)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("corrupt-replay-cache-bytes".utf8).write(to: cacheFile, options: .atomic)
        #expect(FileManager.default.fileExists(atPath: cacheFile.path))

        #expect(store.load(forKey: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: cacheFile.path))

        try Data("corrupt-again".utf8).write(to: cacheFile, options: .atomic)
        let recoveryCounter = LiveFrameCounter()
        let recovered = await runAnalyses(
            AnalysisService(replayCache: store), layout: layout, counter: recoveryCounter
        )
        #expect(recoveryCounter.value > 0)
        #expect(recovered.first?.replay != nil)
        #expect(store.load(forKey: key) != nil)

        let hitCounter = LiveFrameCounter()
        let cached = await runAnalyses(
            AnalysisService(replayCache: FileReplayCacheStore(root: dir)),
            layout: layout,
            counter: hitCounter
        )
        #expect(hitCounter.value == 0)
        #expect(cached == recovered)
    }

    @Test("Oldest cache files are evicted when total size exceeds maxBytes")
    func evictsOldestFilesPastSizeCap() throws {
        let probeDir = makeTemporaryDirectory()
        let dir = makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: probeDir)
            try? FileManager.default.removeItem(at: dir)
        }

        let first = syntheticRun(seed: 1, sampleCount: 4096)
        let second = syntheticRun(seed: 2, sampleCount: 4096)
        let third = syntheticRun(seed: 3, sampleCount: 4096)
        let fourth = syntheticRun(seed: 4, sampleCount: 4096)

        let probeStore = FileReplayCacheStore(root: probeDir)
        probeStore.save(first, forKey: "probe")
        let entryBytes = try #require(fileSize(at: probeStore.fileURL(forKey: "probe")))
        let cap = entryBytes * 2 + entryBytes / 2

        let store = FileReplayCacheStore(root: dir, maxBytes: cap)
        store.save(first, forKey: "entry-1")
        try setModificationDate(Date(timeIntervalSinceNow: -300), at: store.fileURL(forKey: "entry-1"))
        store.save(second, forKey: "entry-2")
        try setModificationDate(Date(timeIntervalSinceNow: -200), at: store.fileURL(forKey: "entry-2"))
        store.save(third, forKey: "entry-3")

        #expect(store.load(forKey: "entry-1") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(forKey: "entry-1").path))
        #expect(store.load(forKey: "entry-2") == second)
        #expect(store.load(forKey: "entry-3") == third)
        #expect(directoryTotalBytes(at: dir) <= cap)

        try setModificationDate(Date(timeIntervalSinceNow: -200), at: store.fileURL(forKey: "entry-2"))
        try setModificationDate(Date(timeIntervalSinceNow: -100), at: store.fileURL(forKey: "entry-3"))
        #expect(store.load(forKey: "entry-2") == second)

        store.save(fourth, forKey: "entry-4")
        #expect(store.load(forKey: "entry-3") == nil)
        #expect(store.load(forKey: "entry-2") == second)
        #expect(store.load(forKey: "entry-4") == fourth)
        #expect(directoryTotalBytes(at: dir) <= cap)
    }

    @Test("A real TestLayouts.hall() run encodes compactly and round-trips identically")
    func realReplayEncodedSizeIsCompactAndRoundTrips() throws {
        let dir = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let layout = TestLayouts.hall()
        let input = makeInput(layout: layout)
        let grid = NavigationGrid(layout: layout)
        let setup = CrowdAnalysisBuilder.setup(for: input, grid: grid)
        let measured = CrowdMeasuringRun(setup: setup).run(isCancelled: { false })
        let analysis = CrowdAnalysisBuilder.analysis(for: input, grid: grid, measured: measured)

        var kept = measured
        kept.frames = []
        let original = CachedMeasuredRun(measured: kept, replay: analysis.replay)
        let originalReplay = try #require(original.replay)
        #expect(!originalReplay.frames.isEmpty)

        let key = try #require(ReplayCacheKey.key(for: input))
        let store = FileReplayCacheStore(root: dir)
        store.save(original, forKey: key)

        let encodedBytes = try #require(fileSize(at: store.fileURL(forKey: key)))
        let uncompressedJSON = try JSONEncoder().encode(original)
        print("ReplayCacheStoreTests encodedBytes=\(encodedBytes) uncompressedJSONBytes=\(uncompressedJSON.count)")
        #expect(encodedBytes > 0)
        #expect(encodedBytes < uncompressedJSON.count)

        let reloaded = try #require(FileReplayCacheStore(root: dir).load(forKey: key))
        #expect(reloaded == original)
        #expect(reloaded.replay == originalReplay)

        let rebuilt = CrowdAnalysisBuilder.analysis(
            for: input, grid: grid, measured: reloaded.measured, replay: reloaded.replay
        )
        #expect(rebuilt == analysis)
    }
}
