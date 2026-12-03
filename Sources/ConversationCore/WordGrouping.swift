import Foundation

/// One ASR sub-word token. `text` keeps its leading whitespace: a token that starts with whitespace
/// starts a new word (SentencePiece style, as Parakeet emits it).
public struct ASRToken: Sendable {
    public let text: String
    public let span: MillisecondSpan?
    public let confidence: Float?

    public init(text: String, span: MillisecondSpan?, confidence: Float? = nil) {
        self.text = text; self.span = span; self.confidence = confidence
    }
}

/// Groups ASR tokens into words and rows.
///
/// On device, Parakeet word spans stretched across pauses: "Friday." spanned 2.4 s against speech that
/// ended about 0.6 s after it started. That inflated speaking time and hid pauses. Here:
/// - a punctuation-only token is appended to the word's text but does not extend its time span;
/// - a word span is clamped to detected speech when the diarizer found any under it;
/// - a word longer than `maxWordMs` is cut to that length.
/// Each changed word is reported, and its row gets the `word_span_trimmed` quality flag.
public enum ASRWordGrouping {
    public static let maxWordMs = 1_200
    /// Rows split at a sentence end once they reach this many words...
    public static let sentenceSplitWords = 12
    /// ...and unconditionally at this many, so a run-on row still fits the extraction budget.
    public static let hardRowWords = 48
    /// A silence longer than this starts a new row.
    public static let rowGapMs = 850

    public struct GroupedWord: Sendable {
        public let word: Word
        public let trimmed: Bool
    }

