import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Reads the text printed inside boxes of a plan. The extractor tells classes apart by colour, so classes with
/// the same swatch come back as one. It also reads no scale and no booth number without a letter in front.
/// The words printed in the boxes settle all three.
enum PlanPrintedText {
    private static let orientations: [CGImagePropertyOrientation] = [.up, .down, .left, .right]
    private static let maxSizedBoxes = 8
    private static let sampledBooths = 16
    /// How far around a booth its side label is looked for, in booth sides.
    private static let sideLabelReach = 0.6
    private static let paperWhite = 250
    private static let backgroundTolerance = 15
    private static let backgroundSampleSize = 128
    private static let gateWord = "gate"
    private static let titlePrefixes: Set<String> = [
        "HALL", "FLOOR", "LEVEL", "GATE", "EXIT", "ENTRANCE", "DOOR", "ZONE", "STAGE", "ROOM", "AREA"
    ]

    /// A legend class drawn as an outline has a swatch matching the page background, so the extractor gives it every
    /// empty outlined region of the plan: rooms, stairs, voids. A box of such a class is kept only when it prints
    /// the name of a legend class, and takes that name. Booths are left alone, because an ID already tells them apart.
    static func keepingNamedPaperWhiteBoxes(
        _ items: [DetectedItem],
        classNames: [String],
        on page: CGImage
    ) async -> [DetectedItem] {
        let background = pageBackgroundRGB(of: page)
        var result: [DetectedItem] = []
        for var item in items {
            guard isPageBackground(item, background: background), !item.isBooth else {
                result.append(item)
                continue
            }
            let words = await words(in: item.box, on: page) { className(printedIn: $0, among: classNames) != nil }
            guard let name = className(printedIn: words, among: classNames) else { continue }
            item.cls = name
            result.append(item)
        }
        return result
    }

    /// The extractor reads booth IDs that start with letters. Plans that print bare numbers come back without IDs,
    /// so the number printed in each such booth is read here.
    static func numberingBooths(_ items: [DetectedItem], on page: CGImage) async -> [DetectedItem] {
        let boothClasses = DetectedPlan.boothClasses(of: items)
        var result = items
        for index in items.indices where items[index].validBoothID == nil && boothClasses.contains(items[index].cls) {
            let words = await words(in: items[index].box, on: page) { boothNumber(in: $0) != nil }
            result[index].id = boothNumber(in: words)
        }
        return result
    }

    /// A legend class called gate is drawn as a bar that the extractor returns nothing for. The word GATE printed
    /// beside the bar marks where it is, so a gate is placed on each such word, as long as the word is.
    static func addingPrintedGates(
        _ items: [DetectedItem],
        classNames: [String],
        on page: CGImage
    ) async -> [DetectedItem] {
        guard classNames.contains(where: { letters(of: $0).contains(gateWord) }) else { return items }
        let request = textRequest()
        guard let observations = try? await request.perform(on: page) else { return items }
        let width = Double(page.width)
        let height = Double(page.height)
        let gates = observations.filter { letters(of: $0.transcript) == gateWord }.map { observation in
            // Vision measures from the bottom left in fractions of the page.
            let box = observation.boundingBox.cgRect
            return DetectedItem(
                cls: "gate",
                box: [box.minX * width, (1 - box.maxY) * height, box.width * width, box.height * height]
            )
        }
        return items + gates
    }

    /// The longest class name the words spell out, ignoring case, spaces and line breaks.
    static func className(printedIn words: [String], among classNames: [String]) -> String? {
        let printed = letters(of: words.joined())
        return classNames
            .filter { !letters(of: $0).isEmpty && printed.contains(letters(of: $0)) }
            .max { letters(of: $0).count < letters(of: $1).count }
    }

