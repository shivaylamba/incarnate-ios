import Foundation

/// Speech-recognition comparison on the same recording (team feedback, 4 Dec 2026): every system's transcript
/// is scored against every available reference, preferring a human-verified one. Before scoring, both sides
/// are normalised the same way (case, punctuation, "okay"/"ok", spelled-out numbers up to twenty, common
/// contractions) so that a system is not penalised for a formatting choice.
public struct ASRComparison: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public let system: String
        public let reference: String
        public let wordError: WordError
        public let wordErrorWithoutFillers: WordError
        public let seconds: Double?
    }

    public var rows: [Row]
    /// The reference used for the headline ranking: human-verified if present, else synthetic gold.
    public var primaryReference: String?

    public static let referencePriority = ["human", "gold", "assemblyai", "deepgram"]

    /// - Parameters:
    ///   - systems: name → (transcript, seconds), e.g. "parakeet", "apple", "assemblyai".
    ///   - references: name → transcript, e.g. "human" (verified), "gold" (synthetic), "assemblyai".
    ///   A system is not scored against itself.
    public static func compare(systems: [String: (text: String, seconds: Double?)], references: [String: String]) -> ASRComparison {
        var rows: [Row] = []
        for (referenceName, referenceText) in references.sorted(by: { order($0.key) < order($1.key) })
        where !normalized(referenceText).isEmpty {
            let reference = normalized(referenceText)
            for (systemName, system) in systems.sorted(by: { $0.key < $1.key }) where systemName != referenceName {
                let prediction = normalized(system.text)
                rows.append(Row(system: systemName, reference: referenceName,
                                wordError: Evaluation.wordError(reference: reference, prediction: prediction),
                                wordErrorWithoutFillers: Evaluation.wordError(reference: reference, prediction: prediction, fillerAware: false),
                                seconds: system.seconds))
            }
        }
        let primary = referencePriority.first { name in rows.contains { $0.reference == name } }
            ?? rows.map(\.reference).first
        return ASRComparison(rows: rows, primaryReference: primary)
    }

    /// Systems ranked by word error rate against the primary reference (lowest first).
    public var ranking: [Row] {
        rows.filter { $0.reference == primaryReference }
            .sorted { ($0.wordErrorWithoutFillers.rate ?? .infinity) < ($1.wordErrorWithoutFillers.rate ?? .infinity) }
    }

    static func order(_ name: String) -> Int { referencePriority.firstIndex(of: name) ?? referencePriority.count }

    static let numbers = ["0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six",
                          "7": "seven", "8": "eight", "9": "nine", "10": "ten", "11": "eleven", "12": "twelve",
                          "13": "thirteen", "14": "fourteen", "15": "fifteen", "16": "sixteen", "17": "seventeen",
                          "18": "eighteen", "19": "nineteen", "20": "twenty"]
    static let spelling = ["ok": "okay", "alright": "all right", "gonna": "going to", "wanna": "want to",
                           "i'm": "i am", "it's": "it is", "that's": "that is", "we're": "we are", "you're": "you are",
                           "they're": "they are", "don't": "do not", "can't": "cannot", "won't": "will not",
                           "i'll": "i will", "we'll": "we will", "i've": "i have", "let's": "let us", "isn't": "is not",
                           "didn't": "did not", "doesn't": "does not", "there's": "there is", "what's": "what is"]

    /// Lower-case words with the shared spelling normalisation applied.
    public static func normalized(_ text: String) -> String {
        let cleaned = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return BehaviorAnalysis.words(cleaned).map { word in numbers[word] ?? spelling[word] ?? word }.joined(separator: " ")
    }
}
