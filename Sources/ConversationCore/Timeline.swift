import Foundation

public struct MillisecondSpan: Codable, Hashable, Sendable {
    public let startMs: Int
    public let endMs: Int
    public var length: Int { endMs - startMs }

    public init?(_ startMs: Int, _ endMs: Int) {
        guard startMs >= 0, endMs > startMs else { return nil }
        self.startMs = startMs; self.endMs = endMs
    }

    public func intersection(_ other: Self) -> Self? {
        Self(max(startMs, other.startMs), min(endMs, other.endMs))
    }

    public static func union(_ input: [Self]) -> [Self] {
        var merged: [Self] = []
        for next in input.sorted(by: { ($0.startMs, $0.endMs) < ($1.startMs, $1.endMs) }) {
            if let last = merged.last, next.startMs <= last.endMs {
                merged[merged.count - 1] = Self(last.startMs, max(last.endMs, next.endMs))!
            } else { merged.append(next) }
        }
        return merged
    }
}

public struct SpeakerTimeline: Sendable {
    public let speakers: [String: [MillisecondSpan]]

    public init(_ intervals: [SpeakerInterval]) {
        speakers = Dictionary(grouping: intervals, by: \.speakerId).mapValues { values in
            MillisecondSpan.union(values.compactMap { MillisecondSpan($0.startMs, $0.endMs) })
        }
    }

    public func attribution(to span: MillisecondSpan) -> (speaker: String?, flag: String?) {
        let candidates = speakers.compactMap { speaker, spans -> (String, Int)? in
            let covered = spans.compactMap { $0.intersection(span)?.length }.reduce(0, +)
            return covered > 0 ? (speaker, covered) : nil
        }.sorted { ($0.1, $0.0) > ($1.1, $1.0) }
        guard let first = candidates.first, first.1 >= span.length / 2 else { return (nil, "insufficient_speaker_coverage") }
        if candidates.dropFirst().first?.1 == first.1 { return (nil, "speaker_tie") }
        if overlap(in: span).reduce(0, { $0 + $1.length }) >= max(1, span.length / 5) {
            return (nil, "speaker_overlap")
        }
        return (first.0, nil)
    }

    /// Attribution for building transcript rows. ASR word timings blur at pause edges: on iPhone 15
    /// with Parakeet TDT v3, the last word before a pause stretched over the silence (1840–4240 ms
    /// against activity ending at 2411 ms) and the next turn's first word ended 7 ms before its
    /// speaker's activity began. The strict rule leaves both unattributed, which cut every turn in
    /// half. Where the strict rule finds no speaker with half coverage, the word goes to the speaker
    /// overlapping it most or, with no overlap, to the nearest speaker within `toleranceMs`.
    /// Ties and overlapped speech stay unattributed; the flag records which rule applied.
    public func turnAttribution(to span: MillisecondSpan, toleranceMs: Int = 1_000) -> (speaker: String?, flag: String?) {
        let strict = attribution(to: span)
        guard strict.speaker == nil, strict.flag == "insufficient_speaker_coverage" else { return strict }
        if overlap(in: span).reduce(0, { $0 + $1.length }) >= max(1, span.length / 5) { return (nil, "speaker_overlap") }
        let covered = speakers.map { speaker, spans in (speaker, spans.compactMap { $0.intersection(span)?.length }.reduce(0, +)) }
            .filter { $0.1 > 0 }.sorted { ($0.1, $0.0) > ($1.1, $1.0) }
        if let first = covered.first {
            if covered.dropFirst().first?.1 == first.1 { return (nil, "speaker_tie") }
            return (first.0, "speaker_majority_overlap")
        }
        let nearby = speakers.compactMap { speaker, spans -> (String, Int)? in
            spans.map { $0.endMs <= span.startMs ? span.startMs - $0.endMs : $0.startMs - span.endMs }.min().map { (speaker, $0) }
        }.filter { $0.1 <= toleranceMs }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
        guard let nearest = nearby.first else { return strict }
        if nearby.dropFirst().first?.1 == nearest.1 { return (nil, "speaker_tie") }
        return (nearest.0, "speaker_nearest_activity")
    }

