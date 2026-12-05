import Testing
@testable import ConversationCore

/// Hand-computed expectations for the statistics the team asked to validate (4 Dec 2026).
struct ConversationMetricTests {
    // 60 s recording. A speaks 0-10 s and 20-30 s; B speaks 9-15 s (1 s overlap with A) and 40-50 s.
    let conversation = Conversation(segments: [], speakerIntervals: [
        SpeakerInterval(speakerId: "A", startMs: 0, endMs: 10_000), SpeakerInterval(speakerId: "A", startMs: 20_000, endMs: 30_000),
        SpeakerInterval(speakerId: "B", startMs: 9_000, endMs: 15_000), SpeakerInterval(speakerId: "B", startMs: 40_000, endMs: 50_000),
    ], durationMs: 60_000, hasAudio: true, hasOverlapCoverage: true)

    func value(_ name: String, _ speaker: String? = nil) -> Double? {
        BehaviorAnalysis.analyze(conversation).metrics.first { $0.name == name && $0.speakerId == speaker }?.value
    }

    @Test func speechOverlapTurnsAndPauses() throws {
        // Anyone speaking: 0-15 s, 20-30 s, 40-50 s = 35 s of 60 s.
        #expect(abs(try #require(value("Speech")) - 35.0 / 60 * 100) < 1e-9)
        // 1 s of overlap over 35 s of speech.
        #expect(abs(try #require(value("Overlap share")) - 1.0 / 35 * 100) < 1e-9)
        // Turns: A at 0 and 20 s, B at 9 and 40 s = 4 turns in 1 minute.
        #expect(try #require(value("Turns per minute")) == 4)
        // Silences between anyone's speech: 15-20 s (5 s) and 30-40 s (10 s).
        #expect(try #require(value("Median pause")) == 7_500)
        #expect(try #require(value("Mean pause")) == 7_500)
    }

    @Test func talkTimeAndShareMatchTheTimeline() throws {
        #expect(try #require(value("Talk time", "A")) == 20_000)
        #expect(try #require(value("Talk time", "B")) == 16_000)
        #expect(abs(try #require(value("Talk share", "A")) - 20.0 / 36 * 100) < 1e-9)
        #expect(abs(try #require(value("Talk share", "B")) - 16.0 / 36 * 100) < 1e-9)
    }

    @Test func paceUsesSpeakerActiveMinutes() throws {
        // 150 words timed and attributed to A over A's 20 s of speech = 450 WPM by definition of the metric.
        let words = Array(repeating: "word", count: 150).joined(separator: " ")
        let timed = Conversation(segments: [Segment(id: "s001", speakerId: "A", startMs: 0, endMs: 10_000, rawText: words)],
                                 speakerIntervals: conversation.speakerIntervals, durationMs: 60_000, hasAudio: true,
                                 hasOverlapCoverage: true)
        let pace = try #require(BehaviorAnalysis.analyze(timed).metrics.first { $0.name == "Pace" && $0.speakerId == "A" }?.value)
        #expect(pace == 150 * 60_000 / 20_000)
    }
}
