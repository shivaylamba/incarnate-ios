import Foundation
import Testing
@testable import ConversationCore

struct TimingEvaluationTests {
    let schedule = [SpeakerInterval(speakerId: "A", startMs: 200, endMs: 2_411),
                    SpeakerInterval(speakerId: "B", startMs: 4_600, endMs: 6_500)]
    let reference = "I will send the report. We decided."

    @Test func exactWordsScorePerfectly() {
        let words = [Word(text: "I", startMs: 200, endMs: 400), Word(text: "will", startMs: 400, endMs: 800),
                     Word(text: "send", startMs: 800, endMs: 1_200), Word(text: "the", startMs: 1_200, endMs: 1_500),
                     Word(text: "report.", startMs: 1_500, endMs: 2_411),
                     Word(text: "We", startMs: 4_600, endMs: 5_000), Word(text: "decided.", startMs: 5_000, endMs: 6_500)]
        let score = TimingEvaluation.score(schedule: schedule, referenceText: reference, words: words)
        #expect(score.goldPauses == 1 && score.pausesWithinTolerance == 1)
        #expect(score.pauseErrorsMs == [0])
        #expect(abs((score.wpmRelativeError ?? 1)) < 1e-9)
    }

    /// The device trace: "report." stretched to 4,240 ms hides most of the pause.
    @Test func stretchedWordMissesThePauseTolerance() {
        let words = [Word(text: "I", startMs: 200, endMs: 1_840), Word(text: "report.", startMs: 1_840, endMs: 4_240),
                     Word(text: "We", startMs: 4_600, endMs: 6_500)]
        let score = TimingEvaluation.score(schedule: schedule, referenceText: reference, words: words)
        #expect(score.matchedPauses == 1)
        #expect(score.pausesWithinTolerance == 0)
        #expect(score.pauseErrorsMs == [1_829])
        #expect(score.longestWordMs == 2_400)
    }

    @Test func traceSizeWithAndWithoutWords() throws {
        let conversation = Conversation(segments: [Segment(id: "s001", speakerId: "A", startMs: 0, endMs: 1_000, rawText: "Hello there",
                                                           words: [Word(text: "Hello", startMs: 0, endMs: 400), Word(text: "there", startMs: 400, endMs: 1_000)])],
                                        durationMs: 30_000)
        let size = try TraceSize.measure(conversation)
        #expect(size.bytesWithoutWords < size.bytes)
        #expect(size.bytesPerMinute == Double(size.bytes) * 2)
    }
}