    /// The first word that is a booth label (up to three prefix letters, 1 to 3 digits, optional trailing letter),
    /// skipping bare numbers that follow room/hall title words like "HALL 9".
    static func boothNumber(in words: [String]) -> String? {
        for line in words {
            let tokens = line.split(whereSeparator: \.isWhitespace).map { String($0).uppercased() }
            for (index, token) in tokens.enumerated() {
                guard token.wholeMatch(of: #/[A-Z]{0,3}[0-9]{1,3}[A-Z]?/#) != nil else { continue }
                if token.allSatisfy(\.isNumber), index > 0, titlePrefixes.contains(tokens[index - 1]) {
                    continue
                }
                return token
            }
        }
        return nil
    }

    /// Median RGB of the outer border pixels of the page, falling back to paper white when sampling fails.
    static func pageBackgroundRGB(of page: CGImage) -> [Int] {
        let width = max(1, min(page.width, backgroundSampleSize))
        let height = max(1, min(page.height, backgroundSampleSize))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(page, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return [255, 255, 255] }
        var reds: [Int] = [], greens: [Int] = [], blues: [Int] = []
        for row in 0..<height {
            for column in 0..<width where column == 0 || column == width - 1 || row == 0 || row == height - 1 {
                let offset = (row * width + column) * 4
                let alpha = Int(pixels[offset + 3])
                guard alpha > 0 else { continue }
                reds.append(min(255, Int(pixels[offset]) * 255 / alpha))
                greens.append(min(255, Int(pixels[offset + 1]) * 255 / alpha))
                blues.append(min(255, Int(pixels[offset + 2]) * 255 / alpha))
            }
        }
        guard !reds.isEmpty else { return [255, 255, 255] }
        return [reds.sorted()[reds.count / 2], greens.sorted()[greens.count / 2], blues.sorted()[blues.count / 2]]
    }

    static func isPageBackground(_ item: DetectedItem, background: [Int]) -> Bool {
        guard item.legendRgb.count == 3 else { return false }
        if item.legendRgb.allSatisfy({ $0 >= paperWhite }) { return true }
        guard background.count == 3 else { return false }
        return zip(item.legendRgb, background).allSatisfy { abs($0 - $1) <= backgroundTolerance }
    }

    private static func letters(of text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Pixels per metre from boxes that print their size, such as "6 x 12 m" on a stage, else from classes whose
    /// legend name prints one, else from the side printed beside the booths.
    static func pixelsPerMetre(from items: [DetectedItem], on page: CGImage) async -> Double? {
        let unsized = items.filter { item in
            !item.isBooth && !DetectedPlan.structuralClasses.contains(item.cls.lowercased())
        }
        let candidates = unsized.sorted { area(of: $0) > area(of: $1) }.prefix(maxSizedBoxes)
        var printedBoxes: [(box: [Double], printed: PrintedSize)] = []
        for item in candidates {
            func size(in words: [String]) -> PrintedSize? { PrintedScale.size(in: words.joined(separator: " ")) }
            let words = await words(in: item.box, on: page) { size(in: $0) != nil }
            if let printed = size(in: words) { printedBoxes.append((item.box, printed)) }
        }
        if let scale = PrintedScale.pixelsPerMetre(from: printedBoxes)
            ?? PrintedScale.pixelsPerMetre(from: boxesSizedByClassName(items)) {
            return scale
        }
        return await pixelsPerMetreFromBoothSides(items, on: page)
    }

    /// Some plans print no box size but print a side such as "3 m" beside each booth. The side printed most often
    /// around a sample of booths is taken as the side of the median booth. The labels are too small to read on the
    /// whole page, so each sampled booth is read on its own.
    private static func pixelsPerMetreFromBoothSides(_ items: [DetectedItem], on page: CGImage) async -> Double? {
        let booths = items.filter(\.isBooth)
        let sides = booths.map { ($0.box[2] + $0.box[3]) / 2 }.sorted()
        guard !sides.isEmpty else { return nil }
        let medianSide = sides[sides.count / 2]
        let reach = medianSide * sideLabelReach
        var printed: [Double] = []
        for index in stride(from: 0, to: booths.count, by: max(1, booths.count / sampledBooths)) {
            let box = booths[index].box
            let around = [box[0] - reach, box[1] - reach, box[2] + 2 * reach, box[3] + 2 * reach]
            let found = await words(in: around, on: page) { lines in
                lines.contains { PrintedScale.length(in: $0) != nil }
            }
            printed += found.compactMap(PrintedScale.length(in:))
        }
        return PrintedScale.mostPrinted(printed).map { medianSide / $0 }
    }

    /// A legend class such as "Booth, goods (3 x 2 m)" prints the size of every box of the class.
    private static func boxesSizedByClassName(_ items: [DetectedItem]) -> [(box: [Double], printed: PrintedSize)] {
        items.compactMap { item in PrintedScale.size(in: item.cls).map { (item.box, $0) } }
    }

    private static func area(of item: DetectedItem) -> Double {
        item.box[2] * item.box[3]
    }

    private static func textRequest() -> RecognizeTextRequest {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = [Locale.Language(identifier: "en-US")]
        return request
    }

    /// Tries the page upright, then turned, and stops at the first turn whose words are `enough`.
    private static func words(
        in box: [Double],
        on page: CGImage,
        until enough: ([String]) -> Bool
    ) async -> [String] {
        let bounds = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let padded = CGRect(x: box[0], y: box[1], width: box[2], height: box[3]).insetBy(dx: -3, dy: -3)
        let rect = padded.intersection(bounds)
        guard !rect.isEmpty, let crop = page.cropping(to: rect.integral) else { return [] }
        let request = textRequest()
        var found: [String] = []
        for orientation in orientations {
            guard let observations = try? await request.perform(on: crop, orientation: orientation) else { continue }
            found += observations.map(\.transcript)
            if enough(found) { break }
        }
        return found
    }
}
