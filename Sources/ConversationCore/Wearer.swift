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

/// Session-level, closed-set wearer decision.
///
/// A fixed cosine threshold per window does not transfer between recordings: everyone in one
/// room shares the microphone and acoustics, so other speakers' scores rise toward the wearer's.
/// The standard answer from NIST SRE "summed-channel" conditions is to diarize first, score each
/// cluster, and decide per cluster. That is what this does:
/// 1. Each diarized speaker gets a centroid from its clean (single-speaker) speech.
/// 2. At most one speaker is the wearer: the best centroid must clear an absolute floor, beat the
///    runner-up by a margin, and have enough clean speech. Otherwise the whole session abstains.
/// 3. A window is the wearer's only if it lies in that speaker's clean speech and is closer to
///    the template than to every other speaker's centroid by a margin.
/// The thresholds are starting hypotheses. Calibrate them on several recordings before relying on
/// them (see docs/RESEARCH.md).
public enum WearerSession {
    public struct Config: Codable, Sendable, Equatable {
        /// Cosine floor for the chosen speaker's centroid against the template.
        public var clusterFloor = 0.75
        /// Required lead of the best centroid over the runner-up.
        public var clusterMargin = 0.05
        /// Clean speech the chosen speaker needs before a session decision is made.
        public var minimumCleanMs = 8_000
        /// Below this best-centroid score the wearer is judged absent.
        public var absentBelow = 0.60
        /// Required lead of template similarity over the best competing speaker centroid.
        public var windowMargin = 0.05
        /// Per-window cosine floor against the template.
        public var windowFloor = 0.70
        public init() {}
    }

    public struct Speaker: Sendable, Equatable {
        public let speakerId: String
        public let centroid: [Double]
        public let cleanMs: Int
        public init(speakerId: String, centroid: [Double], cleanMs: Int) {
            self.speakerId = speakerId; self.centroid = centroid; self.cleanMs = cleanMs
        }
    }

    public enum Decision: Codable, Sendable, Equatable {
        case wearer(speakerId: String, score: Double, margin: Double)
        case absent(bestScore: Double?)
        case abstain(reason: String)
        /// The best-matching speaker is above the floor but has too little clean (solo) speech yet.
        case needsMoreSpeech(speakerId: String, cleanMs: Int, requiredMs: Int)

        public var wearerSpeakerId: String? {
            if case .wearer(let id, _, _) = self { return id }
            return nil
        }

        /// User-facing text, e.g. "Need 5 more seconds of your voice".
        public var summary: String {
            switch self {
            case .wearer(let id, let score, let margin):
                return "\(id) · cosine \(String(format: "%.2f", score)), lead \(String(format: "%.2f", margin))"
            case .absent(let best):
                return "Wearer absent" + (best.map { " · best \(String(format: "%.2f", $0))" } ?? "")
            case .abstain(let reason):
                return "Abstained · \(reason)"
            case .needsMoreSpeech(_, let clean, let required):
                let missing = Int((Double(required - clean) / 1_000).rounded(.up))
                return "Need \(missing) more second\(missing == 1 ? "" : "s") of your voice (\(String(format: "%.1f", Double(clean) / 1_000)) s of clear solo speech so far, \(required / 1_000) s needed)"
            }
        }
    }

    /// Mean of normalized vectors, re-normalized. Nil if any vector is unusable.
    public static func centroid(_ vectors: [[Double]]) -> [Double]? {
        let units = vectors.compactMap(unit)
        guard !units.isEmpty, units.count == vectors.count, let first = units.first,
              units.allSatisfy({ $0.count == first.count }) else { return nil }
        return unit(first.indices.map { i in units.reduce(0) { $0 + $1[i] } })
    }

    /// Optional global-mean centering (WeSpeaker scoring recipe). Pass a mean estimated on public
    /// speech from many speakers; without one, vectors are only normalized.
    public static func centered(_ vector: [Double], mean: [Double]?) -> [Double]? {
        guard let mean else { return unit(vector) }
        guard mean.count == vector.count else { return nil }
        return unit(zip(vector, mean).map { $0 - $1 })
    }

    public static func cosine(_ a: [Double], _ b: [Double]) -> Double? {
        guard let a = unit(a), let b = unit(b), a.count == b.count else { return nil }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    public static func decideSession(template: [Double], speakers: [Speaker], config: Config = Config()) -> Decision {
        let scored = speakers.compactMap { s in cosine(template, s.centroid).map { (s, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.speakerId < $1.0.speakerId }
        guard let best = scored.first else { return .abstain(reason: "no speaker centroids") }
        if best.1 < config.absentBelow { return .absent(bestScore: best.1) }
        guard best.1 >= config.clusterFloor else { return .abstain(reason: "best centroid score below floor") }
        // Only a plausible wearer is worth asking for more speech; checked after the floor.
        guard best.0.cleanMs >= config.minimumCleanMs else {
            return .needsMoreSpeech(speakerId: best.0.speakerId, cleanMs: best.0.cleanMs, requiredMs: config.minimumCleanMs)
        }
        let margin = scored.count > 1 ? best.1 - scored[1].1 : 1
        guard margin >= config.clusterMargin else {
            return .abstain(reason: "two speakers are similarly close to the template")
        }
        return .wearer(speakerId: best.0.speakerId, score: best.1, margin: margin)
    }

    /// Window decision given the session decision. `windowSpeakerId` is the only speaker active in
    /// the window (nil when overlapped or unattributed).
    public static func decideWindow(_ vector: [Double]?, template: [Double], windowSpeakerId: String?,
                                    session: Decision, speakers: [Speaker], durationMs: Int,
                                    config: Config = Config()) -> WearerDecision {
        guard durationMs >= WearerMatch.minimumWindowMs, let windowSpeakerId,
              let vector, let score = cosine(vector, template) else { return .abstain }
        switch session {
        case .absent: return .unknown
        case .abstain, .needsMoreSpeech: return .abstain
        case .wearer(let wearerId, _, _):
            guard windowSpeakerId == wearerId else { return .unknown }
            let competitor = speakers.filter { $0.speakerId != wearerId }
                .compactMap { cosine(vector, $0.centroid) }.max()
            let lead = competitor.map { score - $0 } ?? 1
            return score >= config.windowFloor && lead >= config.windowMargin ? .wearer : .abstain
        }
    }

    private static func unit(_ v: [Double]) -> [Double]? {
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        guard n.isFinite, n > 0, v.allSatisfy(\.isFinite) else { return nil }
        return v.map { $0 / n }
    }
}
