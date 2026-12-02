import Foundation
import Testing
@testable import ConversationCore

struct TimelineTests {
    @Test func unionOverlapAndAttributionAreHalfOpen() {
        let input = [
            SpeakerInterval(speakerId: "A", startMs: 1000, endMs: 3000),
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 2000),
            SpeakerInterval(speakerId: "B", startMs: 2500, endMs: 3500),
            SpeakerInterval(speakerId: "C", startMs: 3000, endMs: 4000)
        ]
        let timeline = SpeakerTimeline(input)
        #expect(timeline.speakers["A"] == [MillisecondSpan(0, 3000)!])
        #expect(timeline.overlap() == [MillisecondSpan(2500, 3500)!])
        #expect(timeline.attribution(to: MillisecondSpan(2000, 2500)!).speaker == "A")
        #expect(timeline.attribution(to: MillisecondSpan(2600, 2800)!).speaker == nil)
        #expect(timeline.attribution(to: MillisecondSpan(3000, 3250)!).flag == "speaker_tie")
        #expect(timeline.attribution(to: MillisecondSpan(4000, 4100)!).flag == "insufficient_speaker_coverage")
    }

    /// Word timings measured on iPhone 15 (Parakeet TDT v3, alternating.wav): the strict rule left the
    /// word before each pause and the first word after it without a speaker.
    @Test func turnAttributionRecoversPauseEdgeWordsButNotTiesOrOverlap() {
        let timeline = SpeakerTimeline([
            SpeakerInterval(speakerId: "S1", startMs: 0, endMs: 2411),
            SpeakerInterval(speakerId: "S2", startMs: 4567, endMs: 6791),
            SpeakerInterval(speakerId: "S1", startMs: 17963, endMs: 20628)
        ])
        let friday = MillisecondSpan(1840, 4240)!, we = MillisecondSpan(4240, 4560)!, i = MillisecondSpan(17680, 18000)!
        #expect(timeline.attribution(to: friday).speaker == nil)
        #expect(timeline.attribution(to: we).speaker == nil)
        #expect(timeline.turnAttribution(to: friday) == ("S1", "speaker_majority_overlap"))
        #expect(timeline.turnAttribution(to: we) == ("S2", "speaker_nearest_activity"))
        #expect(timeline.turnAttribution(to: i).speaker == "S1")
        // Unchanged where the strict rule already decides.
        #expect(timeline.turnAttribution(to: MillisecondSpan(500, 900)!) == ("S1", nil))
        // Nothing within tolerance stays unattributed.
        #expect(timeline.turnAttribution(to: MillisecondSpan(11000, 11500)!).speaker == nil)

        let tied = SpeakerTimeline([
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 1000),
            SpeakerInterval(speakerId: "B", startMs: 2000, endMs: 3000)
        ])
        #expect(tied.turnAttribution(to: MillisecondSpan(1200, 1800)!).flag == "speaker_tie")

        let overlapped = SpeakerTimeline([
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 1000),
            SpeakerInterval(speakerId: "B", startMs: 500, endMs: 1000)
        ])
        #expect(overlapped.turnAttribution(to: MillisecondSpan(400, 2400)!).flag == "speaker_overlap")
    }

    @Test func deterministicTimedMetricsTrackCoverage() {
        let input = Conversation(segments: [
            Segment(id: "a1", speakerId: "A", startMs: 0, endMs: 2000, rawText: "Um I I mean"),
            Segment(id: "a2", speakerId: "A", startMs: 5000, endMs: 7000, rawText: "it is Tuesday"),
            Segment(id: "unattributed", startMs: 5500, endMs: 6000, rawText: "maybe")
        ], speakerIntervals: [
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 2000),
            SpeakerInterval(speakerId: "B", startMs: 1800, endMs: 3000),
            SpeakerInterval(speakerId: "B", startMs: 4100, endMs: 5500),
            SpeakerInterval(speakerId: "A", startMs: 5000, endMs: 7000)
        ], durationMs: 7500, hasOverlapCoverage: true)
        let result = BehaviorAnalysis.analyze(input)
        #expect(result.metrics.first { $0.name == "Pace" && $0.speakerId == "A" }?.value == 105)
        #expect(result.metrics.first { $0.name == "Overlap" }?.value == 700)
        #expect(result.metrics.first { $0.name == "Talk share" }?.denominator == 6600)
        #expect(result.events.contains { $0.type == "long_pause" && $0.qualityFlags.contains("other_speaker_active") })
        #expect(result.events.filter { $0.type == "interruption" }.count == 1)
        #expect(result.events.filter { $0.type == "filler" }.count == 2)
        #expect(result.events.filter { $0.type == "adjacent_repetition" }.count == 1)
    }

    @Test func untimedInputReportsUnavailableNotZero() {
        let report = BehaviorAnalysis.analyze(Conversation(segments: [Segment(id: "a", rawText: "summer is nice")]))
        #expect(report.metrics.first { $0.name == "Pace" }?.value == nil)
        #expect(report.metrics.first { $0.name == "Overlap" }?.value == nil)
        #expect(report.metrics.first { $0.name == "Filler candidates" }?.value == 0)
    }

    @Test func rollingPaceRequiresTenSecondsOfActiveCoverage() {
        let segment = Segment(id: "a", speakerId: "A", startMs: 2000, endMs: 16_000, rawText: "one two",
                              words: [Word(text: "one", startMs: 2000, endMs: 2200),
                                      Word(text: "two", startMs: 15_000, endMs: 15_200)])
        let report = BehaviorAnalysis.analyze(Conversation(segments: [segment], durationMs: 35_000))
        #expect(report.rollingPace.count == 1)
        #expect(report.rollingPace.first?.activeMs == 14_000)
        #expect(report.rollingPace.first?.attributedWords == 2)
    }

    @Test func reportsOnlyWrittenPartialWordRestarts() {
        let words = Segment(id: "a", rawText: "I I can re- review this well-known case — please go.")
        let report = BehaviorAnalysis.analyze(Conversation(segments: [words]))
        let restarts = report.events.filter { $0.type == "explicit_restart" }
        #expect(restarts.map(\.unit) == ["re- review"])
        #expect(restarts.first?.evidenceSegmentIds == ["a"])
        #expect(report.metrics.first { $0.name == "Pitch spread" }?.value == nil)
    }

    @Test func parakeetCandidatesUseWordBoundsAndRequireCloseNonoverlappingTimings() {
        let words = [
            Word(text: "I", startMs: 100, endMs: 200),
            Word(text: "I", startMs: 250, endMs: 350),
            Word(text: "re-", startMs: 400, endMs: 500),
            Word(text: "review", startMs: 550, endMs: 800),
            Word(text: "review", startMs: 750, endMs: 850),
            Word(text: "review", startMs: 1_400, endMs: 1_500),
            Word(text: "review")
        ]
        let segment = Segment(id: "a", speakerId: "S1", rawText: "I I re- review review review review",
                              words: words, timestampProvenance: "asr")
        let report = BehaviorAnalysis.analyze(Conversation(segments: [segment]))
        let candidates = report.events.filter { $0.qualityFlags.contains("parakeet_word_timings") }
        #expect(candidates.map(\.type) == ["adjacent_repetition", "explicit_restart"])
        #expect(candidates.map(\.startMs) == [100, 400])
        #expect(candidates.map(\.endMs) == [350, 800])
        #expect(candidates.allSatisfy { $0.evidenceSegmentIds == ["a"] && $0.speakerId == "S1" })
        #expect(report.metrics.first { $0.name == "Adjacent repetitions" }?.denominator == 3)
    }

    @Test func parakeetCandidatesDoNotFallBackToUntimedRawText() {
        let segment = Segment(id: "a", rawText: "I I re- review", timestampProvenance: "asr")
        let report = BehaviorAnalysis.analyze(Conversation(segments: [segment]))
        #expect(report.events.allSatisfy { $0.type != "adjacent_repetition" && $0.type != "explicit_restart" })
        #expect(report.metrics.first { $0.name == "Adjacent repetitions" }?.unavailable != nil)
    }

    @Test func pitchMeasuresOctaveAndAbstainsOnOverlapOrSilence() {
        let audio: [Float] = (0..<32_000).map { index in
            let hz = index < 16_000 ? 100.0 : 200.0
            return Float(0.2 * sin(2 * .pi * hz * Double(index) / 16_000))
        }
        let first = SpeakerInterval(speakerId: "A", startMs: 0, endMs: 2_000)
        let clean = PitchAnalysis.measure(samples16k: audio, timeline: SpeakerTimeline([first])).first
        #expect(abs((clean?.value ?? -100) - 12) < 0.1)
        let both = SpeakerTimeline([first, SpeakerInterval(speakerId: "B", startMs: 0, endMs: 2_000)])
        #expect(PitchAnalysis.measure(samples16k: audio, timeline: both).allSatisfy { $0.value == nil })
        let silence = PitchAnalysis.measure(samples16k: Array(repeating: 0, count: 32_000), timeline: SpeakerTimeline([first]))
        #expect(silence.first?.value == nil)
        #expect(silence.first?.coverage == 0)
    }
}
