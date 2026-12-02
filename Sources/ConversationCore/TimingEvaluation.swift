import Foundation

/// Scores word timing against a known schedule (R-8). The synthetic fixtures place each utterance at an
/// exact time (`scripts/make-audio-fixtures.py`), so pauses and speaking rate have a true answer.
public struct TimingScore: Codable, Sendable {
    /// Silences of at least `minimumPauseMs` between scheduled utterances.
    public let goldPauses: Int
    /// Gold pauses with an overlapping silence between predicted words.
    public let matchedPauses: Int
    /// Matched pauses whose start and end are both within the tolerance.
    public let pausesWithinTolerance: Int
    public let toleranceMs: Int
    /// Per gold pause: the larger of the start and end error, nil when unmatched.
    public let pauseErrorsMs: [Int?]
    /// Words per minute of scheduled speech (reference word count / scheduled speech time).
    public let goldWPM: Double?
    /// Words per minute of predicted speech (word count / union of word spans).
    public let predictedWPM: Double?
    public var wpmRelativeError: Double? {
        guard let goldWPM, let predictedWPM, goldWPM > 0 else { return nil }
        return abs(predictedWPM - goldWPM) / goldWPM
    }
    public let longestWordMs: Int?
}

public enum TimingEvaluation {
    public static let minimumPauseMs = 200

    public static func score(schedule: [SpeakerInterval], referenceText: String, words: [Word],
                             toleranceMs: Int = 150) -> TimingScore {
        let scheduled = MillisecondSpan.union(schedule.compactMap { MillisecondSpan($0.startMs, $0.endMs) })
        let spoken = words.compactMap { word in word.startMs.flatMap { start in word.endMs.flatMap { MillisecondSpan(start, $0) } } }
        let predictedSpeech = MillisecondSpan.union(spoken)
        let goldPauses = gaps(scheduled)
        let predictedPauses = gaps(predictedSpeech)
        let errors: [Int?] = goldPauses.map { pause in
            let best = predictedPauses.max { ($0.intersection(pause)?.length ?? 0) < ($1.intersection(pause)?.length ?? 0) }
            guard let best, best.intersection(pause) != nil else { return nil }
            return max(abs(best.startMs - pause.startMs), abs(best.endMs - pause.endMs))
        }
        func wpm(_ count: Int, _ spans: [MillisecondSpan]) -> Double? {
            let ms = spans.reduce(0) { $0 + $1.length }
            return count > 0 && ms > 0 ? Double(count) / (Double(ms) / 60_000) : nil
        }
        return TimingScore(goldPauses: goldPauses.count, matchedPauses: errors.compactMap { $0 }.count,
                           pausesWithinTolerance: errors.compactMap { $0 }.filter { $0 <= toleranceMs }.count,
                           toleranceMs: toleranceMs, pauseErrorsMs: errors,
                           goldWPM: wpm(BehaviorAnalysis.words(referenceText).count, scheduled),
                           predictedWPM: wpm(spoken.count, predictedSpeech),
                           longestWordMs: spoken.map(\.length).max())
    }

    /// Silences between consecutive speech spans (already merged), at least `minimumPauseMs` long.
    static func gaps(_ speech: [MillisecondSpan]) -> [MillisecondSpan] {
        zip(speech, speech.dropFirst()).compactMap { MillisecondSpan($0.endMs, $1.startMs) }
            .filter { $0.length >= minimumPauseMs }
    }
}

/// Size of the exported Enriched Conversation Trace per minute of audio (R-8).
public struct TraceSize: Codable, Sendable {
    public let bytes: Int
    public let bytesWithoutWords: Int
    public let bytesPerMinute: Double?
    public let bytesPerMinuteWithoutWords: Double?

    public static func measure(_ conversation: Conversation) throws -> TraceSize {
        let full = try JSONEncoder().encode(conversation)
        guard var object = try JSONSerialization.jsonObject(with: full) as? [String: Any],
              let segments = object["segments"] as? [[String: Any]] else {
            throw ConversationError.invalid("Could not re-read the encoded conversation.")
        }
        object["segments"] = segments.map { segment -> [String: Any] in
            var copy = segment
            copy["words"] = []
            return copy
        }
        let lean = try JSONSerialization.data(withJSONObject: object)
        let minutes = conversation.durationMs.map { Double($0) / 60_000 }.flatMap { $0 > 0 ? $0 : nil }
        return TraceSize(bytes: full.count, bytesWithoutWords: lean.count,
                         bytesPerMinute: minutes.map { Double(full.count) / $0 },
                         bytesPerMinuteWithoutWords: minutes.map { Double(lean.count) / $0 })
    }
}
