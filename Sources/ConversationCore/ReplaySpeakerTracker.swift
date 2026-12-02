import Foundation

public struct ReplaySpeakerTracker: Sendable {
    private struct Track: Sendable {
        var centroid: [Double]?
        var previous: [MillisecondSpan] = []
        var lastSeenMs: Int
    }

    private var bank: [Int: Track] = [:]
    private var nextID = 1
    private var previousWindow: MillisecondSpan?
    private let maximumTracks = 12

    public init() {}

    public mutating func map(window: MillisecondSpan, intervals: [SpeakerInterval],
                             embeddings: [String: [Double]]) -> [SpeakerInterval] {
        let local = SpeakerTimeline(intervals).speakers
        let labels = local.keys.filter { local[$0]?.isEmpty == false }.sorted {
            (local[$0]?.first?.startMs ?? 0, $0) < (local[$1]?.first?.startMs ?? 0, $1)
        }
        let trackIDs = bank.keys.sorted()
        let sharedWindow = previousWindow?.intersection(window)
        let units = labels.map { embeddings[$0].flatMap(Self.unit) }
        let spans = labels.map { label in
            (local[label] ?? []).compactMap { MillisecondSpan($0.startMs + window.startMs, $0.endMs + window.startMs) }
        }
        let scores = labels.indices.map { row in
            trackIDs.map { id in
                guard let track = bank[id] else { return 0.0 }
                let temporal = sharedWindow.map { Self.temporalScore(spans[row], track.previous, in: $0) } ?? 0
                if temporal >= 0.65 { return 2 + temporal }
                guard let vector = units[row], let centroid = track.centroid, vector.count == centroid.count else { return 0 }
                if temporal < 0, sharedWindow != nil { return 0 }
                let cosine = zip(vector, centroid).reduce(0) { $0 + $1.0 * $1.1 }
                return max(0, cosine)
            }
        }.map { row in
            row.map { score in
                guard score < 2 else { return score }
                guard score >= 0.90, score == row.max() else { return 0 }
                if row.contains(where: { $0 >= 2 }) { return 0 }
                return row.filter { $0 > 0 && abs($0 - score) < 0.04 }.count == 1 ? score : 0
            }
        }
        let assignment = Self.assignment(scores, columns: trackIDs.count)
        for id in trackIDs { bank[id]?.previous = [] }
        var mapping: [String: Int] = [:]
        for row in labels.indices {
            let id = assignment[row].map { trackIDs[$0] } ?? nextID
            if assignment[row] == nil { nextID += 1 }
            mapping[labels[row]] = id
            var track = bank[id] ?? Track(centroid: nil, lastSeenMs: window.endMs)
            if let vector = units[row] {
                if let centroid = track.centroid, centroid.count == vector.count {
                    let similarity = zip(centroid, vector).reduce(0) { $0 + $1.0 * $1.1 }
                    if similarity >= 0.85 {
                        track.centroid = Self.unit(zip(centroid, vector).map { 0.8 * $0 + 0.2 * $1 })
                    }
                } else { track.centroid = vector }
            }
            track.previous = spans[row]
            track.lastSeenMs = window.endMs
            bank[id] = track
        }
        if bank.count > maximumTracks {
            let oldest = bank.keys.sorted { (bank[$0]?.lastSeenMs ?? 0, $0) < (bank[$1]?.lastSeenMs ?? 0, $1) }
            for id in oldest.prefix(bank.count - maximumTracks) { bank.removeValue(forKey: id) }
        }
        previousWindow = window
        return intervals.compactMap { interval in
            guard let id = mapping[interval.speakerId] else { return nil }
            return SpeakerInterval(speakerId: "S\(id)", startMs: interval.startMs, endMs: interval.endMs,
                                   timestampProvenance: "replay_speaker_tracking")
        }
    }

    private static func temporalScore(_ lhs: [MillisecondSpan], _ rhs: [MillisecondSpan], in window: MillisecondSpan) -> Double {
        let left = lhs.compactMap { $0.intersection(window) }
        let right = rhs.compactMap { $0.intersection(window) }
        let leftMs = left.reduce(0) { $0 + $1.length }
        let rightMs = right.reduce(0) { $0 + $1.length }
        guard min(leftMs, rightMs) >= 400 else { return 0 }
        let shared = left.reduce(0) { total, span in
            total + right.reduce(0) { $0 + (span.intersection($1)?.length ?? 0) }
        }
        if shared < 150 { return -1 }
        return Double(shared) / Double(max(leftMs, rightMs))
    }

    private static func unit(_ vector: [Double]) -> [Double]? {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0 else { return nil }
        return vector.map { $0 / norm }
    }

    private static func assignment(_ scores: [[Double]], columns: Int) -> [Int?] {
        struct Choice {
            let weight: Double
            let labels: [Int?]
        }
        var active = [0: Choice(weight: 0, labels: [])]
        for row in scores {
            var next: [Int: Choice] = [:]
            func offer(_ mask: Int, _ weight: Double, _ labels: [Int?]) {
                if weight > (next[mask]?.weight ?? -.infinity) { next[mask] = Choice(weight: weight, labels: labels) }
            }
            for mask in active.keys.sorted() {
                guard let choice = active[mask] else { continue }
                offer(mask, choice.weight, choice.labels + [nil])
                for column in 0..<columns where row[column] > 0 && mask & (1 << column) == 0 {
                    offer(mask | (1 << column), choice.weight + row[column], choice.labels + [column])
                }
            }
            active = next
        }
        return active.keys.sorted().compactMap { active[$0] }.max { $0.weight < $1.weight }?.labels ?? []
    }
}
