import Foundation

/// Word-level embedded text extracted from a vector PDF page, queried by box before falling back to Vision OCR.
struct PrintedTextIndex: Sendable {
    let runs: [PrintedTextRun]

    var isEmpty: Bool { runs.isEmpty }

    func lines(in box: [Double], pad: Double = 3) -> [String] {
        guard box.count == 4, !runs.isEmpty else { return [] }
        let minX = box[0] - pad
        let maxX = box[0] + box[2] + pad
        let minY = box[1] - pad
        let maxY = box[1] + box[3] + pad
        let inside = runs.filter { run in
            guard run.box.count == 4 else { return false }
            let centerX = run.box[0] + run.box[2] / 2
            let centerY = run.box[1] + run.box[3] / 2
            return centerX >= minX && centerX <= maxX && centerY >= minY && centerY <= maxY
        }
        guard !inside.isEmpty else { return [] }
        let sorted = inside.sorted {
            let firstY = $0.box[1] + $0.box[3] / 2
            let secondY = $1.box[1] + $1.box[3] / 2
            return abs(firstY - secondY) > 1 ? firstY < secondY : $0.box[0] < $1.box[0]
        }
        var grouped: [[PrintedTextRun]] = []
        for run in sorted {
            let runMidY = run.box[1] + run.box[3] / 2
            if let last = grouped.last?.first {
                let lastMidY = last.box[1] + last.box[3] / 2
                if abs(runMidY - lastMidY) <= max(run.box[3], last.box[3]) * 0.6 {
                    grouped[grouped.count - 1].append(run)
                    continue
                }
            }
            grouped.append([run])
        }
        return grouped.map { line in
            line.sorted { $0.box[0] < $1.box[0] }.map(\.text).joined(separator: " ")
        }
    }

    func gateItems() -> [DetectedItem] {
        runs.compactMap { run in
            let letters = run.text.lowercased().filter { $0.isLetter || $0.isNumber }
            return letters == "gate" ? DetectedItem(cls: "gate", box: run.box) : nil
        }
    }
}
