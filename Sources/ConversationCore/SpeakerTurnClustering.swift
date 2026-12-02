import Foundation

public enum SpeakerTurnClustering {
    public static let maximumTurns = 64

    public static func labels(vectors: [[Double]], expectedSpeakers: Int? = nil) -> [Int]? {
        guard expectedSpeakers.map({ (2...6).contains($0) }) ?? true,
              ((expectedSpeakers ?? 2) * 2...maximumTurns).contains(vectors.count),
              let dimension = vectors.first?.count, dimension > 0 else { return nil }
        var units: [[Double]] = []
        for vector in vectors {
            guard vector.count == dimension else { return nil }
            let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
            guard norm.isFinite, norm > 0 else { return nil }
            units.append(vector.map { $0 / norm })
        }

        let similarity = units.map { lhs in units.map { rhs in
            zip(lhs, rhs).reduce(0) { $0 + $1.0 * $1.1 }
        } }
        var groups = units.indices.map { [$0] }
        var bestPartition: [[Int]]?
        var bestSeparation = 0.05
        while groups.count >= (expectedSpeakers ?? 2) {
            if (expectedSpeakers.map { groups.count == $0 } ?? (groups.count <= 6)),
               let separation = separation(groups, similarity), separation >= bestSeparation {
                bestPartition = groups
                bestSeparation = separation
            }
            if groups.count == (expectedSpeakers ?? 2) { break }
            var bestScore = -Double.infinity
            var best = (0, 1)
            for i in groups.indices {
                for j in (i + 1)..<groups.count {
                    let score = crossSimilarity(groups[i], groups[j], similarity).min()!
                    if score > bestScore { bestScore = score; best = (i, j) }
                }
            }
            groups[best.0] += groups.remove(at: best.1)
        }
        guard let bestPartition else { return nil }
        var labels = Array(repeating: 0, count: vectors.count)
        for (label, group) in bestPartition.enumerated() {
            for index in group { labels[index] = label + 1 }
        }
        return labels
    }

    private static func separation(_ groups: [[Int]], _ similarity: [[Double]]) -> Double? {
        guard groups.allSatisfy({ $0.count >= 2 }) else { return nil }
        var within = Double.infinity
        var between = -Double.infinity
        for (index, group) in groups.enumerated() {
            for i in group.indices {
                for j in (i + 1)..<group.count { within = min(within, similarity[group[i]][group[j]]) }
            }
            for next in groups.dropFirst(index + 1) {
                between = max(between, crossSimilarity(group, next, similarity).max()!)
            }
        }
        return within - between
    }

    private static func crossSimilarity(_ lhs: [Int], _ rhs: [Int], _ similarity: [[Double]]) -> [Double] {
        lhs.flatMap { i in rhs.map { similarity[i][$0] } }
    }
}
