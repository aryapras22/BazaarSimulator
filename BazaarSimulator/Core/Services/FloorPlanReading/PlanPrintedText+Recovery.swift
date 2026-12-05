import CoreGraphics
import Foundation

extension PlanPrintedText {
    private static let titlePrefixes: Set<String> = [
        "HALL", "FLOOR", "LEVEL", "GATE", "EXIT", "ENTRANCE", "DOOR", "ZONE", "STAGE", "ROOM", "AREA"
    ]

    private static let cyrillicLookalikes: [Character: Character] = [
        "\u{0410}": "A", "\u{0412}": "B", "\u{0421}": "C", "\u{0415}": "E",
        "\u{041D}": "H", "\u{041A}": "K", "\u{041C}": "M", "\u{041E}": "O",
        "\u{0420}": "P", "\u{0422}": "T", "\u{0425}": "X", "\u{0406}": "I", "\u{0417}": "3"
    ]

    private static func foldLookalikes(_ text: String) -> String {
        String(text.map { cyrillicLookalikes[$0] ?? $0 })
    }

    /// Every word that is a booth label (up to three prefix letters, 1 to 3 digits, optional trailing letter),
    /// skipping bare numbers that follow room/hall title words like "HALL 9".
    static func boothNumbers(in words: [String]) -> [String] {
        var found: [String] = []
        for line in words {
            let tokens = line.split(whereSeparator: \.isWhitespace).map {
                foldLookalikes(String($0).uppercased())
            }
            for (index, token) in tokens.enumerated() {
                guard token.wholeMatch(of: #/[A-Z]{0,3}[0-9]{1,3}[A-Z]?/#) != nil else { continue }
                if token.allSatisfy(\.isNumber), index > 0, titlePrefixes.contains(tokens[index - 1]) {
                    continue
                }
                found.append(token)
            }
        }
        return found
    }

    /// The first word that is a booth label, skipping bare numbers that follow room/hall title words.
    static func boothNumber(in words: [String]) -> String? {
        boothNumbers(in: words).first
    }

    /// A descriptive fixture title inside a booth-colored box (such as "DOORPRIZE BOOTH" in "Booth J") that does
    /// not just repeat the legend class name (such as "SPONSOR BOOTH").
    static func fixtureTitle(in words: [String], excludingClass className: String) -> String? {
        let classWords = Set(
            className.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        )
        let rawTokens = words
            .flatMap { $0.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init) }
        let hasBoothWord = rawTokens.contains("BOOTH")
        let tokens = rawTokens.filter {
            $0.count >= 4 && $0.allSatisfy { $0.isASCII && $0.isLetter }
                && $0 != "BOOTH" && !classWords.contains($0) && !titlePrefixes.contains($0)
        }
        guard hasBoothWord ? !tokens.isEmpty : tokens.count >= 2 else { return nil }
        return tokens.map { $0.prefix(1) + $0.dropFirst().lowercased() }.joined(separator: " ")
    }

    /// Promotes booth-sized untyped `"object"` detections whose printed label matches a known booth ID prefix.
    static func recoveringObjectBooths(
        _ items: [DetectedItem],
        on page: CGImage,
        textRuns: [PrintedTextRun] = []
    ) async -> [DetectedItem] {
        let booths = items.filter(\.isBooth)
        let shorts = booths.map { min($0.box[2], $0.box[3]) }.sorted()
        let longs = booths.map { max($0.box[2], $0.box[3]) }.sorted()
        guard !shorts.isEmpty else { return items }
        let medianShort = shorts[shorts.count / 2]
        let medianLong = longs[longs.count / 2]
        guard medianShort > 0, medianLong > 0 else { return items }

        let prefixStyles = dominantPrefixStyles(in: booths)
        guard !prefixStyles.isEmpty else { return items }
        var claimedIDs = Set(items.compactMap(\.validBoothID))
        let candidates = items.indices.filter { index in
            let item = items[index]
            guard item.cls == "object", item.kind == nil, item.id == nil, item.box.count == 4 else { return false }
            let short = min(item.box[2], item.box[3])
            let long = max(item.box[2], item.box[3])
            return short >= 0.6 * medianShort && short <= 1.6 * medianShort
                && long >= 0.6 * medianLong && long <= 1.6 * medianLong
        }
        let textIndex = PrintedTextIndex(runs: textRuns)
        let reads = await parallelMap(candidates) { index -> (Int, String)? in
            let found = await words(in: items[index].box, on: page, textIndex: textIndex) {
                boothNumber(in: $0) != nil
            }
            let distinct = Set(boothNumbers(in: found))
            guard distinct.count == 1, let candidateID = distinct.first else { return nil }
            return (index, candidateID)
        }.compactMap { $0 }
        var result = items
        for (index, candidateID) in reads {
            guard let match = candidateID.wholeMatch(of: #/([A-Z]{1,3})[0-9]{1,3}[A-Z]?/#),
                  let style = prefixStyles[String(match.1)],
                  !claimedIDs.contains(candidateID) else { continue }
            claimedIDs.insert(candidateID)
            result[index].cls = style.cls
            result[index].legendRgb = style.rgb
            result[index].id = candidateID
        }
        return result
    }

    private static func dominantPrefixStyles(in booths: [DetectedItem]) -> [String: (cls: String, rgb: [Int])] {
        var counts: [String: [String: (count: Int, rgb: [Int])]] = [:]
        for booth in booths {
            guard let id = booth.validBoothID,
                  let match = id.wholeMatch(of: #/([A-Z]{1,3})[0-9]{1,3}[A-Z]?/#) else { continue }
            let prefix = String(match.1)
            let existing = counts[prefix, default: [:]][booth.cls]?.count ?? 0
            counts[prefix, default: [:]][booth.cls] = (existing + 1, booth.legendRgb)
        }
        var result: [String: (cls: String, rgb: [Int])] = [:]
        for (prefix, styles) in counts {
            if let best = styles.max(by: { $0.value.count < $1.value.count }) {
                result[prefix] = (best.key, best.value.rgb)
            }
        }
        return result
    }
}
