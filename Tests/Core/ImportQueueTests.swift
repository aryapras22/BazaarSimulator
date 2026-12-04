import CoreGraphics
import Foundation
import Testing
@testable import BazaarSimulator

private struct StubPDF: PDFImporting {
    var error: PDFImportError?

    func renderFirstPage(of url: URL) throws -> CGImage {
        if let error { throw error }
        return CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.makeImage()!
    }
}

private actor ReadLog {
    private(set) var names: [String] = []
    func record(_ name: String) { names.append(name) }
}

private struct StubReader: FloorPlanReading {
    let log: ReadLog
    var failingPlan: String?
    var events: [PlanReadingEvent] = []

    func readLegend(_ page: CGImage) async throws -> Legend {
        await log.record("legend")
        return Legend(entries: [LegendEntry(name: "Booth A", color: LegendColor(red: 1, green: 0, blue: 0))])
    }

    func readPlan(
        _ page: CGImage, legendPage: CGImage, legend: Legend, name: String,
        onEvent: @escaping @MainActor @Sendable (PlanReadingEvent) -> Void
    ) async throws -> ExtractedLayout {
        await log.record(name)
        for event in events { await onEvent(event) }
        if name == failingPlan { throw FloorPlanReadingError.noBooths }
        return ExtractedLayout(layout: Layout(name: name, sizeM: .init(10, 10)))
    }
}