    public static func words(_ tokens: [ASRToken], speech: [MillisecondSpan] = []) -> [GroupedWord] {
        var pieces: [(text: String, span: MillisecondSpan?, confidence: Float?)] = []
        for token in tokens {
            // SentencePiece marks a word start with "▁" (U+2581); FluidAudio's TDT path turns it into a
            // space, other paths may not. Either one starts a new word.
            let startsWord = token.text.first.map { $0.isWhitespace || $0 == "\u{2581}" } ?? false
            let text = token.text.replacingOccurrences(of: "\u{2581}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !["<blank>", "<pad>", "<s>", "</s>", "<unk>"].contains(text) else { continue }
            if startsWord || pieces.isEmpty {
                pieces.append((text, token.span, token.confidence))
                continue
            }
            let last = pieces.removeLast()
            if isPunctuation(text) {
                pieces.append((last.text + text, last.span, last.confidence))
                continue
            }
            let span = last.span.flatMap { left in
                token.span.flatMap { MillisecondSpan(min(left.startMs, $0.startMs), max(left.endMs, $0.endMs)) }
            } ?? last.span ?? token.span
            let confidence = last.confidence.flatMap { value in token.confidence.map { min(value, $0) } }
                ?? last.confidence ?? token.confidence
            pieces.append((last.text + text, span, confidence))
        }
        let activity = MillisecondSpan.union(speech)
        return pieces.flatMap(splitGlued).map { piece in
            guard let original = piece.span else {
                return GroupedWord(word: Word(text: piece.text, confidence: piece.confidence), trimmed: false)
            }
            var span = original
            let covered = activity.compactMap { $0.intersection(span) }
            if let first = covered.first, let last = covered.last, let clamped = MillisecondSpan(first.startMs, last.endMs) {
                span = clamped
            }
            if span.length > maxWordMs, let capped = MillisecondSpan(span.startMs, span.startMs + maxWordMs) {
                span = capped
            }
            return GroupedWord(word: Word(text: piece.text, startMs: span.startMs, endMs: span.endMs,
                                          confidence: piece.confidence),
                               trimmed: span != original)
        }
    }

    /// Words to rows. Rows split on a speaker change, a pause over `rowGapMs`, a sentence end once a row
    /// has `sentenceSplitWords` words, or `hardRowWords`. Speakers come from `timeline.turnAttribution`.
    public static func segments(_ tokens: [ASRToken], timeline: SpeakerTimeline, fallbackText: String) -> [Segment] {
        let grouped = words(tokens, speech: timeline.speakers.values.flatMap { $0 })
        if grouped.isEmpty {
            return fallbackText.isEmpty ? [] : [Segment(id: "s001", rawText: fallbackText, timestampProvenance: "asr")]
        }
        var segments: [Segment] = []
        var row: [Word] = []
        var current: String?
        var flags: Set<String> = []
        func flush() {
            guard !row.isEmpty else { return }
            let allTimed = row.allSatisfy { $0.startMs != nil && $0.endMs != nil }
            var segment = Segment(id: String(format: "s%03d", segments.count + 1), speakerId: current,
                                  startMs: allTimed ? row.compactMap(\.startMs).min() : nil,
                                  endMs: allTimed ? row.compactMap(\.endMs).max() : nil,
                                  rawText: row.map(\.text).joined(separator: " "), words: row,
                                  timestampProvenance: "asr")
            segment.qualityFlags = flags.sorted() + ["token_to_word_grouping"]
            segments.append(segment)
            row = []
            flags = []
        }
        for item in grouped {
            let word = item.word
            let span = word.startMs.flatMap { start in word.endMs.flatMap { MillisecondSpan(start, $0) } }
            let label = span.map { timeline.turnAttribution(to: $0) } ?? (nil, "word_timing_unavailable")
            let gap = word.startMs.flatMap { start in row.last?.endMs.map { start - $0 } } ?? 0
            let sentenceEnded = row.count >= sentenceSplitWords && endsSentence(row.last?.text ?? "")
            if label.speaker != current || gap > rowGapMs || sentenceEnded || row.count >= hardRowWords {
                flush()
                current = label.speaker
            }
            if let flag = label.flag { flags.insert(flag) }
            if item.trimmed { flags.insert("word_span_trimmed") }
            row.append(word)
        }
        flush()
        return segments
    }

    /// Splits a word that ran into the next one at sentence punctuation ("Friday.We" -> "Friday." "We"),
    /// sharing its time span by character count. Decimals ("3.5") and abbreviations inside a word
    /// followed by a lowercase letter ("e.g") are left alone.
    static func splitGlued(_ piece: (text: String, span: MillisecondSpan?, confidence: Float?))
        -> [(text: String, span: MillisecondSpan?, confidence: Float?)] {
        let characters = Array(piece.text)
        var cuts: [Int] = []
        for index in characters.indices.dropFirst().dropLast() where ".?!,;:".contains(characters[index]) {
            let before = characters[index - 1], after = characters[index + 1]
            if before.isLetter, after.isLetter, after.isUppercase || ",;:".contains(characters[index]) { cuts.append(index + 1) }
        }
        guard !cuts.isEmpty else { return [piece] }
        var parts: [String] = []
        var start = 0
        for cut in cuts { parts.append(String(characters[start..<cut])); start = cut }
        parts.append(String(characters[start...]))
        guard let span = piece.span else { return parts.map { ($0, nil, piece.confidence) } }
        var result: [(text: String, span: MillisecondSpan?, confidence: Float?)] = []
        var offset = 0
        for part in parts {
            let from = span.startMs + span.length * offset / characters.count
            offset += part.count
            let to = span.startMs + span.length * offset / characters.count
            result.append((part, MillisecondSpan(from, max(from + 1, to)), piece.confidence))
        }
        return result
    }

    /// Apple SpeechTranscriber runs (text with an optional time range) as tokens: a run that starts
    /// with whitespace, or follows one that ended with whitespace, starts a new word.
    public static func tokens(fromRuns runs: [(text: String, span: MillisecondSpan?, confidence: Float?)]) -> [ASRToken] {
        var previousEndedWithSpace = true
        return runs.compactMap { run in
            guard !run.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if !run.text.isEmpty { previousEndedWithSpace = true }
                return nil
            }
            let startsWord = previousEndedWithSpace || run.text.first?.isWhitespace == true
            previousEndedWithSpace = run.text.last?.isWhitespace == true
            let trimmed = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ASRToken(text: startsWord ? " " + trimmed : trimmed, span: run.span, confidence: run.confidence)
        }
    }

    static func isPunctuation(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return ".?!…".contains(last)
    }
}
