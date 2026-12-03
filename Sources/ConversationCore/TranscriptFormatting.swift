import Foundation

/// A readable speaker turn: consecutive rows of one speaker merged into a paragraph. Display only —
/// the rows' `rawText` is untouched and remains the input for disfluency analysis and extraction.
public struct ReadableTurn: Codable, Identifiable, Sendable {
    public var id: String { segmentIds.first ?? "" }
    public let speakerId: String?
    public let startMs: Int?
    public let endMs: Int?
    public let text: String
    public let segmentIds: [String]
}

public enum TranscriptFormatting {
    /// Rows of the same speaker separated by less than this are one turn.
    public static let turnGapMs = 3_000

    public static func turns(_ conversation: Conversation) -> [ReadableTurn] {
        var turns: [ReadableTurn] = []
        var rows: [Segment] = []
        func flush() {
            guard let first = rows.first else { return }
            let text = tidy(rows.map(\.rawText).joined(separator: " "))
            turns.append(ReadableTurn(speakerId: first.speakerId, startMs: first.startMs, endMs: rows.compactMap(\.endMs).max(),
                                      text: text, segmentIds: rows.map(\.id)))
            rows = []
        }
        for segment in conversation.segments {
            if let last = rows.last {
                let gap = segment.startMs.flatMap { start in last.endMs.map { start - $0 } } ?? 0
                if segment.speakerId != last.speakerId || gap > turnGapMs { flush() }
            }
            rows.append(segment)
        }
        flush()
        return turns
    }

    /// Whitespace and punctuation spacing, sentence-initial capitals, a closing full stop.
    public static func tidy(_ text: String) -> String {
        var value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for mark in [",", ".", "?", "!", ";", ":"] { value = value.replacingOccurrences(of: " " + mark, with: mark) }
        var characters = Array(value)
        var capitalizeNext = true
        for index in characters.indices {
            let character = characters[index]
            if capitalizeNext, character.isLetter {
                characters[index] = Character(character.uppercased())
                capitalizeNext = false
            } else if ".?!".contains(character) {
                capitalizeNext = true
            } else if !character.isWhitespace && !character.isPunctuation {
                capitalizeNext = false
            }
        }
        value = String(characters)
        // Standalone lowercase "i" is always the pronoun in English speech.
        value = value.replacingOccurrences(of: #"\bi\b(?=('|\s|$|[,.?!]))"#, with: "I", options: .regularExpression)
        if let last = value.last, last.isLetter || last.isNumber { value += "." }
        return value
    }

    /// Plain text with one "Speaker: text" paragraph per turn, for copying and sharing.
    public static func plainText(_ conversation: Conversation, name: (String?) -> String = { $0 ?? "Unknown" }) -> String {
        turns(conversation).map { "\(name($0.speakerId)): \($0.text)" }.joined(separator: "\n\n")
    }
}
