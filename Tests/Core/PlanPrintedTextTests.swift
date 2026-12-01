import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import BazaarSimulator

@Suite
struct PlanPrintedTextTests {
    @Test("Printed words name the longest legend class they spell, across lines and letter case")
    func namesPrintedClass() {
        let names = ["Stage", "Stage front", "Area Korpet", "Booth, goods (3 x 2 m)"]

        #expect(PlanPrintedText.className(printedIn: ["AREA", "KORPET", "8m x 5m"], among: names) == "Area Korpet")
        #expect(PlanPrintedText.className(printedIn: ["STAGE FRONT"], among: names) == "Stage front")
        #expect(PlanPrintedText.className(printedIn: ["TOILET"], among: names) == nil)
        #expect(PlanPrintedText.className(printedIn: [], among: names) == nil)
    }

    @Test("A booth number is the first short number among the words, with or without letters in front")
    func readsBoothNumber() {
        #expect(PlanPrintedText.boothNumber(in: ["142 4x 3"]) == "142")
        #expect(PlanPrintedText.boothNumber(in: ["LL", "74"]) == "74")
        #expect(PlanPrintedText.boothNumber(in: ["gd29"]) == "GD29")
        #expect(PlanPrintedText.boothNumber(in: ["m09a"]) == "M09A")
        #expect(PlanPrintedText.boothNumber(in: ["b08a"]) == "B08A")
        #expect(PlanPrintedText.boothNumber(in: ["fnb12"]) == "FNB12")
        #expect(PlanPrintedText.boothNumber(in: ["PHOTOBOOTH", "2024"]) == nil)
        #expect(PlanPrintedText.boothNumber(in: ["\u{041C}\u{0417}"]) == "M3")
        #expect(PlanPrintedText.boothNumber(in: ["ЭЛ7"]) == nil)
        #expect(PlanPrintedText.boothNumbers(in: ["P03", "P02", "P01"]) == ["P03", "P02", "P01"])
    }

    @Test("Bare numbers following room or hall titles are not read as booth numbers")
    func skipsTitleNumbers() {
        #expect(PlanPrintedText.boothNumber(in: ["HALL 9"]) == nil)
        #expect(PlanPrintedText.boothNumber(in: ["HALL", "10"]) == "10")
        #expect(PlanPrintedText.boothNumber(in: ["HALL 10"]) == nil)
        #expect(PlanPrintedText.boothNumber(in: ["STAGE 2", "A4"]) == "A4")
    }

    @Test("Unnamed boxes matching a tinted page background are dropped, while labeled booths and named boxes stay")
    func dropsUnnamedTintedBackgroundBoxes() async throws {
        let context = try #require(CGContext(
            data: nil, width: 320, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 210 / 255, green: 255 / 255, blue: 248 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 22, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "VIP ROOM", attributes: attrs))
        context.textPosition = CGPoint(x: 185, y: 72)
        CTLineDraw(line, context)
        let page = try #require(context.makeImage())

        let background = PlanPrintedText.pageBackgroundRGB(of: page)
        #expect(abs(background[0] - 210) <= 2)
        #expect(abs(background[1] - 255) <= 2)
        #expect(abs(background[2] - 248) <= 2)

        let items = [
            DetectedItem(cls: "MALAYSIA", box: [20, 20, 100, 100], legendRgb: [210, 255, 248]),
            DetectedItem(cls: "MALAYSIA", box: [20, 20, 50, 50], id: "L01", legendRgb: [210, 255, 248]),
            DetectedItem(cls: "MALAYSIA", box: [170, 30, 140, 100], legendRgb: [210, 255, 248])
        ]
        let kept = await PlanPrintedText.keepingNamedPaperWhiteBoxes(
            items, classNames: ["MALAYSIA", "VIP ROOM"], on: page
        )

        #expect(kept.count == 2)
        #expect(kept.contains { $0.id == "L01" && $0.cls == "MALAYSIA" })
        #expect(kept.contains { $0.cls == "VIP ROOM" })
    }

    @Test("PrintedTextIndex groups same-baseline words and ignores words outside the box")
    func indexesEmbeddedTextLines() {
        let index = PrintedTextIndex(runs: [
            PrintedTextRun(text: "BOOTH", box: [25, 10, 20, 8]),
            PrintedTextRun(text: "DOORPRIZE", box: [5, 10, 18, 8]),
            PrintedTextRun(text: "A12", box: [10, 26, 15, 8]),
            PrintedTextRun(text: "OUTSIDE", box: [200, 200, 20, 8])
        ])

        #expect(index.lines(in: [0, 0, 60, 40]) == ["DOORPRIZE BOOTH", "A12"])
    }

    @Test("Descriptive fixture titles inside booth-colored boxes are extracted while class names stay nil")
    func extractsFixtureTitle() {
        #expect(PlanPrintedText.fixtureTitle(in: ["DOORPRIZE", "BOOTH"], excludingClass: "Booth J") == "Doorprize")
        #expect(PlanPrintedText.fixtureTitle(in: ["SPONSOR", "BOOTH"], excludingClass: "SPONSOR BOOTH") == nil)
        #expect(PlanPrintedText.fixtureTitle(in: ["HALL 9"], excludingClass: "SPONSOR BOOTH") == nil)
        #expect(PlanPrintedText.fixtureTitle(in: ["Mosa"], excludingClass: "JAPAN") == nil)
        #expect(PlanPrintedText.fixtureTitle(in: ["Мosа"], excludingClass: "JAPAN") == nil)
    }

    @Test("Embedded PDF text fixes OCR booth IDs and demotes titled non-booth boxes")
    func numbersAndDemotesUsingEmbeddedText() async throws {
        let blankPage = try #require(CGContext(
            data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage())
        let runs = [
            PrintedTextRun(text: "R08", box: [15, 15, 15, 10]),
            PrintedTextRun(text: "DOORPRIZE", box: [65, 12, 30, 10]),
            PrintedTextRun(text: "BOOTH", box: [65, 24, 25, 10])
        ]
        let items = [
            DetectedItem(cls: "INDONESIA", box: [10, 10, 30, 30], id: "RU8"),
            DetectedItem(cls: "INDONESIA", box: [10, 50, 30, 30], id: "A01"),
            DetectedItem(cls: "Booth J", box: [60, 10, 40, 30])
        ]

        let updated = await PlanPrintedText.numberingBooths(items, on: blankPage, textRuns: runs)

        #expect(updated[0].id == "R08")
        #expect(updated[2].cls == "Doorprize")
        #expect(updated[2].id == nil)
    }

    @Test("Untyped booth-sized objects printing a known prefix ID are recovered as booths")
    func recoversBoothFromUntypedObject() async throws {
        let blankPage = try #require(CGContext(
            data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage())
        let runs = [PrintedTextRun(text: "M3", box: [70, 20, 14, 10])]
        let items = [
            DetectedItem(cls: "Booth M", box: [10, 10, 30, 30], id: "M2", legendRgb: [255, 255, 255]),
            DetectedItem(cls: "object", box: [60, 10, 30, 30])
        ]

        let recovered = await PlanPrintedText.recoveringObjectBooths(items, on: blankPage, textRuns: runs)

        #expect(recovered[1].cls == "Booth M")
        #expect(recovered[1].id == "M3")
        #expect(recovered[1].legendRgb == [255, 255, 255])
    }
}
