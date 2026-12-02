import Foundation
import Testing
@testable import ConversationCore

/// Synthetic vectors only. Angles stand in for voices: the same room makes everyone's vectors
/// close (high absolute cosines), which is the case a fixed threshold gets wrong.
struct WearerSessionTests {
    func v(_ degrees: Double) -> [Double] { [cos(degrees * .pi / 180), sin(degrees * .pi / 180), 0.5] }
    let template: [Double] = [1, 0, 0.5]

    @Test func picksOneSpeakerByMarginEvenWhenAllScoresAreHigh() {
        // Every centroid is above 0.9 cosine, so a fixed 0.90 window threshold would accept all.
        let speakers = [WearerSession.Speaker(speakerId: "S1", centroid: v(5), cleanMs: 20_000),
                        WearerSession.Speaker(speakerId: "S2", centroid: v(30), cleanMs: 20_000)]
        let decision = WearerSession.decideSession(template: template, speakers: speakers)
        #expect(decision.wearerSpeakerId == "S1")
        #expect(WearerSession.decideWindow(v(6), template: template, windowSpeakerId: "S1", session: decision,
                                           speakers: speakers, durationMs: 3_000) == .wearer)
        #expect(WearerSession.decideWindow(v(29), template: template, windowSpeakerId: "S2", session: decision,
                                           speakers: speakers, durationMs: 3_000) == .unknown)
        // A wearer-cluster window that sounds like the other speaker (diarization leak) abstains.
        #expect(WearerSession.decideWindow(v(28), template: template, windowSpeakerId: "S1", session: decision,
                                           speakers: speakers, durationMs: 3_000) == .abstain)
    }

    @Test func abstainsWhenTwoSpeakersAreEquallyClose() {
        let speakers = [WearerSession.Speaker(speakerId: "S1", centroid: v(10), cleanMs: 20_000),
                        WearerSession.Speaker(speakerId: "S2", centroid: v(-10), cleanMs: 20_000)]
        guard case .abstain = WearerSession.decideSession(template: template, speakers: speakers) else {
            Issue.record("expected abstain"); return
        }
    }

    @Test func absentWearerAndInsufficientSpeech() {
        let far = [WearerSession.Speaker(speakerId: "S1", centroid: [0, 0, 1], cleanMs: 20_000)]
        #expect(WearerSession.decideSession(template: [1, 0, 0], speakers: far) == .absent(bestScore: 0))
        let short = [WearerSession.Speaker(speakerId: "S1", centroid: v(0), cleanMs: 7_999)]
        let decision = WearerSession.decideSession(template: template, speakers: short)
        #expect(decision == .needsMoreSpeech(speakerId: "S1", cleanMs: 7_999, requiredMs: 8_000))
        #expect(decision.summary.hasPrefix("Need 1 more second of your voice"))
        // Device clip: 2.4 s of clean speech.
        let device = WearerSession.decideSession(template: template,
                                                 speakers: [WearerSession.Speaker(speakerId: "S1", centroid: v(0), cleanMs: 2_400)])
        #expect(device.summary.hasPrefix("Need 6 more seconds of your voice"))
        #expect(WearerSession.decideWindow(v(0), template: template, windowSpeakerId: "S1", session: device,
                                           speakers: short, durationMs: 3_000) == .abstain)
    }

    @Test func windowsNeedAttributionDurationAndAVector() {
        let speakers = [WearerSession.Speaker(speakerId: "S1", centroid: v(0), cleanMs: 20_000)]
        let decision = WearerSession.decideSession(template: template, speakers: speakers)
        #expect(decision.wearerSpeakerId == "S1")
        #expect(WearerSession.decideWindow(v(0), template: template, windowSpeakerId: nil, session: decision,
                                           speakers: speakers, durationMs: 3_000) == .abstain)
        #expect(WearerSession.decideWindow(v(0), template: template, windowSpeakerId: "S1", session: decision,
                                           speakers: speakers, durationMs: 2_999) == .abstain)
        #expect(WearerSession.decideWindow(nil, template: template, windowSpeakerId: "S1", session: decision,
                                           speakers: speakers, durationMs: 3_000) == .abstain)
    }

    @Test func centeringAndCentroids() throws {
        #expect(WearerSession.centroid([[1, 0], [0, 1]]).map { $0.map { ($0 * 1e6).rounded() / 1e6 } } == [0.707107, 0.707107])
        #expect(WearerSession.centroid([[1, 0], [0]]) == nil)
        let c = try #require(WearerSession.centered([2, 1], mean: [1, 1]))
        #expect(c == [1, 0])
        #expect(WearerSession.centered([1, 1], mean: [1]) == nil)
    }
}

struct SoloSpanTests {
    @Test func removesOtherSpeakersActivity() {
        let timeline = SpeakerTimeline([
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 10_000, timestampProvenance: "test"),
            SpeakerInterval(speakerId: "B", startMs: 2_000, endMs: 3_000, timestampProvenance: "test"),
            SpeakerInterval(speakerId: "B", startMs: 9_000, endMs: 12_000, timestampProvenance: "test"),
        ])
        #expect(timeline.soloSpans(for: "A") == [MillisecondSpan(0, 2_000)!, MillisecondSpan(3_000, 9_000)!])
        #expect(timeline.soloSpans(for: "B") == [MillisecondSpan(10_000, 12_000)!])
        #expect(timeline.soloSpans(for: "C").isEmpty)
    }
}
