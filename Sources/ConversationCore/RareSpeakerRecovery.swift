import Foundation

/// Recovers a speaker that clustering absorbed into another one.
///
/// Observed: a three-person conversation came back as two speakers because the third person spoke
/// rarely. In VBx (pyannote Community-1, FluidAudio) a speaker with little clean speech gets a tiny
/// mixture weight and is pruned, so its turns go to the nearest large cluster. Those turns then sit far
/// from that cluster's voice centroid.
///
/// Method: embed every turn of at least `minimumTurnMs`; for each, compute each speaker's centroid
/// without the turn itself (leave-one-out, so a rare speaker's own turns do not pull the centroid).
/// A turn below `outlierCeiling` cosine to every centroid is an outlier. Outliers that agree with each
/// other (cosine at least `groupFloor` to their group's centroid) and add up to `minimumGroupTurns`
/// turns and `minimumGroupMs` of speech become a new speaker. Thresholds are starting points for the
/// on-device sweep (self-test `-SelfTestDiarizationSweep`), not calibrated values.
public enum RareSpeakerRecovery {
    public struct Config: Sendable, Codable {
        public var outlierCeiling = 0.45
        public var groupFloor = 0.55
        public var minimumTurnMs = 1_500
        public var minimumGroupTurns = 2
        public var minimumGroupMs = 2_500
        public init() {}
    }

    public struct Turn: Sendable {
        public let span: MillisecondSpan
        public let speakerId: String
        public let vector: [Double]?
        public init(span: MillisecondSpan, speakerId: String, vector: [Double]?) {
            self.span = span; self.speakerId = speakerId; self.vector = vector
        }
    }

    public struct Result: Sendable {
        public let intervals: [SpeakerInterval]
        /// New speaker labels created, with the turns moved to each.
        public let recovered: [String: [MillisecondSpan]]
    }

    /// Turns are maximal stretches of one speaker's activity (the union of that speaker's intervals).
    public static func turns(_ intervals: [SpeakerInterval]) -> [(span: MillisecondSpan, speaker: String)] {
        SpeakerTimeline(intervals).speakers.flatMap { speaker, spans in spans.map { ($0, speaker) } }
            .sorted { $0.span.startMs < $1.span.startMs }
    }

