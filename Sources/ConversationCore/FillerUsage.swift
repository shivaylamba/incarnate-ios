import Foundation

/// Classifies one occurrence of a phrase as filler or legitimate use from its context. Rules are
/// deliberately simple and explainable; every classification can be checked against its example.
///
/// Signals of filler use: set off by punctuation or a pause (≥ 300 ms on both sides when word timings
/// exist), the start of a sentence followed by a comma, a sentence-final tag ("…, right?"), a direct
/// repetition ("like like"). Signals of legitimate use are phrase-specific: "I like", "looks like",
/// "you know that", "I mean it", "so much", "the right", "what kind of".
public enum FillerUsage {
    public enum Usage: String, Codable, Sendable { case filler, legitimate, unclear }

    /// Pure hesitations: always filler.
    public static let hesitations: Set<String> = ["um", "uh", "erm", "er", "ah", "hmm", "uhm", "umm", "mm"]
    /// Discourse markers that are fillers in some positions and ordinary words in others.
    public static let markers: Set<String> = [
        "like", "you know", "i mean", "so", "actually", "basically", "literally", "honestly", "really", "right",
        "okay", "ok", "alright", "all right", "well", "kind of", "sort of", "just", "totally", "anyway", "yeah",
    ]

    /// One whitespace token with the punctuation around it.
    public struct Token: Sendable {
        public let word: String          // lowercased, punctuation removed
        public let punctuationAfter: Bool
        public let questionAfter: Bool
        public let pauseBeforeMs: Int?
        public let pauseAfterMs: Int?
    }

    /// Tokens for a row, with pauses from its word timings when they line up one-to-one.
    public static func tokens(_ segment: Segment) -> [Token] {
        let raw = segment.rawText.split(whereSeparator: \.isWhitespace).map(String.init)
        let timed = segment.words.count == raw.count ? segment.words : []
        return raw.enumerated().compactMap { index, piece in
            let word = WordFrequency.words(piece).joined(separator: " ")
            guard !word.isEmpty else { return nil }
            let trailing = piece.reversed().prefix { !$0.isLetter && !$0.isNumber }
            func gap(_ a: Int, _ b: Int) -> Int? {
                guard timed.indices.contains(a), timed.indices.contains(b),
                      let end = timed[a].endMs, let start = timed[b].startMs else { return nil }
                return start - end
            }
            return Token(word: word, punctuationAfter: trailing.contains { ",.;:!?—–-…".contains($0) },
                         questionAfter: trailing.contains("?"),
                         pauseBeforeMs: index == 0 ? nil : gap(index - 1, index), pauseAfterMs: gap(index, index + 1))
        }
    }

    public static func classify(_ tokens: [Token], start: Int, length: Int) -> Usage {
        let phrase = tokens[start..<(start + length)].map(\.word).joined(separator: " ")
        if hesitations.contains(phrase) { return .filler }
        let previous = start > 0 ? tokens[start - 1] : nil
        let last = tokens[start + length - 1]
        let next = start + length < tokens.count ? tokens[start + length] : nil
        let boundaryBefore = previous == nil || previous!.punctuationAfter
        let pauseBefore = (tokens[start].pauseBeforeMs ?? 0) >= 300
        let pauseAfter = (last.pauseAfterMs ?? 0) >= 300
        let isolated = (boundaryBefore || pauseBefore) && (last.punctuationAfter || pauseAfter || next == nil)
        // "…, right?" / "…, you know?": a question mark after a phrase that follows a comma or sentence end.
        let tag = last.questionAfter && boundaryBefore
        let repeated = next?.word == tokens[start].word && length == 1
        let nextWord = next?.word ?? "", previousWord = previous?.word ?? ""

        switch phrase {
        case "like":
            if ["i", "you", "we", "they", "would", "i'd", "we'd", "do", "don't", "didn't", "really", "looks", "look",
                "looked", "sounds", "feel", "feels", "felt", "seems", "something", "anything", "nothing", "more",
                "exactly", "just", "much", "it", "things", "stuff", "would've"].contains(previousWord), !last.punctuationAfter {
                return .legitimate
            }
            if isolated || repeated || Int(nextWord) != nil || (boundaryBefore && last.punctuationAfter) { return .filler }
            return .unclear
        case "you know":
            if last.questionAfter || isolated || (next == nil) { return .filler }
            if ["that", "what", "how", "who", "where", "when", "why", "the", "a", "him", "her", "them", "it", "about",
                "if", "me", "this", "more", "everything"].contains(nextWord) { return .legitimate }
            return .unclear
        case "i mean":
            if last.punctuationAfter || pauseAfter { return .filler }
            if ["it", "that", "this", "what", "to"].contains(nextWord) { return .legitimate }
            return .unclear
        case "so":
            if ["much", "many", "far", "that", "good", "bad", "long", "sure", "glad", "happy", "sorry", "great", "do", "did", "is", "am"]
                .contains(nextWord) || ["i", "think", "hope", "said", "not", "and", "or"].contains(previousWord) { return .legitimate }
            if boundaryBefore && (last.punctuationAfter || pauseAfter) { return .filler }
            return boundaryBefore ? .unclear : .legitimate
        case "right":
            if tag || (last.questionAfter && boundaryBefore) || isolated { return .filler }
            if ["the", "is", "are", "was", "turn", "that's", "you're", "all", "exactly", "your", "my"].contains(previousWord)
                || ["now", "away", "here", "there", "side", "answer", "thing"].contains(nextWord) { return .legitimate }
            return .unclear
        case "kind of", "sort of":
            if ["this", "that", "what", "which", "the", "a", "any", "some", "every", "these", "those"].contains(previousWord) {
                return .legitimate
            }
            return isolated || last.punctuationAfter ? .filler : .unclear
        case "well":
            if boundaryBefore && (last.punctuationAfter || pauseAfter) { return .filler }
            if ["very", "as", "pretty", "so", "really", "went", "go", "goes", "done", "do", "works", "worked"].contains(previousWord) {
                return .legitimate
            }
            return .unclear
        default:
            // A repeated content word is a stutter (counted as an adjacent repetition elsewhere), not a filler.
            if isolated { return .filler }
            if boundaryBefore && last.punctuationAfter { return .filler }
            return markers.contains(phrase) ? .unclear : .legitimate
        }
    }
}
