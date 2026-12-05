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
        /// Occurrences classified as filler / legitimate use (`FillerUsage`); unclear ones are in neither.
        public let fillerUses: Int
        public let legitimateUses: Int
        public let fillerExamples: [String]
        public let legitimateExamples: [String]
        /// The user's rate divided by the other speakers' rate in the same conversations (nil when
        /// nobody else spoke); how distinctive the phrase is for this person.
        public let relativeToOthers: Double?
        /// Found by frequency rather than from the predefined filler and marker lists.
        public let discovered: Bool
        /// One of the user's own custom phrases (always listed once said).
        public let custom: Bool
        public var fillerShare: Double? {
            fillerUses + legitimateUses > 0 ? Double(fillerUses) / Double(fillerUses + legitimateUses) : nil
        }
    }

    private struct Session: Codable, Sendable {
        let key: String
        let words: Int
        let counts: [String: Int]
        let examples: [String: String]
        // Added with usage classification; nil in profiles saved before it.
        var usage: [String: [Int]]? = nil              // phrase -> [filler, legitimate]
        var usageExamples: [String: [String]]? = nil   // phrase -> [filler example, legitimate example] ("" if none)
        var othersCounts: [String: Int]? = nil
        var othersWords: Int? = nil
    }

    private static let seeds: Set<String> = ["um", "uh", "erm", "hmm", "you know", "i mean"]
    private var sessions: [Session] = []
    private var reviews: [String: Review] = [:]
    public var minimumSessions = 3
    public var minimumWords = 500
    /// Longest phrase considered for discovery (default 5 words; nil in profiles saved before this option).
    public var maxPhraseWords: Int?
    /// Phrases the user wants tracked regardless of frequency, any length ("at the end of the day").
    public var customPhrases: [String]?
    var phraseLimit: Int { min(8, max(1, maxPhraseWords ?? 5)) }
    var customTargets: [[String]] { (customPhrases ?? []).map { WordFrequency.words($0) }.filter { !$0.isEmpty } }
    public var sessionCount: Int { sessions.count }
    public var wordCount: Int { sessions.reduce(0) { $0 + $1.words } }
    public var ready: Bool { sessionCount >= max(2, minimumSessions) && wordCount >= max(1, minimumWords) }

    public init() {}

    public mutating func add(_ conversation: Conversation, confirmedSpeaker: String, sourceKey: String) throws {
        guard !sessions.contains(where: { $0.key == sourceKey }) else {
            throw ConversationError.invalid("This source is already in the filler history.")
        }
        var counts: [String: Int] = [:], examples: [String: String] = [:]
        var usage: [String: [Int]] = [:], usageExamples: [String: [String]] = [:]
        var othersCounts: [String: Int] = [:], othersWords = 0
        for segment in conversation.segments where segment.speakerId != confirmedSpeaker && segment.speakerId != nil {
            let words = BehaviorAnalysis.words(segment.rawText)
            othersWords += words.count
            for start in words.indices {
                for length in 1...min(phraseLimit, words.count - start) {
                    othersCounts[words[start..<(start + length)].joined(separator: " "), default: 0] += 1
                }
            }
        }
        for segment in conversation.segments where segment.speakerId == confirmedSpeaker {
            let tokens = FillerUsage.tokens(segment)
            for start in tokens.indices {
                for length in 1...min(max(phraseLimit, customTargets.map(\.count).max() ?? 0), tokens.count - start) {
                    let phrase = tokens[start..<(start + length)].map(\.word).joined(separator: " ")
                    let kind = FillerUsage.classify(tokens, start: start, length: length)
                    guard kind != .unclear else { continue }
                    var pair = usage[phrase] ?? [0, 0]
                    pair[kind == .filler ? 0 : 1] += 1
                    usage[phrase] = pair
                    var stored = usageExamples[phrase] ?? ["", ""]
                    let slot = kind == .filler ? 0 : 1
                    if stored[slot].isEmpty {
                        stored[slot] = "… " + tokens[max(0, start - 5)..<min(tokens.count, start + length + 5)]
                            .map(\.word).joined(separator: " ") + " …"
                    }
                    usageExamples[phrase] = stored
                }
            }
        }
        var total = 0
        for segment in conversation.segments where segment.speakerId == confirmedSpeaker {
            let words = BehaviorAnalysis.words(segment.rawText)
            total += words.count
            for start in words.indices {
                for length in 1...min(max(phraseLimit, customTargets.map(\.count).max() ?? 0), words.count - start) {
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
        sessions.append(Session(key: sourceKey, words: total, counts: counts, examples: examples, usage: usage,
                                usageExamples: usageExamples, othersCounts: othersCounts, othersWords: othersWords))
    }

    public mutating func review(_ phrase: String, as value: Review?) { reviews[phrase] = value }

    /// Predefined fillers and markers the user says, plus discovered phrases: said at least 3 times in
    /// at least 2 sessions, at least twice as often as the other speakers in the same conversations
    /// (or never by them), and mostly in filler positions. Pure function-word phrases ("of the") and
    /// numbers are never candidates.
    public var candidates: [Candidate] {
        guard ready, let latest = sessions.last else { return [] }
        let previous = sessions.dropLast()
        let priorWords = wordCount - latest.words
        var counts: [String: Int] = [:], support: [String: Int] = [:], others: [String: Int] = [:]
        var usage: [String: [Int]] = [:], usageExamples: [String: [[String]]] = [:]
        var othersWords = 0
        for session in sessions {
            for (phrase, count) in session.counts {
                counts[phrase, default: 0] += count
                support[phrase, default: 0] += 1
            }
            for (phrase, count) in session.othersCounts ?? [:] { others[phrase, default: 0] += count }
            othersWords += session.othersWords ?? 0
            for (phrase, pair) in session.usage ?? [:] {
                var total = usage[phrase] ?? [0, 0]
                total[0] += pair[0]; total[1] += pair[1]
                usage[phrase] = total
            }
            for (phrase, pair) in session.usageExamples ?? [:] { usageExamples[phrase, default: []].append(pair) }
        }
        return counts.compactMap { phrase, count -> Candidate? in
            let containing = support[phrase, default: 0]
            let words = phrase.split(separator: " ").map(String.init)
            let customPhrase = customTargets.contains { $0 == words }
            guard customPhrase || (containing >= 2 && count >= 3) else { return nil }
            guard !words.contains(where: { Int($0) != nil }) else { return nil }
            let isCustom = customTargets.contains { $0.joined(separator: " ") == phrase }
            let known = isCustom || Self.seeds.contains(phrase) || FillerUsage.hesitations.contains(phrase) || FillerUsage.markers.contains(phrase)
            let pair = usage[phrase] ?? [0, 0]
            let userRate = Double(count) / Double(max(1, wordCount))
            let relative: Double? = othersWords > 0
                ? userRate / max(Double(others[phrase, default: 0]) / Double(othersWords), 0.5 / Double(othersWords)) : nil
            if !known {
                guard !words.allSatisfy(WordFrequency.commonWords.contains) else { return nil }
                let classified = pair[0] + pair[1]
                guard classified > 0, Double(pair[0]) / Double(classified) >= 0.5 else { return nil }
                if let relative, relative < 2 { return nil }
            }
            let priorCount = previous.reduce(0) { $0 + $1.counts[phrase, default: 0] }
            let examples = usageExamples[phrase] ?? []
            return Candidate(phrase: phrase, sessions: containing, per100: Double(count) * 100 / Double(wordCount),
                             priorPer100: priorWords > 0 ? Double(priorCount) * 100 / Double(priorWords) : 0,
                             latestPer100: Double(latest.counts[phrase, default: 0]) * 100 / Double(latest.words),
                             examples: Array(sessions.compactMap { $0.examples[phrase] }.prefix(3)),
                             seeded: Self.seeds.contains(phrase), review: reviews[phrase],
                             fillerUses: pair[0], legitimateUses: pair[1],
                             fillerExamples: Array(examples.map { $0[0] }.filter { !$0.isEmpty }.prefix(3)),
                             legitimateExamples: Array(examples.map { $0[1] }.filter { !$0.isEmpty }.prefix(3)),
                             relativeToOthers: relative, discovered: !known, custom: isCustom)
        }.sorted {
            if $0.custom != $1.custom { return $0.custom }
            if $0.seeded != $1.seeded { return $0.seeded }
            if ($0.fillerUses > 0) != ($1.fillerUses > 0) { return $0.fillerUses > 0 }
            if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
            if $0.per100 != $1.per100 { return $0.per100 > $1.per100 }
            return $0.phrase < $1.phrase
        }
    }
}