    public static func recover(_ intervals: [SpeakerInterval], turns: [Turn], config: Config = Config()) -> Result {
        let embedded = turns.filter { $0.vector != nil && $0.span.length >= config.minimumTurnMs }
        let speakers = Set(embedded.map(\.speakerId))
        guard !embedded.isEmpty else { return Result(intervals: intervals, recovered: [:]) }
        // Per-speaker sums of unit vectors; a leave-one-out centroid is the sum minus the turn's own vector,
        // so the check is linear in the number of turns (an hour-long meeting has hundreds).
        func unit(_ v: [Double]) -> [Double]? {
            let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return norm > 0 && norm.isFinite ? v.map { $0 / norm } : nil
        }
        let units = embedded.map { $0.vector.flatMap(unit) }
        var sums: [String: [Double]] = [:], counts: [String: Int] = [:]
        for (turn, vector) in zip(embedded, units) {
            guard let vector else { continue }
            sums[turn.speakerId] = zip(sums[turn.speakerId] ?? Array(repeating: 0, count: vector.count), vector).map(+)
            counts[turn.speakerId, default: 0] += 1
        }
        var outliers: [Turn] = []
        for (turn, vector) in zip(embedded, units) {
            guard let vector else { continue }
            var best = -1.0
            for speaker in speakers {
                guard var sum = sums[speaker], sum.count == vector.count else { continue }
                if speaker == turn.speakerId {
                    guard counts[speaker, default: 0] > 1 else { continue }
                    sum = zip(sum, vector).map(-)
                }
                guard let score = WearerSession.cosine(vector, sum) else { continue }
                best = max(best, score)
            }
            if best < config.outlierCeiling { outliers.append(turn) }
        }
        // Greedy agglomeration of outliers by cosine to a running group centroid.
        var groups: [[Turn]] = []
        for turn in outliers.sorted(by: { $0.span.length > $1.span.length }) {
            guard let vector = turn.vector else { continue }
            let fit = groups.indices.compactMap { index -> (Int, Double)? in
                guard let centroid = WearerSession.centroid(groups[index].compactMap(\.vector)),
                      let score = WearerSession.cosine(vector, centroid) else { return nil }
                return (index, score)
            }.filter { $0.1 >= config.groupFloor }.max { $0.1 < $1.1 }
            if let fit { groups[fit.0].append(turn) } else { groups.append([turn]) }
        }
        let accepted = groups.filter { group in
            group.count >= config.minimumGroupTurns && group.reduce(0) { $0 + $1.span.length } >= config.minimumGroupMs
        }
        guard !accepted.isEmpty else { return Result(intervals: intervals, recovered: [:]) }
        let used = Set(intervals.map(\.speakerId))
        var next = (used.compactMap { Int($0.dropFirst()) }.max() ?? used.count) + 1
        var moves: [(MillisecondSpan, String, String)] = []   // span, from, to
        var recovered: [String: [MillisecondSpan]] = [:]
        for group in accepted {
            var label = "S\(next)"
            while used.contains(label) { next += 1; label = "S\(next)" }
            next += 1
            for turn in group { moves.append((turn.span, turn.speakerId, label)) }
            recovered[label] = group.map(\.span).sorted { $0.startMs < $1.startMs }
        }
        let relabelled = intervals.map { interval -> SpeakerInterval in
            guard let move = moves.first(where: { $0.1 == interval.speakerId && $0.0.startMs <= interval.startMs && interval.endMs <= $0.0.endMs })
            else { return interval }
            return SpeakerInterval(speakerId: move.2, startMs: interval.startMs, endMs: interval.endMs,
                                   timestampProvenance: "rare_speaker_recovery")
        }
        return Result(intervals: relabelled, recovered: recovered)
    }
}

/// Speaker-count accuracy against a reference: which reference speakers have no predicted speaker.
public struct SpeakerCoverage: Codable, Sendable, Equatable {
    public let referenceSpeakers: Int
    public let predictedSpeakers: Int
    /// Reference speakers with no predicted speaker covering at least half of their speech after a
    /// one-to-one mapping by overlap.
    public let missedSpeakers: [String]
    /// Predicted speakers mapped to no reference speaker (extra splits).
    public let extraSpeakers: [String]
    public let mapping: [String: String]

    public static func measure(reference: [SpeakerInterval], prediction: [SpeakerInterval]) -> SpeakerCoverage {
        let gold = SpeakerTimeline(reference).speakers, found = SpeakerTimeline(prediction).speakers
        var pairs: [(String, String, Int)] = []
        for (g, gSpans) in gold {
            for (p, pSpans) in found {
                let overlap = gSpans.reduce(0) { total, span in total + pSpans.compactMap { $0.intersection(span)?.length }.reduce(0, +) }
                if overlap > 0 { pairs.append((g, p, overlap)) }
            }
        }
        var mapping: [String: String] = [:], taken = Set<String>()
        for (g, p, _) in pairs.sorted(by: { $0.2 != $1.2 ? $0.2 > $1.2 : ($0.0, $0.1) < ($1.0, $1.1) })
        where mapping[g] == nil && !taken.contains(p) {
            mapping[g] = p; taken.insert(p)
        }
        let missed = gold.keys.filter { g in
            guard let p = mapping[g], let pSpans = found[p] else { return true }
            let total = gold[g]!.reduce(0) { $0 + $1.length }
            let covered = gold[g]!.reduce(0) { sum, span in sum + pSpans.compactMap { $0.intersection(span)?.length }.reduce(0, +) }
            return total == 0 || Double(covered) / Double(total) < 0.5
        }.sorted()
        return SpeakerCoverage(referenceSpeakers: gold.count, predictedSpeakers: found.count, missedSpeakers: missed,
                               extraSpeakers: found.keys.filter { !taken.contains($0) }.sorted(), mapping: mapping)
    }
}