    /// The speaker's speech with every other speaker's activity removed (clean, single-talker).
    public func soloSpans(for speaker: String) -> [MillisecondSpan] {
        let others = MillisecondSpan.union(speakers.filter { $0.key != speaker }.flatMap(\.value))
        return (speakers[speaker] ?? []).flatMap { span -> [MillisecondSpan] in
            var pieces: [MillisecondSpan] = []
            var cursor = span.startMs
            for cut in others where cut.endMs > cursor && cut.startMs < span.endMs {
                if let piece = MillisecondSpan(cursor, cut.startMs) { pieces.append(piece) }
                cursor = max(cursor, cut.endMs)
            }
            if let tail = MillisecondSpan(cursor, span.endMs) { pieces.append(tail) }
            return pieces
        }
    }

    public func overlap(in region: MillisecondSpan? = nil) -> [MillisecondSpan] {
        let sets = speakers.sorted { $0.key < $1.key }.map(\.value)
        var overlaps: [MillisecondSpan] = []
        for i in sets.indices {
            for j in sets.indices where j > i {
                var a = 0
                var b = 0
                while a < sets[i].count && b < sets[j].count {
                    let x = sets[i][a], y = sets[j][b]
                    if let overlap = x.intersection(y) {
                        if let region { if let clipped = overlap.intersection(region) { overlaps.append(clipped) } }
                        else { overlaps.append(overlap) }
                    }
                    if x.endMs < y.endMs { a += 1 } else { b += 1 }
                }
            }
        }
        return MillisecondSpan.union(overlaps)
    }
}

public struct BehaviorEvent: Codable, Identifiable, Sendable {
    public let id: String
    public let type: String
    public let startMs: Int?
    public let endMs: Int?
    public let speakerId: String?
    public let evidenceSegmentIds: [String]
    public let observedValue: Double
    public let unit: String
    public let status: String
    public let qualityFlags: [String]
}

public struct DeliveryMetric: Codable, Identifiable, Sendable {
    public var id: String { "\(name)|\(speakerId ?? "")" }
    public let name: String
    public let speakerId: String?
    public let value: Double?
    public let unit: String
    public let denominator: Double?
    public let coverage: Double?
    public let method: String
    public let unavailable: String?
}

public struct BehaviorReport: Codable, Sendable {
    public let metrics: [DeliveryMetric]
    public let events: [BehaviorEvent]
    public let rollingPace: [PaceWindow]
    public let longPauseMs: Int
    public let mergeTurnGapMs: Int
    public let interruptionMs: Int
}

public struct PaceWindow: Codable, Sendable, Identifiable {
    public var id: String { "\(speakerId)|\(startMs)" }
    public let speakerId: String
    public let startMs: Int
    public let endMs: Int
    public let activeMs: Int
    public let attributedWords: Int
    public let wordsPerMinute: Double
}

