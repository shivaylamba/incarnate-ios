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

    /// AssemblyAI or Deepgram JSON, detected from its shape.
    public static func load(_ data: Data) throws -> ReferenceTranscript {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["results"] != nil {
            return try deepgram(data)
        }
        return try assemblyAI(data)
    }

    /// Deepgram pre-recorded JSON (`diarize=true`, `punctuate=true`): `results.channels[0].alternatives[0]`
    /// with `words[]` (`word`, `punctuated_word`, `start`, `end` in seconds, `speaker` integer).
    public static func deepgram(_ data: Data) throws -> ReferenceTranscript {
        struct RawWord: Decodable {
            let word: String; let punctuated_word: String?; let start: Double; let end: Double; let speaker: Int?
        }
        struct Alternative: Decodable { let transcript: String?; let words: [RawWord]? }
        struct Channel: Decodable { let alternatives: [Alternative] }
        struct Results: Decodable { let channels: [Channel] }
        struct Root: Decodable { let results: Results }
        let root: Root
        do { root = try JSONDecoder().decode(Root.self, from: data) }
        catch { throw ConversationError.invalid("Not a Deepgram transcript JSON: \(error.localizedDescription)") }
        guard let alternative = root.results.channels.first?.alternatives.first, let raw = alternative.words, !raw.isEmpty else {
            throw ConversationError.invalid("The Deepgram JSON has no timed words.")
        }
        let words = raw.map { TimedWord(text: $0.punctuated_word ?? $0.word, startMs: Int(($0.start * 1_000).rounded()),
                                        endMs: Int((max($0.end, $0.start) * 1_000).rounded()), speaker: $0.speaker.map { "D\($0)" }) }
        return ReferenceTranscript(text: alternative.transcript ?? words.map(\.text).joined(separator: " "), words: words,
                                   speakerIntervals: intervals(from: words, provenance: "deepgram"))
    }

    static func intervals(from words: [TimedWord], provenance: String) -> [SpeakerInterval] {
        var intervals: [SpeakerInterval] = []
        for word in words where word.endMs > word.startMs {
            guard let speaker = word.speaker else { continue }
            if let last = intervals.last, last.speakerId == speaker, word.startMs - last.endMs < 500 {
                intervals[intervals.count - 1] = SpeakerInterval(speakerId: speaker, startMs: last.startMs,
                                                                 endMs: word.endMs, timestampProvenance: provenance)
            } else {
                intervals.append(SpeakerInterval(speakerId: speaker, startMs: word.startMs, endMs: word.endMs,
                                                 timestampProvenance: provenance))
            }
        }
        return intervals
    }

    /// The reference as a conversation (one row per speaker turn, split at sentence ends), so the same
    /// extraction can run on it for a semantic comparison.
    public func conversation() -> Conversation {
        let tokens = words.map { ASRToken(text: " " + $0.text, span: MillisecondSpan($0.startMs, max($0.startMs + 1, $0.endMs))) }
        let timeline = SpeakerTimeline(speakerIntervals)
        let segments = ASRWordGrouping.segments(tokens, timeline: timeline, fallbackText: text)
        return Conversation(source: "reference_transcript", segments: segments, speakerIntervals: speakerIntervals,
                            durationMs: words.map(\.endMs).max(), hasAudio: true, hasOverlapCoverage: !speakerIntervals.isEmpty)
    }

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
    /// Reference speakers we missed or split (e.g. three people heard as two).
    public let speakerCoverage: SpeakerCoverage?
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
            speakerCoverage: reference.speakerIntervals.isEmpty || conversation.speakerIntervals.isEmpty ? nil
                : SpeakerCoverage.measure(reference: reference.speakerIntervals, prediction: conversation.speakerIntervals),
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

/// Findings from our transcript compared with findings extracted (by the same model) from a
/// reference transcript of the same audio. Two findings agree when they have the same kind and their
/// evidence overlaps in time (within `toleranceMs`). This measures how transcription and speaker
/// errors propagate into extraction; it is not a gold-standard accuracy.
public struct SemanticAgreement: Codable, Sendable {
    public let ours: Int
    public let reference: Int
    public let matched: Int
    public let byKind: [String: [Int]]   // kind -> [ours, reference, matched]
    public var precisionAgainstReference: Double? { ours > 0 ? Double(matched) / Double(ours) : nil }
    public var recallAgainstReference: Double? { reference > 0 ? Double(matched) / Double(reference) : nil }

    public static func compare(ours: [Finding], in conversation: Conversation, reference: [Finding],
                               in referenceConversation: Conversation, toleranceMs: Int = 2_000) -> SemanticAgreement {
        func spans(_ finding: Finding, _ conversation: Conversation) -> [MillisecondSpan] {
            finding.evidence.compactMap { evidence in
                conversation.segments.first { $0.id == evidence.segmentId }.flatMap { segment in
                    segment.startMs.flatMap { start in segment.endMs.flatMap { MillisecondSpan(max(0, start - toleranceMs), $0 + toleranceMs) } }
                }
            }
        }
        var used = Set<Int>(), byKind: [String: [Int]] = [:]
        for finding in ours { byKind[finding.kind.rawValue, default: [0, 0, 0]][0] += 1 }
        for finding in reference { byKind[finding.kind.rawValue, default: [0, 0, 0]][1] += 1 }
        var matched = 0
        for finding in ours {
            let mine = spans(finding, conversation)
            if let index = reference.indices.first(where: { index in
                !used.contains(index) && reference[index].kind == finding.kind
                    && spans(reference[index], referenceConversation).contains { theirs in mine.contains { $0.intersection(theirs) != nil } }
            }) {
                used.insert(index); matched += 1
                byKind[finding.kind.rawValue, default: [0, 0, 0]][2] += 1
            }
        }
        return SemanticAgreement(ours: ours.count, reference: reference.count, matched: matched, byKind: byKind)
    }
}
