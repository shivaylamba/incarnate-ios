import Foundation

public enum WearerDecision: String, Codable, Sendable {
    case wearer, unknown, abstain
}

public enum WearerMatch {
    public static let threshold = 0.90
    public static let unknownBelow = 0.75
    public static let minimumWindowMs = 3_000

    public static func template(_ vectors: [[Double]]) -> [Double]? {
        let units = vectors.compactMap(normalized)
        guard units.count == vectors.count, units.count >= 3, let first = units.first,
              units.allSatisfy({ $0.count == first.count }) else { return nil }
        return normalized(first.indices.map { index in units.reduce(0) { $0 + $1[index] } })
    }

    public static func decide(_ vector: [Double]?, template: [Double], durationMs: Int, overlap: Bool) -> WearerDecision {
        guard !overlap, durationMs >= minimumWindowMs,
              let vector, let lhs = normalized(vector), let rhs = normalized(template),
              lhs.count == rhs.count else { return .abstain }
        let score = zip(lhs, rhs).reduce(0) { $0 + $1.0 * $1.1 }
        if score >= threshold { return .wearer }
        if score < unknownBelow { return .unknown }
        return .abstain
    }

    private static func normalized(_ vector: [Double]) -> [Double]? {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0 else { return nil }
        return vector.map { $0 / norm }
    }
}

public struct WearerWindow: Codable, Sendable, Identifiable {
    public var id: Int { startMs }
    public let startMs: Int
    public let endMs: Int
    public let decision: WearerDecision

    public init(startMs: Int, endMs: Int, decision: WearerDecision) {
        self.startMs = startMs; self.endMs = endMs; self.decision = decision
    }
}