@Suite("ImportQueueTests")
@MainActor
struct ImportQueueTests {
    private func settled(_ queue: ImportQueue, projectID: UUID) async {
        func isBusy(_ file: ImportFile) -> Bool {
            if case .done = file.state { return false }
            if case .failed = file.state { return false }
            return file.state != .cancelled
        }
        for _ in 0..<200 where queue.files(for: projectID).contains(where: isBusy) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("A legend added after the plans is still read first")
    func legendsFirst() async {
        let log = ReadLog()
        let queue = ImportQueue(pdf: StubPDF(), reader: StubReader(log: log))
        let projectID = UUID()

        queue.add(urls: [URL(fileURLWithPath: "/tmp/one.pdf")], kind: .floorPlan, projectID: projectID)
        queue.add(urls: [URL(fileURLWithPath: "/tmp/legend.pdf")], kind: .legend, projectID: projectID)
        await settled(queue, projectID: projectID)

        #expect(await log.names == ["legend", "one"])
    }

    @Test("A plan added with no legend fails with a message about the legend")
    func missingLegendExplained() async {
        let queue = ImportQueue(pdf: StubPDF(), reader: StubReader(log: ReadLog()))
        let projectID = UUID()
        queue.add(urls: [URL(fileURLWithPath: "/tmp/one.pdf")], kind: .floorPlan, projectID: projectID)

        await settled(queue, projectID: projectID)

        let plan = queue.files(for: projectID)[0]
        #expect(plan.state == .failed(message: "No legend has been read yet. Add a legend, then retry."))
    }

    @Test("A file the app may not read fails with a message about permission")
    func permissionDeniedExplained() async {
        let queue = ImportQueue(pdf: StubPDF(error: .noPermission), reader: StubReader(log: ReadLog()))
        let projectID = UUID()
        queue.add(urls: [URL(fileURLWithPath: "/tmp/one.pdf")], kind: .legend, projectID: projectID)

        await settled(queue, projectID: projectID)

        let legend = queue.files(for: projectID)[0]
        #expect(legend.state == .failed(
            message: "No permission to read this file. Try adding it again, or move it to another folder."
        ))
    }

    @Test("PDFImportService reports a file with no read permission")
    func serviceDetectsNoPermission() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("locked-\(UUID()).pdf")
        try Data("x".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: url)
        }

        #expect(throws: PDFImportError.noPermission) {
            try PDFImportService().renderFirstPage(of: url)
        }
    }

    @Test("A page that is one image is drawn at the pixel size of that image")
    func imagePageKeepsItsPixels() throws {
        let pixels = try #require(CGContext(
            data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(pixels.makeImage())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var pageBox = CGRect(x: 0, y: 0, width: 150, height: 100)
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &pageBox, nil))
        pdf.beginPDFPage(nil)
        pdf.draw(image, in: pageBox)
        pdf.endPDFPage()
        pdf.closePDF()

        let page = try PDFImportService().renderFirstPage(of: url)

        #expect(page.width == 300)
        #expect(page.height == 200)
    }

    @Test("A failed plan does not stop the next one")
    func failureIsolated() async {
        let queue = ImportQueue(pdf: StubPDF(), reader: StubReader(log: ReadLog(), failingPlan: "bad"))
        let projectID = UUID()
        queue.add(urls: [URL(fileURLWithPath: "/tmp/legend.pdf")], kind: .legend, projectID: projectID)
        queue.add(
            urls: [URL(fileURLWithPath: "/tmp/bad.pdf"), URL(fileURLWithPath: "/tmp/good.pdf")],
            kind: .floorPlan, projectID: projectID
        )

        await settled(queue, projectID: projectID)

        let plans = queue.files(for: projectID).filter { $0.kind == .floorPlan }
        #expect(plans[0].state == .failed(
            message: "No booths found. Check that this is a floor plan with booths drawn on it."
        ))
        #expect(plans[1].state == .done(booths: 0, doors: 0))
        #expect(queue.extractedLayout(for: plans[1].id)?.name == "good")
    }

    @Test("A read plan's layout takes its file's ID, which project setup uses to open it for editing")
    func layoutTakesFileID() async throws {
        let queue = ImportQueue(pdf: StubPDF(), reader: StubReader(log: ReadLog()))
        let projectID = UUID()
        queue.add(urls: [URL(fileURLWithPath: "/tmp/legend.pdf")], kind: .legend, projectID: projectID)
        queue.add(urls: [URL(fileURLWithPath: "/tmp/one.pdf")], kind: .floorPlan, projectID: projectID)

        await settled(queue, projectID: projectID)

        let plan = try #require(queue.files(for: projectID).first { $0.kind == .floorPlan })
        #expect(queue.extractedLayout(for: plan.id)?.layout.id == plan.id)
    }

    @Test("Cancel marks waiting files cancelled")
    func cancelMarksWaiting() {
        let queue = ImportQueue(pdf: StubPDF(), reader: StubReader(log: ReadLog()))
        let projectID = UUID()
        queue.add(urls: [URL(fileURLWithPath: "/tmp/legend.pdf")], kind: .legend, projectID: projectID)

        queue.cancel(projectID: projectID)

        #expect(queue.files(for: projectID).allSatisfy { $0.state == .cancelled })
    }

    private func readPlan(
        named name: String,
        reader: StubReader,
        logLimit: Int = 2000,
        projectID: UUID = UUID()
    ) async -> (queue: ImportQueue, projectID: UUID) {
        let queue = ImportQueue(pdf: StubPDF(), reader: reader, logLimit: logLimit)
        queue.add(urls: [URL(fileURLWithPath: "/tmp/legend.pdf")], kind: .legend, projectID: projectID)
        await settled(queue, projectID: projectID)
        queue.add(urls: [URL(fileURLWithPath: "/tmp/\(name).pdf")], kind: .floorPlan, projectID: projectID)
        await settled(queue, projectID: projectID)
        return (queue, projectID)
    }

    @Test("The log follows a plan from picked to done in step order")
    func logFollowsPlan() async {
        let reader = StubReader(log: ReadLog(), events: [.note("Plan read: 3 items")])

        let (queue, projectID) = await readPlan(named: "one", reader: reader)

        let messages = queue.logEntries(for: projectID).filter { $0.fileName == "one.pdf" }.map(\.message)
        #expect(messages.first?.hasPrefix("Picked") == true)
        #expect(Array(messages.dropFirst()) == [
            "Started reading",
            "Rendered one.pdf, 1 x 1 px",
            "Matched legend.pdf",
            "Rendered legend.pdf, 1 x 1 px",
            "Reading plan",
            "Plan read: 3 items",
            "Done: 0 booths, 0 doors"
        ])
    }

    @Test("A failed read logs the error text as a failure")
    func failureLogged() async {
        let (queue, projectID) = await readPlan(
            named: "bad",
            reader: StubReader(log: ReadLog(), failingPlan: "bad")
        )

        let last = queue.logEntries(for: projectID).last
        #expect(last?.message == "Failed: noBooths")
        #expect(last?.severity == .failure)
    }

    @Test("Extractor progress is logged once per quarter")
    func progressLoggedPerQuarter() async {
        let progress: [PlanReadingEvent] = [.progress(0.1), .progress(0.3), .progress(0.4), .progress(0.8)]

        let (queue, projectID) = await readPlan(named: "one", reader: StubReader(log: ReadLog(), events: progress))

        let lines = queue.logEntries(for: projectID).map(\.message).filter { $0.hasPrefix("Extractor") }
        #expect(lines == ["Extractor at 25%", "Extractor at 75%"])
    }

    @Test("The oldest lines are dropped past the limit")
    func logIsCapped() async {
        let (queue, projectID) = await readPlan(named: "one", reader: StubReader(log: ReadLog()), logLimit: 2)

        let messages = queue.logEntries(for: projectID).map(\.message)
        #expect(messages == ["Reading plan", "Done: 0 booths, 0 doors"])
    }

    @Test("Each project sees only its own log, and removing a project clears it")
    func logPerProject() async {
        let queue = ImportQueue(pdf: StubPDF(), reader: StubReader(log: ReadLog()))
        let first = UUID()
        let second = UUID()
        queue.add(urls: [URL(fileURLWithPath: "/tmp/a.pdf")], kind: .legend, projectID: first)
        queue.add(urls: [URL(fileURLWithPath: "/tmp/b.pdf")], kind: .legend, projectID: second)

        queue.removeAll(projectID: first)

        #expect(queue.logEntries(for: first).isEmpty)
        #expect(queue.logEntries(for: second).map(\.fileName).allSatisfy { $0 == "b.pdf" })
        #expect(!queue.logEntries(for: second).isEmpty)
    }

    @Test("PDFImportService extracts embedded text runs from vector source PDFs")
    func loadsVectorTextRunsFromSourcePDFs() throws {
        let service = PDFImportService()
        let plan5URL = try #require(Bundle.main.url(forResource: "plan5-source", withExtension: "pdf"))
        let plan5 = try service.loadFirstPage(of: plan5URL)
        let plan5Tokens = Set(plan5.textRuns.map(\.text))
        #expect(plan5Tokens.contains("R08"))
        #expect(plan5Tokens.contains("K29"))
        #expect(plan5Tokens.contains("M02A"))

        let plan6URL = try #require(Bundle.main.url(forResource: "plan6-source", withExtension: "pdf"))
        let plan6 = try service.loadFirstPage(of: plan6URL)
        let plan6Tokens = Set(plan6.textRuns.map(\.text))
        #expect(plan6Tokens.contains("M3"))
        #expect(plan6.textRuns.allSatisfy { $0.box[0] >= 0 && $0.box[1] >= 0 })
    }
}
