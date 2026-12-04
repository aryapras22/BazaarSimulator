import Foundation

/// What a floor plan reader found, in pixels of the page image.
/// Readers fill it, `ExtractedLayoutMapper` turns it into metres.
struct DetectedPlan: Sendable, Equatable, Codable {
    static let structuralClasses: Set<String> = [
        "wall", "door", "opening", "gate", "object", "pillar", "blocked", "entrance", "exit"
    ]

    var items: [DetectedItem]
    /// The scale read from sizes printed on the plan, when it prints any.
    var printedPixelsPerMetre: Double?

    /// Legend classes whose items are booths, inferred when at least half carry a valid booth ID.
    static func boothClasses(of items: [DetectedItem]) -> Set<String> {
        let candidates = items.filter { item in
            let lowered = item.cls.lowercased()
            return !structuralClasses.contains(lowered) && !ExtractedLayoutMapper.isHallClass(item.cls)
        }
        let grouped = Dictionary(grouping: candidates, by: \.cls)
        var result: Set<String> = []
        for (cls, group) in grouped {
            if cls.lowercased().contains("booth") {
                result.insert(cls)
                continue
            }
            let validCount = group.count { $0.validBoothID != nil }
            if validCount >= 2 && validCount * 2 >= group.count {
                result.insert(cls)
            }
        }
        return result
    }
}

struct DetectedItem: Sendable, Equatable, Codable {
    /// "Booth B" style names for booths, a legend label for other legend classes,
    /// otherwise wall, pillar, door, opening or object.
    var cls: String
    /// x, y, width, height.
    var box: [Double]
    var id: String?
    /// A slanted or straight wall as x0, y0, x1, y1.
    var segment: [Double]?
    /// Stroke thickness of a wall.
    var widthPx: Double?
    var kind: String?
    /// Legend colour of the class, 0 to 255. Booth classes are named after an ID prefix,
    /// so this ties them to a legend entry.
    var legendRgb: [Int] = []
    var chairs: Int?
    var symbolClass: String?

    /// Trimmed booth ID when it is ASCII alphanumeric (or `-`) with at least one digit, rejecting OCR noise.
    var validBoothID: String? {
        guard let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let isAllowed = trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        guard isAllowed, trimmed.contains(where: { $0.isASCII && $0.isNumber }) else { return nil }
        return trimmed
    }

    /// The extractor reads an ID only on a booth tile, so an ID marks a booth whatever its legend class is called.
    /// Plans that colour booths by country or zone have no class with "booth" in its name.
    var isBooth: Bool {
        validBoothID != nil || cls.lowercased().contains("booth")
    }
}
