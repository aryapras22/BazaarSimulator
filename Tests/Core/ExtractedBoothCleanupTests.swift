import Foundation
import simd
import Testing
@testable import BazaarSimulator

@Suite
struct ExtractedBoothCleanupTests {
    private let legend = Legend(entries: [LegendEntry(name: "Booth A", color: LegendColor(red: 1, green: 0, blue: 0))])

    private func item(_ cls: String, _ box: [Double], id: String? = nil) -> DetectedItem {
        DetectedItem(cls: cls, box: box, id: id)
    }

    @Test("Non-ASCII OCR garbage ID on a non-booth class maps as a block rather than a booth")
    func nonAsciiIDOnNonBoothIsBlock() throws {
        let plan = DetectedPlan(items: [
            item("FACILITIES", [0, 0, 40, 40], id: "ЭЛ7")
        ])

        let layout = ExtractedLayoutMapper.layout(from: plan, legend: legend, pixelsPerMetre: 10, name: "Plan")

        let mapped = try #require(layout.objects.first)
        #expect(mapped.kind == .block)
        #expect(mapped.label == "FACILITIES")
    }

    @Test("OCR letter O after a zero-padded prefix normalizes to zero")
    func normalizesOToZeroWhenPrefixUsesZero() {
        let plan = DetectedPlan(items: [
            item("CH - TC", [0, 0, 20, 20], id: "N01"),
            item("CH - TC", [30, 0, 20, 20], id: "NO4"),
            item("CH - TC", [60, 0, 20, 20], id: "BO1")
        ])

        let layout = ExtractedLayoutMapper.layout(from: plan, legend: legend, pixelsPerMetre: 10, name: "Plan")

        #expect(layout.objects.map(\.label) == ["N01", "N04", "BO1"])
    }

    @Test("Thin line artifacts misclassified as booths are dropped")
    func dropsThinLineBoothArtifact() {
        let plan = DetectedPlan(items: [
            item("SPONSOR BOOTH", [0, 0, 335, 2.4]),
            item("SPONSOR BOOTH", [0, 30, 30, 30], id: "B1")
        ])

        let layout = ExtractedLayoutMapper.layout(from: plan, legend: legend, pixelsPerMetre: 10, name: "Plan")

        let booths = layout.objects.filter { $0.kind == .booth }
        #expect(booths.map(\.label) == ["B1"])
    }

    @Test("Unlabeled exterior booths outside a walled hall drop while lobby and labeled booths stay")
    func dropsExteriorBoothsKeepsLobbyBooths() {
        let items = [
            DetectedItem(cls: "wall", box: [0, 100, 400, 2], segment: [0, 100, 400, 100], widthPx: 2),
            DetectedItem(cls: "wall", box: [0, 400, 400, 2], segment: [0, 400, 400, 400], widthPx: 2),
            DetectedItem(cls: "wall", box: [0, 100, 2, 400], segment: [0, 100, 0, 500], widthPx: 2),
            DetectedItem(cls: "wall", box: [400, 100, 2, 400], segment: [400, 100, 400, 500], widthPx: 2),
            DetectedItem(cls: "wall", box: [0, 500, 400, 2], segment: [0, 500, 400, 500], widthPx: 2),
            DetectedItem(cls: "opening", box: [180, 398, 40, 4]),
            item("Booth A", [40, 140, 30, 30], id: "A1"),
            item("Booth A", [100, 140, 30, 30], id: "A2"),
            item("Booth A", [200, 140, 30, 30], id: "A3"),
            item("Booth A", [300, 140, 30, 30], id: "A4"),
            item("Booth A", [40, 240, 30, 30], id: "A5"),
            item("Booth A", [200, 240, 30, 30], id: "A6"),
            item("Booth A", [300, 240, 30, 30], id: "A7"),
            item("Booth A", [100, 440, 30, 30], id: "L1"),
            item("INDONESIA", [20, 10, 30, 30], id: "A12"),
            item("SPONSOR BOOTH", [200, 10, 40, 40])
        ]

        let layout = ExtractedLayoutMapper.layout(
            from: DetectedPlan(items: items), legend: legend, pixelsPerMetre: 10, name: "Plan"
        )

        let labels = Set(layout.objects.filter { $0.kind == .booth }.map(\.label))
        #expect(labels.contains("A1"))
        #expect(labels.contains("L1"))
        #expect(labels.contains("A12"))
        #expect(!labels.contains("U1"))
    }
}
