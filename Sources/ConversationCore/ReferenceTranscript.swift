import Foundation

/// A cloud transcript used only as a scoring reference (R-11), never as a pipeline input. The user
/// produces it themselves and copies it to the device; the app does not contact any service.
///
/// Supported: AssemblyAI transcript JSON (`words[]` with `text`, `start`, `end` in ms and an optional
/// `speaker`, or `utterances[]` with `speaker`, `start`, `end`, `words[]`).
public struct ReferenceTranscript: Sendable {
    public struct TimedWord: Sendable {
        public let text: String
        public let startMs: Int
        public let endMs: Int
        public let speaker: String?
    }
    public let text: String
    public let words: [TimedWord]
    public let speakerIntervals: [SpeakerInterval]

    public static func assemblyAI(_ data: Data) throws -> ReferenceTranscript {
        struct RawWord: Decodable { let text: String; let start: Int; let end: Int; let speaker: String? }
        struct Utterance: Decodable { let speaker: String; let start: Int; let end: Int; let words: [RawWord]? }
        struct Root: Decodable { let text: String?; let words: [RawWord]?; let utterances: [Utterance]? }
        let root: Root
        do { root = try JSONDecoder().decode(Root.self, from: data) }
        catch { throw ConversationError.invalid("Not an AssemblyAI transcript JSON: \(error.localizedDescription)") }
        var raw = root.words ?? []
        if raw.isEmpty, let utterances = root.utterances {
            raw = utterances.flatMap { u in (u.words ?? []).map { RawWord(text: $0.text, start: $0.start, end: $0.end, speaker: $0.speaker ?? u.speaker) } }
        }
        guard !raw.isEmpty else { throw ConversationError.invalid("The AssemblyAI JSON has no timed words.") }
        let words = raw.map { TimedWord(text: $0.text, startMs: $0.start, endMs: max($0.end, $0.start), speaker: $0.speaker) }
        var intervals: [SpeakerInterval] = []
        if let utterances = root.utterances, !utterances.isEmpty {
            intervals = utterances.filter { $0.end > $0.start }
                .map { SpeakerInterval(speakerId: $0.speaker, startMs: $0.start, endMs: $0.end, timestampProvenance: "assemblyai") }
        } else {
            for word in words where word.endMs > word.startMs {
                guard let speaker = word.speaker else { continue }
                if let last = intervals.last, last.speakerId == speaker, word.startMs - last.endMs < 500 {
                    intervals[intervals.count - 1] = SpeakerInterval(speakerId: speaker, startMs: last.startMs,
                                                                     endMs: word.endMs, timestampProvenance: "assemblyai")
                } else {
                    intervals.append(SpeakerInterval(speakerId: speaker, startMs: word.startMs, endMs: word.endMs,
                                                     timestampProvenance: "assemblyai"))
                }
            }
        }
        return ReferenceTranscript(text: root.text ?? words.map(\.text).joined(separator: " "), words: words,
                                   speakerIntervals: intervals)
    }
}

/// Our transcript scored against a reference transcript.
public struct ReferenceScore: Codable, Sendable {
    public let wordError: WordError
    /// Fillers removed from both sides, so the two numbers separate filler loss from other errors.
    public let wordErrorWithoutFillers: WordError
    public let diarizationError: DiarizationError?
    /// Words matched one-to-one by text in order (longest common subsequence).
    public let alignedWords: Int
    public let medianStartErrorMs: Int?
    public let p90StartErrorMs: Int?
    /// Reference fillers ("um", "uh", ...) that also appear in ours, aligned in order.
    public let referenceFillers: Int
    public let recoveredFillers: Int

    public static let fillers: Set<String> = ["um", "uh", "erm", "hmm", "mm", "uhm", "umm"]

    public static func score(reference: ReferenceTranscript, conversation: Conversation) -> ReferenceScore {
        let ours = conversation.segments.flatMap(\.words).compactMap { word -> (String, Int)? in
            guard let start = word.startMs, let token = BehaviorAnalysis.words(word.text).first else { return nil }
            return (token, start)
        }
        let theirs = reference.words.compactMap { word -> (String, Int)? in
            BehaviorAnalysis.words(word.text).first.map { ($0, word.startMs) }
        }
        let pairs = align(theirs.map(\.0), ours.map(\.0))
        let errors = pairs.map { abs(theirs[$0.0].1 - ours[$0.1].1) }.sorted()
        func percentile(_ p: Double) -> Int? { errors.isEmpty ? nil : errors[min(errors.count - 1, Int(Double(errors.count) * p))] }
        let prediction = conversation.segments.map(\.rawText).joined(separator: " ")
        return ReferenceScore(
            wordError: Evaluation.wordError(reference: reference.text, prediction: prediction),
            wordErrorWithoutFillers: Evaluation.wordError(reference: reference.text, prediction: prediction, fillerAware: false),
            diarizationError: reference.speakerIntervals.isEmpty || conversation.speakerIntervals.isEmpty ? nil
                : try? Evaluation.diarizationError(reference: reference.speakerIntervals, prediction: conversation.speakerIntervals),
            alignedWords: pairs.count, medianStartErrorMs: percentile(0.5), p90StartErrorMs: percentile(0.9),
            referenceFillers: theirs.filter { fillers.contains($0.0) }.count,
            recoveredFillers: pairs.filter { fillers.contains(theirs[$0.0].0) }.count)
    }

    /// Index pairs of a longest common subsequence of two token lists.
    static func align(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }
}
