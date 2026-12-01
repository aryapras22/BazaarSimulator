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
}
