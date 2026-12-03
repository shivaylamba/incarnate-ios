import Foundation

/// Word and phrase frequencies for the transcript histogram (unigrams, bigrams, trigrams).
public enum WordFrequency {
    public struct Entry: Codable, Identifiable, Sendable, Equatable {
        public var id: String { phrase }
        public let phrase: String
        public let count: Int
        /// Count per speaker, for a stacked or filtered view.
        public let bySpeaker: [String: Int]
    }

    /// Function words. With `hideCommon`, a phrase made only of these is left out ("of the", "and i"),
    /// while phrases that mix them with content words stay ("the budget", "you know what").
    public static let commonWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "of", "to", "in", "on", "at", "for", "with", "by", "from", "as",
        "is", "are", "was", "were", "be", "been", "am", "it", "its", "it's", "this", "that", "these", "those",
        "i", "you", "he", "she", "we", "they", "me", "him", "her", "us", "them", "my", "your", "our", "their",
        "i'm", "you're", "we're", "they're", "i'll", "we'll", "do", "does", "did", "have", "has", "had", "not",
        "no", "so", "then", "there", "here", "what", "which", "who", "will", "would", "can", "could", "just",
    ]

    /// Lowercased words with punctuation removed; apostrophes inside words are kept ("don't").
    public static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    /// Phrases of `length` words within each row (phrases never span two rows), most frequent first.
    public static func counts(_ conversation: Conversation, length: Int, speaker: String? = nil,
                              hideCommon: Bool = true, minimumCount: Int = 2, limit: Int = 30) -> [Entry] {
        precondition((1...3).contains(length))
        var totals: [String: Int] = [:]
        var perSpeaker: [String: [String: Int]] = [:]
        for segment in conversation.segments where speaker == nil || segment.speakerId == speaker {
            let tokens = words(segment.rawText)
            guard tokens.count >= length else { continue }
            for start in 0...(tokens.count - length) {
                let gram = tokens[start..<(start + length)]
                if hideCommon && gram.allSatisfy(commonWords.contains) { continue }
                let phrase = gram.joined(separator: " ")
                totals[phrase, default: 0] += 1
                perSpeaker[phrase, default: [:]][segment.speakerId ?? "Unknown", default: 0] += 1
            }
        }
        return totals.filter { $0.value >= minimumCount }
            .map { Entry(phrase: $0.key, count: $0.value, bySpeaker: perSpeaker[$0.key] ?? [:]) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.phrase < $1.phrase }
            .prefix(limit).map { $0 }
    }
}
