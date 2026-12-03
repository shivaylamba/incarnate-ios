import Testing
@testable import ConversationCore

struct WordGroupingTests {
    func token(_ text: String, _ start: Int, _ end: Int) -> ASRToken {
        ASRToken(text: text, span: MillisecondSpan(start, end), confidence: 0.9)
    }

    @Test func punctuationDoesNotExtendAWord() throws {
        let words = ASRWordGrouping.words([token(" Fri", 1840, 2100), token("day", 2100, 2400), token(".", 2400, 4240)])
        let word = try #require(words.first)
        #expect(words.count == 1)
        #expect(word.word.text == "Friday.")
        #expect(word.word.startMs == 1840 && word.word.endMs == 2400)
        #expect(!word.trimmed)
    }

    /// Device trace: "Friday." 1840-4240 ms against speaker activity ending at 2411 ms.
    @Test func wordSpansAreClampedToSpeechThenCapped() throws {
        let stretched = [token(" Friday", 1840, 4240)]
        let clamped = try #require(ASRWordGrouping.words(stretched, speech: [MillisecondSpan(200, 2411)!]).first)
        #expect(clamped.word.startMs == 1840 && clamped.word.endMs == 2411)
        #expect(clamped.trimmed)
        let capped = try #require(ASRWordGrouping.words(stretched).first)
        #expect(capped.word.endMs == 1840 + ASRWordGrouping.maxWordMs)
        #expect(capped.trimmed)
    }

    @Test func rowsSplitAtSentenceEndsNotMidSentence() {
        let timeline = SpeakerTimeline([SpeakerInterval(speakerId: "A", startMs: 0, endMs: 60_000)])
        // Two 10-word sentences then a 20-word one: the old rule cut the third sentence at word 24.
        let sentences = [10, 10, 20]
        var tokens: [ASRToken] = []
        var t = 0
        for (index, length) in sentences.enumerated() {
            for word in 0..<length {
                tokens.append(token(" w\(index)\(word)" + (word == length - 1 ? "." : ""), t, t + 200))
                t += 250
            }
        }
        let rows = ASRWordGrouping.segments(tokens, timeline: timeline, fallbackText: "")
        #expect(rows.map { $0.words.count } == [20, 20])
        #expect(rows.allSatisfy { $0.rawText.hasSuffix(".") })
        #expect(rows.allSatisfy { $0.speakerId == "A" })
    }

    @Test func rowsSplitOnSpeakerChangeAndFlagTrims() {
        let timeline = SpeakerTimeline([
            SpeakerInterval(speakerId: "A", startMs: 0, endMs: 2_411),
            SpeakerInterval(speakerId: "B", startMs: 4_600, endMs: 6_500),
        ])
        let rows = ASRWordGrouping.segments([
            token(" I", 200, 400), token(" will", 400, 800), token(" go", 800, 1_840), token(" Friday", 1_840, 4_240),
            token(".", 4_240, 4_250), token(" We", 4_250, 4_593), token(" decided", 4_600, 5_200),
        ], timeline: timeline, fallbackText: "")
        #expect(rows.map(\.speakerId) == ["A", "B"])
        #expect(rows.map(\.rawText) == ["I will go Friday.", "We decided"])
        #expect(rows[0].qualityFlags?.contains("word_span_trimmed") == true)
        #expect(rows.flatMap(\.words).allSatisfy { ($0.endMs ?? 0) - ($0.startMs ?? 0) <= ASRWordGrouping.maxWordMs })
    }

    @Test func untimedOutputFallsBackToText() {
        let rows = ASRWordGrouping.segments([], timeline: SpeakerTimeline([]), fallbackText: "hello there")
        #expect(rows.map(\.rawText) == ["hello there"])
    }
}

struct ReadabilityTests {
    @Test func sentencePieceMarkerStartsAWord() {
        let words = ASRWordGrouping.words([ASRToken(text: "\u{2581}pi", span: MillisecondSpan(0, 100)),
                                           ASRToken(text: "lot", span: MillisecondSpan(100, 200)),
                                           ASRToken(text: "\u{2581}report", span: MillisecondSpan(200, 500))])
        #expect(words.map(\.word.text) == ["pilot", "report"])
    }

    @Test func wordsGluedAtSentencePunctuationAreSplit() {
        let words = ASRWordGrouping.words([ASRToken(text: " Friday.We", span: MillisecondSpan(0, 900)),
                                           ASRToken(text: " 3.5", span: MillisecondSpan(900, 1_000)),
                                           ASRToken(text: " e.g.", span: MillisecondSpan(1_000, 1_100))])
        #expect(words.map(\.word.text) == ["Friday.", "We", "3.5", "e.g."])
        #expect(words[0].word.endMs == words[1].word.startMs)
    }

    @Test func appleRunsBecomeWordsNotRows() {
        let runs: [(text: String, span: MillisecondSpan?, confidence: Float?)] = [
            ("I", MillisecondSpan(0, 100), nil), (" will", MillisecondSpan(100, 300), nil),
            (" send", MillisecondSpan(300, 500), nil), (" it", MillisecondSpan(500, 600), nil), (".", nil, nil)]
        let tokens = ASRWordGrouping.tokens(fromRuns: runs)
        let timeline = SpeakerTimeline([SpeakerInterval(speakerId: "S1", startMs: 0, endMs: 1_000)])
        let rows = ASRWordGrouping.segments(tokens, timeline: timeline, fallbackText: "")
        #expect(rows.count == 1)
        #expect(rows.first?.rawText == "I will send it.")
    }

    @Test func turnsMergeRowsAndKeepRawText() {
        let conversation = Conversation(segments: [
            Segment(id: "s001", speakerId: "S1", startMs: 0, endMs: 2_000, rawText: "so um i think we should go"),
            Segment(id: "s002", speakerId: "S1", startMs: 2_500, endMs: 4_000, rawText: "with the blue one ."),
            Segment(id: "s003", speakerId: "S2", startMs: 4_200, endMs: 5_000, rawText: "agreed"),
        ])
        let turns = TranscriptFormatting.turns(conversation)
        #expect(turns.count == 2)
        #expect(turns[0].text == "So um I think we should go with the blue one.")
        #expect(turns[0].segmentIds == ["s001", "s002"])
        #expect(turns[1].text == "Agreed.")
        #expect(conversation.segments[0].rawText == "so um i think we should go")
    }
}
