import Foundation

public struct WordError: Codable, Equatable, Sendable {
    public let substitutions: Int
    public let deletions: Int
    public let insertions: Int
    public let referenceWords: Int
    public let rate: Double?
}

public struct DiarizationError: Codable, Equatable, Sendable {
    public let missedMs: Int
    public let falseAlarmMs: Int
    public let confusionMs: Int
    public let referenceSpeakerMs: Int
    public let rate: Double?
    public let referenceOverlapMs: Int
    public let predictionOverlapMs: Int
    public let sharedOverlapMs: Int
    public let overlapPrecision: Double?
    public let overlapRecall: Double?
}

public enum Evaluation {
    public static func wordError(reference: String, prediction: String, fillerAware: Bool = true) -> WordError {
        func tokens(_ text: String) -> [String] {
            let values = BehaviorAnalysis.words(text)
            return fillerAware ? values : values.filter { !["um", "uh", "erm", "hmm"].contains($0) }
        }
        struct Edits {
            var s = 0, d = 0, i = 0
            var total: Int { s + d + i }
        }
        let gold = tokens(reference), found = tokens(prediction)
        var previous = (0...found.count).map { Edits(i: $0) }
        for (row, expected) in gold.enumerated() {
            var next = [Edits(d: row + 1)]
            for (column, actual) in found.enumerated() {
                var replace = previous[column]
                if expected != actual { replace.s += 1 }
                var delete = previous[column + 1]; delete.d += 1
                var insert = next[column]; insert.i += 1
                next.append([replace, delete, insert].min(by: { $0.total < $1.total })!)
            }
            previous = next
        }
        let error = previous[found.count]
        return WordError(substitutions: error.s, deletions: error.d, insertions: error.i, referenceWords: gold.count,
                         rate: gold.isEmpty ? nil : Double(error.total) / Double(gold.count))
    }

    public static func diarizationError(reference: [SpeakerInterval],
                                        prediction: [SpeakerInterval]) throws -> DiarizationError {
        let gold = SpeakerTimeline(reference).speakers
        let found = SpeakerTimeline(prediction).speakers
        let g = gold.keys.sorted().map { gold[$0]! }
        let h = found.keys.sorted().map { found[$0]! }
        let all = (g + h).flatMap { $0 }
        let boundaries = Set(all.flatMap { [$0.startMs, $0.endMs] }).sorted()
        var missed = 0, falseAlarm = 0, comparable = 0, denominator = 0
        var referenceOverlap = 0, predictionOverlap = 0, sharedOverlap = 0
        var agreement = Array(repeating: Array(repeating: 0, count: h.count), count: g.count)
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            let actual = g.indices.filter { index in g[index].contains { $0.startMs <= start && $0.endMs > start } }
            let hypothesis = h.indices.filter { index in h[index].contains { $0.startMs <= start && $0.endMs > start } }
            let span = end - start
            denominator += actual.count * span
            missed += max(0, actual.count - hypothesis.count) * span
            falseAlarm += max(0, hypothesis.count - actual.count) * span
            comparable += min(actual.count, hypothesis.count) * span
            if actual.count > 1 { referenceOverlap += span }
            if hypothesis.count > 1 { predictionOverlap += span }
            if actual.count > 1 && hypothesis.count > 1 { sharedOverlap += span }
            for r in actual { for p in hypothesis { agreement[r][p] += span } }
        }
        let confusion = comparable - maximumSpeakerAgreement(agreement)
        func divide(_ a: Int, _ b: Int) -> Double? { b > 0 ? Double(a) / Double(b) : nil }
        return DiarizationError(missedMs: missed, falseAlarmMs: falseAlarm, confusionMs: confusion,
            referenceSpeakerMs: denominator, rate: divide(missed + falseAlarm + confusion, denominator),
            referenceOverlapMs: referenceOverlap, predictionOverlapMs: predictionOverlap, sharedOverlapMs: sharedOverlap,
            overlapPrecision: divide(sharedOverlap, predictionOverlap), overlapRecall: divide(sharedOverlap, referenceOverlap))
    }

    private static func maximumSpeakerAgreement(_ agreement: [[Int]]) -> Int {
        guard let columns = agreement.first?.count, columns > 0 else { return 0 }
        let weights = agreement.count <= columns
            ? agreement
            : (0..<columns).map { column in agreement.map { $0[column] } }
        let rows = weights.count
        let width = weights[0].count
        // Rectangular Hungarian assignment; column zero is the augmenting-path sentinel.
        var rowPotential = Array(repeating: 0, count: rows + 1)
        var columnPotential = Array(repeating: 0, count: width + 1)
        var matched = Array(repeating: 0, count: width + 1)
        for row in 1...rows {
            matched[0] = row
            var previous = Array(repeating: 0, count: width + 1)
            var distance = Array(repeating: Int.max, count: width + 1)
            var visited = Array(repeating: false, count: width + 1)
            var column = 0
            repeat {
                visited[column] = true
                let currentRow = matched[column]
                var nextColumn = 0
                var delta = Int.max
                for candidate in 1...width where !visited[candidate] {
                    let cost = -weights[currentRow - 1][candidate - 1] - rowPotential[currentRow]
                        - columnPotential[candidate]
                    if cost < distance[candidate] {
                        distance[candidate] = cost
                        previous[candidate] = column
                    }
                    if distance[candidate] < delta {
                        delta = distance[candidate]
                        nextColumn = candidate
                    }
                }
                for candidate in 0...width {
                    if visited[candidate] {
                        rowPotential[matched[candidate]] += delta
                        columnPotential[candidate] -= delta
                    } else {
                        distance[candidate] -= delta
                    }
                }
                column = nextColumn
            } while matched[column] != 0
            repeat {
                let predecessor = previous[column]
                matched[column] = matched[predecessor]
                column = predecessor
            } while column != 0
        }
        return (1...width).reduce(0) { total, column in
            let row = matched[column]
            return total + (row == 0 ? 0 : weights[row - 1][column - 1])
        }
    }
}
