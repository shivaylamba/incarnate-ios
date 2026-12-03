import Foundation
import Testing
@testable import ConversationCore

/// Synthetic vectors: angles stand in for voices.
struct RareSpeakerRecoveryTests {
    func v(_ degrees: Double) -> [Double] { [cos(degrees * .pi / 180), sin(degrees * .pi / 180), 0] }
    func span(_ s: Int, _ e: Int) -> MillisecondSpan { MillisecondSpan(s, e)! }

    /// Three people, the third speaking twice; clustering merged C into B.
    @Test func recoversAnAbsorbedRareSpeaker() {
        var intervals: [SpeakerInterval] = []
        var turns: [RareSpeakerRecovery.Turn] = []
        for i in 0..<6 {
            let a = span(i * 20_000, i * 20_000 + 5_000), b = span(i * 20_000 + 6_000, i * 20_000 + 11_000)
            intervals += [SpeakerInterval(speakerId: "S1", startMs: a.startMs, endMs: a.endMs),
                          SpeakerInterval(speakerId: "S2", startMs: b.startMs, endMs: b.endMs)]
            turns += [.init(span: a, speakerId: "S1", vector: v(0 + Double(i % 2) * 5)),
                      .init(span: b, speakerId: "S2", vector: v(90 + Double(i % 2) * 5))]
        }
        for start in [13_000, 53_000] {   // C's two short turns, labelled S2
            let c = span(start, start + 2_000)
            intervals.append(SpeakerInterval(speakerId: "S2", startMs: c.startMs, endMs: c.endMs))
            turns.append(.init(span: c, speakerId: "S2", vector: [0, -0.2, 1]))
        }
        let result = RareSpeakerRecovery.recover(intervals, turns: turns)
        #expect(result.recovered.keys.sorted() == ["S3"])
        #expect(result.recovered["S3"]?.map(\.startMs) == [13_000, 53_000])
        #expect(Set(result.intervals.map(\.speakerId)) == ["S1", "S2", "S3"])
        let reference = intervals.map { i in
            SpeakerInterval(speakerId: [13_000, 53_000].contains(i.startMs) ? "C" : (i.speakerId == "S1" ? "A" : "B"),
                            startMs: i.startMs, endMs: i.endMs)
        }
        #expect(SpeakerCoverage.measure(reference: reference, prediction: intervals).missedSpeakers == ["C"])
        #expect(SpeakerCoverage.measure(reference: reference, prediction: result.intervals).missedSpeakers.isEmpty)
    }

    @Test func leavesTwoWellSeparatedSpeakersAlone() {
        var intervals: [SpeakerInterval] = [], turns: [RareSpeakerRecovery.Turn] = []
        for i in 0..<6 {
            let s = span(i * 6_000, i * 6_000 + 5_000), id = i.isMultiple(of: 2) ? "S1" : "S2"
            intervals.append(SpeakerInterval(speakerId: id, startMs: s.startMs, endMs: s.endMs))
            turns.append(.init(span: s, speakerId: id, vector: v((id == "S1" ? 0 : 90) + Double(i) * 2)))
        }
        #expect(RareSpeakerRecovery.recover(intervals, turns: turns).recovered.isEmpty)
    }

    @Test func aSingleOddTurnIsNotASpeaker() {
        var intervals: [SpeakerInterval] = [], turns: [RareSpeakerRecovery.Turn] = []
        for i in 0..<4 {
            let s = span(i * 6_000, i * 6_000 + 5_000)
            intervals.append(SpeakerInterval(speakerId: "S1", startMs: s.startMs, endMs: s.endMs))
            turns.append(.init(span: s, speakerId: "S1", vector: i == 3 ? v(120) : v(0)))
        }
        #expect(RareSpeakerRecovery.recover(intervals, turns: turns).recovered.isEmpty)
    }

    @Test func coverageReportsExtraSplits() {
        let reference = [SpeakerInterval(speakerId: "A", startMs: 0, endMs: 10_000)]
        let prediction = [SpeakerInterval(speakerId: "S1", startMs: 0, endMs: 6_000), SpeakerInterval(speakerId: "S2", startMs: 6_000, endMs: 10_000)]
        let coverage = SpeakerCoverage.measure(reference: reference, prediction: prediction)
        #expect(coverage.missedSpeakers.isEmpty && coverage.extraSpeakers == ["S2"] && coverage.mapping == ["A": "S1"])
    }
}
