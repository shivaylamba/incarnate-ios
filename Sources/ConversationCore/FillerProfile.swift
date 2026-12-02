import Foundation

public struct FillerProfile: Codable, Sendable {
    public enum Review: String, Codable, Sendable { case confirmed, dismissed }

    public struct Candidate: Identifiable, Sendable {
        public var id: String { phrase }
        public let phrase: String
        public let sessions: Int
        public let per100: Double
        public let priorPer100: Double
        public let latestPer100: Double
        public let examples: [String]
        public let seeded: Bool
        public let review: Review?
    }

    private struct Session: Codable, Sendable {
        let key: String
        let words: Int
        let counts: [String: Int]
        let examples: [String: String]
    }

    private static let seeds: Set<String> = ["um", "uh", "erm", "hmm", "you know", "i mean"]
    private var sessions: [Session] = []
    private var reviews: [String: Review] = [:]
    public var minimumSessions = 3
    public var minimumWords = 500
    public var sessionCount: Int { sessions.count }
    public var wordCount: Int { sessions.reduce(0) { $0 + $1.words } }
    public var ready: Bool { sessionCount >= max(2, minimumSessions) && wordCount >= max(1, minimumWords) }

    public init() {}

    public mutating func add(_ conversation: Conversation, confirmedSpeaker: String, sourceKey: String) throws {
        guard !sessions.contains(where: { $0.key == sourceKey }) else {
            throw ConversationError.invalid("This source is already in the filler history.")
        }
        var counts: [String: Int] = [:], examples: [String: String] = [:]
        var total = 0
        for segment in conversation.segments where segment.speakerId == confirmedSpeaker {
            let words = BehaviorAnalysis.words(segment.rawText)
            total += words.count
            for start in words.indices {
                for length in 1...min(3, words.count - start) {
                    let phrase = words[start..<(start + length)].joined(separator: " ")
                    counts[phrase, default: 0] += 1
                    if examples[phrase] == nil {
                        examples[phrase] = "… " + words[max(0, start - 4)..<min(words.count, start + length + 4)]
                            .joined(separator: " ") + " …"
                    }
                }
            }
        }
        guard total > 0 else { throw ConversationError.invalid("The confirmed speaker has no words.") }
        sessions.append(Session(key: sourceKey, words: total, counts: counts, examples: examples))
    }

    public mutating func review(_ phrase: String, as value: Review?) { reviews[phrase] = value }

    public var candidates: [Candidate] {
        guard ready, let latest = sessions.last else { return [] }
        let previous = sessions.dropLast()
        let priorWords = wordCount - latest.words
        var counts: [String: Int] = [:], support: [String: Int] = [:]
        for session in sessions {
            for (phrase, count) in session.counts {
                counts[phrase, default: 0] += count
                support[phrase, default: 0] += 1
            }
        }
        return counts.compactMap { phrase, count -> Candidate? in
            let containing = support[phrase, default: 0]
            guard containing >= 2, count >= 3 else { return nil }
            let priorCount = previous.reduce(0) { $0 + $1.counts[phrase, default: 0] }
            return Candidate(phrase: phrase, sessions: containing, per100: Double(count) * 100 / Double(wordCount),
                             priorPer100: Double(priorCount) * 100 / Double(priorWords),
                             latestPer100: Double(latest.counts[phrase, default: 0]) * 100 / Double(latest.words),
                             examples: Array(sessions.compactMap { $0.examples[phrase] }.prefix(3)),
                             seeded: Self.seeds.contains(phrase), review: reviews[phrase])
        }.sorted {
            if $0.seeded != $1.seeded { return $0.seeded }
            if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
            if $0.per100 != $1.per100 { return $0.per100 > $1.per100 }
            return $0.phrase < $1.phrase
        }
    }
}