public enum BehaviorAnalysis {
    public static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
    }

    public static func analyze(_ input: Conversation, longPauseMs: Int = 2_000,
                               mergeTurnGapMs: Int = 2_000, interruptionMs: Int = 400,
                               samples16k: [Float] = []) -> BehaviorReport {
        var metrics: [DeliveryMetric] = []
        var events: [BehaviorEvent] = []
        var rollingPace: [PaceWindow] = []
        let pause = max(1, longPauseMs), turn = max(0, mergeTurnGapMs), interruption = max(1, interruptionMs)
        func metric(_ name: String, _ speaker: String?, _ value: Double?, _ unit: String,
                    denominator: Double? = nil, coverage: Double? = nil, method: String,
                    unavailable: String? = nil) {
            metrics.append(DeliveryMetric(name: name, speakerId: speaker, value: value, unit: unit,
                                          denominator: denominator, coverage: coverage, method: method, unavailable: unavailable))
        }
        func event(_ type: String, span: MillisecondSpan? = nil, speaker: String? = nil, ids: [String] = [],
                   value: Double, unit: String, status: String, flags: [String] = []) {
            events.append(BehaviorEvent(id: "e\(events.count + 1)", type: type, startMs: span?.startMs, endMs: span?.endMs,
                                        speakerId: speaker, evidenceSegmentIds: ids, observedValue: value,
                                        unit: unit, status: status, qualityFlags: flags))
        }

        let hasActivity = input.capabilities.overlap || !input.speakerIntervals.isEmpty
        let timeline = SpeakerTimeline(input.speakerIntervals.isEmpty && !hasActivity
            ? input.segments.compactMap { segment in
                guard let speaker = segment.speakerId, let start = segment.startMs, let end = segment.endMs else { return nil }
                return SpeakerInterval(speakerId: speaker, startMs: start, endMs: end)
            } : input.speakerIntervals)
        let denominator = timeline.speakers.values.flatMap { $0 }.reduce(0.0) { $0 + Double($1.length) }
        let occupancy = MillisecondSpan.union(timeline.speakers.values.flatMap { $0 })
        let duration = input.durationMs.map(Double.init)
        metric("Source duration", nil, duration, "ms", method: "Decoded source or imported wall clock",
               unavailable: duration == nil ? "No source duration supplied" : nil)
        let wordCounts = input.segments.map { words($0.rawText).count }
        let totalWords = wordCounts.reduce(0, +)
        let attributedTimedWords = zip(input.segments, wordCounts).reduce(0) { current, part in
            current + (part.0.speakerId != nil && part.0.startMs != nil && part.0.endMs != nil ? part.1 : 0)
        }
        let coverage = totalWords > 0 ? Double(attributedTimedWords) / Double(totalWords) : nil
        if timeline.speakers.isEmpty {
            for (name, unit) in [("Talk time", "ms"), ("Pace", "WPM"), ("Long pauses", "events"), ("Turns", "events")] {
                metric(name, nil, nil, unit, method: "Speaker-attributed timing",
                       unavailable: "No timed speaker activity")
            }
        }
        var onsets: [(start: Int, speaker: String)] = []
        for (speaker, spans) in timeline.speakers.sorted(by: { $0.key < $1.key }) {
            let activeMs = spans.reduce(0.0) { $0 + Double($1.length) }
            let speakerWords = zip(input.segments, wordCounts).reduce(0) { current, part in
                current + (part.0.speakerId == speaker && part.0.startMs != nil && part.0.endMs != nil ? part.1 : 0)
            }
            metric("Talk time", speaker, activeMs, "ms", method: "Union of same-speaker intervals")
            metric("Talk share", speaker, activeMs / denominator * 100, "%", denominator: denominator,
                   method: "Speaker milliseconds / summed speaker-active milliseconds")
            metric("Pace", speaker, speakerWords > 0 ? Double(speakerWords) * 60_000 / activeMs : nil, "WPM",
                   denominator: activeMs, coverage: coverage,
                   method: "Timed attributed words / speaker-active minutes",
                   unavailable: speakerWords == 0 ? "No timed words attributed to this speaker" : nil)
            let timedWords = input.segments.filter { $0.speakerId == speaker }.flatMap(\.words).compactMap { word -> Int? in
                guard !words(word.text).isEmpty else { return nil }
                return word.startMs
            }.sorted()
            if let last = spans.last?.endMs, last <= 3_600_000, !timedWords.isEmpty {
                let windowLength = 30_000
                for start in stride(from: 0, to: last, by: 15_000) {
                    let end = min(input.durationMs ?? last, start + windowLength)
                    guard let window = MillisecondSpan(start, end) else { continue }
                    let active = spans.compactMap { $0.intersection(window)?.length }.reduce(0, +)
                    guard active >= 10_000 else { continue }
                    let count = timedWords.filter { $0 >= start && $0 < end }.count
                    guard count > 0 else { continue }
                    rollingPace.append(PaceWindow(speakerId: speaker, startMs: start, endMs: end, activeMs: active,
                                                  attributedWords: count, wordsPerMinute: Double(count) * 60_000 / Double(active)))
                }
            }
            let gaps = zip(spans, spans.dropFirst()).compactMap { MillisecondSpan($0.endMs, $1.startMs) }
            let long = gaps.filter { $0.length >= pause }
            for gap in long {
                let otherSpeech = timeline.speakers.contains { key, value in
                    key != speaker && value.contains { $0.intersection(gap) != nil }
                }
                event("long_pause", span: gap, speaker: speaker, value: Double(gap.length), unit: "ms", status: "candidate",
                      flags: [otherSpeech ? "other_speaker_active" : (hasActivity ? "floor_silence" : "floor_coverage_unknown")])
            }
            metric("Long pauses", speaker, Double(long.count), "events", method: "Within-speaker gaps ≥ \(pause) ms")
            if let first = spans.first { onsets.append((first.startMs, speaker)) }
            for (before, after) in zip(spans, spans.dropFirst()) {
                let otherOnset = timeline.speakers.contains { key, value in
                    key != speaker && value.contains { $0.startMs >= before.endMs && $0.startMs < after.startMs }
                }
                if after.startMs - before.endMs > turn || otherOnset { onsets.append((after.startMs, speaker)) }
            }
            metric("Turns", speaker, Double(onsets.filter { $0.speaker == speaker }.count), "events",
                   method: "Merge adjacent speaker activity within \(turn) ms unless another speaker starts between")
        }
        let ordered = onsets.sorted { ($0.start, $0.speaker) < ($1.start, $1.speaker) }
        if !timeline.speakers.isEmpty {
            let transitions = zip(ordered, ordered.dropFirst()).filter { $0.speaker != $1.speaker }
            metric("Speaker transitions", nil, Double(transitions.count), "events", method: "Turn onset; ties ordered by label")
        }
        if hasActivity {
            let overlapping = timeline.overlap()
            metric("Overlap", nil, Double(overlapping.reduce(0) { $0 + $1.length }), "ms",
                   denominator: Double(occupancy.reduce(0) { $0 + $1.length }),
                   method: "Union of pairwise distinct-speaker intersections")
            for region in overlapping {
                event("overlap", span: region, value: Double(region.length), unit: "ms", status: "candidate")
            }
            for (speaker, spans) in timeline.speakers.sorted(by: { $0.key < $1.key }) {
                for span in spans {
                    let intersecting = timeline.speakers.filter { $0.key != speaker }.values.flatMap { $0 }.filter {
                        $0.startMs < span.startMs && $0.endMs > span.startMs
                    }.compactMap { $0.intersection(span) }
                    if let overlap = MillisecondSpan.union(intersecting).first, overlap.length >= interruption {
                        event("interruption", span: overlap, speaker: speaker, value: Double(overlap.length), unit: "ms",
                              status: "candidate", flags: ["overlap_is_not_intent"])
                    }
                }
            }
        } else {
            metric("Overlap", nil, nil, "ms", method: "Distinct-speaker intersection",
                   unavailable: "No overlap-capable speaker timeline")
        }

        // Conversation-level statistics (validated in ConversationMetricTests against hand-computed values).
        let occupied = Double(occupancy.reduce(0) { $0 + $1.length })
        if let duration, duration > 0, occupied > 0 {
            metric("Speech", nil, occupied * 100 / duration, "% of recording", denominator: duration,
                   method: "Union of all speakers' activity / source duration")
            metric("Turns per minute", nil, Double(ordered.count) / (duration / 60_000), "turns/min",
                   denominator: duration / 60_000, method: "Turn onsets (merge rule above) / source minutes")
        } else {
            for (name, unit) in [("Speech", "% of recording"), ("Turns per minute", "turns/min")] {
                metric(name, nil, nil, unit, method: "Speaker activity / source duration",
                       unavailable: "Needs timed speaker activity and a source duration")
            }
        }
        if hasActivity, occupied > 0 {
            let overlapped = Double(timeline.overlap().reduce(0) { $0 + $1.length })
            metric("Overlap share", nil, overlapped * 100 / occupied, "% of speech", denominator: occupied,
                   method: "Time with two or more speakers / time with any speaker")
        }
        let silences = zip(occupancy, occupancy.dropFirst()).map { $1.startMs - $0.endMs }.filter { $0 >= 250 }.sorted()
        if !silences.isEmpty {
            let middle = silences.count / 2
            let median = silences.count.isMultiple(of: 2) ? Double(silences[middle - 1] + silences[middle]) / 2 : Double(silences[middle])
            metric("Median pause", nil, median, "ms", denominator: Double(silences.count),
                   method: "Silences of 250 ms or more between anyone's speech")
            metric("Mean pause", nil, Double(silences.reduce(0, +)) / Double(silences.count), "ms",
                   denominator: Double(silences.count), method: "Silences of 250 ms or more between anyone's speech")
        }

        let phrases = [["you", "know"], ["i", "mean"], ["um"], ["uh"], ["erm"], ["hmm"]]
        var fillers = 0, repetitions = 0, restarts = 0
        var timedPairs = 0
        let usesParakeetTimings = input.segments.contains { $0.timestampProvenance == "asr" }
        func restart(_ left: String, _ right: String) -> String? {
            let prefix = left.dropLast()
            guard let last = left.last, "-–—".contains(last), !prefix.isEmpty, prefix.allSatisfy(\.isLetter),
                  let next = words(right).first, next.count > prefix.count, next.hasPrefix(prefix) else { return nil }
            return "\(left) \(next)"
        }
        for segment in input.segments {
            let tokens = words(segment.rawText)
            let span = segment.startMs.flatMap { start in segment.endMs.flatMap { MillisecondSpan(start, $0) } }
            var index = 0
            while index < tokens.count {
                if let phrase = phrases.first(where: { tokens.dropFirst(index).starts(with: $0) }) {
                    fillers += 1
                    event("filler", span: span, speaker: segment.speakerId, ids: [segment.id],
                          value: 1, unit: phrase.joined(separator: " "), status: "candidate", flags: ["lexical_heuristic"])
                    index += phrase.count
                } else { index += 1 }
            }
            if usesParakeetTimings {
                guard segment.timestampProvenance == "asr" else { continue }
                for (previous, next) in zip(segment.words, segment.words.dropFirst()) {
                    guard let start = previous.startMs, let previousEnd = previous.endMs,
                          let nextStart = next.startMs, let end = next.endMs,
                          let first = MillisecondSpan(start, previousEnd),
                          let second = MillisecondSpan(nextStart, end),
                          first.endMs <= second.startMs, second.startMs - first.endMs <= 500,
                          let pair = MillisecondSpan(first.startMs, second.endMs) else { continue }
                    timedPairs += 1
                    let flags = ["not_clinical_detection", "parakeet_word_timings"]
                    if let text = restart(previous.text.lowercased(), next.text) {
                        restarts += 1
                        event("explicit_restart", span: pair, speaker: segment.speakerId, ids: [segment.id],
                              value: 1, unit: text, status: "candidate", flags: flags)
                    } else {
                        let left = words(previous.text), right = words(next.text)
                        guard left.count == 1, left == right else { continue }
                        repetitions += 1
                        event("adjacent_repetition", span: pair, speaker: segment.speakerId, ids: [segment.id],
                              value: 1, unit: right[0], status: "candidate", flags: flags)
                    }
                }
                continue
            }
            for (previous, next) in zip(tokens, tokens.dropFirst()) where previous == next {
                repetitions += 1
                event("adjacent_repetition", span: span, speaker: segment.speakerId, ids: [segment.id],
                      value: 1, unit: next, status: "candidate", flags: ["not_clinical_detection"])
            }
            let separated = segment.rawText.lowercased().split(whereSeparator: \.isWhitespace)
            for (left, right) in zip(separated, separated.dropFirst()) {
                guard let text = restart(String(left), String(right)) else { continue }
                restarts += 1
                event("explicit_restart", span: span, speaker: segment.speakerId, ids: [segment.id],
                      value: 1, unit: text, status: "candidate", flags: ["not_clinical_detection"])
            }
        }
        metric("Filler candidates", nil, totalWords > 0 ? Double(fillers) * 100 / Double(totalWords) : nil, "per 100 words",
               denominator: Double(totalWords), method: "Longest exact common filler phrase; ASR omissions possible",
               unavailable: totalWords == 0 ? "No words recognized" : nil)
        let candidateDenominator = usesParakeetTimings ? timedPairs : totalWords
        let unavailable = candidateDenominator > 0 ? nil
            : (usesParakeetTimings ? "No eligible adjacent timed Parakeet word pairs" : "No words recognized")
        let timingRule = usesParakeetTimings ? "; same segment, nonoverlapping Parakeet word timings and gap ≤ 500 ms" : ""
        metric("Adjacent repetitions", nil, unavailable == nil ? Double(repetitions) : nil, "events",
               denominator: Double(candidateDenominator), method: "Consecutive identical words within a segment" + timingRule,
               unavailable: unavailable)
        metric("Explicit restart candidates", nil, unavailable == nil ? Double(restarts) : nil, "events",
               denominator: Double(candidateDenominator),
               method: "Dashed partial word followed by a longer matching word; ASR can omit disfluencies" + timingRule,
               unavailable: unavailable)
        metrics += PitchAnalysis.measure(samples16k: samples16k, timeline: timeline)
        return BehaviorReport(metrics: metrics, events: events, rollingPace: rollingPace, longPauseMs: pause,
                              mergeTurnGapMs: turn, interruptionMs: interruption)
    }
}
