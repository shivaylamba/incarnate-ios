import Testing
@testable import ConversationCore

struct EvaluationTests {
    @Test func editCountsAndEmptyDenominator() {
        let counts = Evaluation.wordError(reference: "Um, one two three.", prediction: "ONE four three!")
        #expect(counts.substitutions == 1)
        #expect(counts.deletions == 1)
        #expect(counts.insertions == 0)
        #expect(counts.rate == 0.5)
        #expect(Evaluation.wordError(reference: "", prediction: "a").rate == nil)
        #expect(Evaluation.wordError(reference: "Oh um yes", prediction: "Oh yes", fillerAware: false).rate == 0)
    }

    @Test func derMapsLabelsAndIncludesOverlap() throws {
        func span(_ id: String, _ start: Int, _ end: Int) -> SpeakerInterval {
            SpeakerInterval(speakerId: id, startMs: start, endMs: end)
        }
        let gold = [span("A", 0, 2000), span("B", 1000, 3000)]
        let exact = try Evaluation.diarizationError(reference: gold, prediction: [span("X", 1000, 3000), span("Y", 0, 2000)])
        #expect(exact.rate == 0)
        #expect(exact.overlapRecall == 1)
        let limited = try Evaluation.diarizationError(reference: gold, prediction: [span("one", 0, 3500)])
        #expect(limited.missedMs == 1000)
        #expect(limited.falseAlarmMs == 500)
        #expect(limited.confusionMs == 1000)
        #expect(limited.referenceSpeakerMs == 4000)
        #expect(limited.rate == 0.625)
        #expect(limited.overlapRecall == 0)
        #expect(limited.overlapPrecision == nil)
    }

    @Test func derUsesGlobalMappingWithMoreThanTwelveLabels() throws {
        let reference = [
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 1800),
            SpeakerInterval(speakerId: "B", startMs: 1800, endMs: 2700)
        ]
        let prediction = [
            SpeakerInterval(speakerId: "X", startMs: 0, endMs: 1000),
            SpeakerInterval(speakerId: "Y", startMs: 1000, endMs: 1800),
            SpeakerInterval(speakerId: "X", startMs: 1800, endMs: 2700)
        ] + (0..<12).map {
            SpeakerInterval(speakerId: "extra-\($0)", startMs: 2700 + $0 * 10, endMs: 2710 + $0 * 10)
        }
        let score = try Evaluation.diarizationError(reference: reference, prediction: prediction)
        #expect(score.confusionMs == 1000)
        #expect(score.falseAlarmMs == 120)
        let reversed = try Evaluation.diarizationError(reference: prediction, prediction: reference)
        #expect(reversed.confusionMs == 1000)
        #expect(reversed.missedMs == 120)
    }
}
