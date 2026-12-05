import Testing
@testable import ConversationCore

struct WordFrequencyTests {
    let conversation = Conversation(segments: [
        Segment(id: "s001", speakerId: "S1", rawText: "So, you know, the budget is fine. You know the budget!"),
        Segment(id: "s002", speakerId: "S2", rawText: "The budget? I don't know."),
        Segment(id: "s003", speakerId: "S1", rawText: "Don't worry about the budget."),
    ])

    @Test func punctuationIsRemovedAndCountsAreExact() {
        #expect(WordFrequency.words("Budget, budget! Don’t-stop.") == ["budget", "budget", "don't", "stop"])
        let unigrams = WordFrequency.counts(conversation, length: 1)
        #expect(unigrams.first == WordFrequency.Entry(phrase: "budget", count: 4, bySpeaker: ["S1": 3, "S2": 1]))
        #expect(!unigrams.contains { $0.phrase == "the" })
    }

    @Test func bigramsTrigramsAndSpeakerFilter() {
        let bigrams = WordFrequency.counts(conversation, length: 2)
        #expect(bigrams.contains { $0.phrase == "the budget" && $0.count == 4 })
        // "you know" stays (a discourse marker); phrases made only of function words do not.
        #expect(bigrams.contains { $0.phrase == "you know" && $0.count == 2 })
        #expect(bigrams.allSatisfy { !$0.phrase.split(separator: " ").map(String.init).allSatisfy(WordFrequency.commonWords.contains) })
        #expect(WordFrequency.counts(conversation, length: 2, hideCommon: false, minimumCount: 1).contains { $0.phrase == "is fine" })
        let s2 = WordFrequency.counts(conversation, length: 2, speaker: "S2", minimumCount: 1)
        #expect(s2.allSatisfy { $0.bySpeaker.keys.allSatisfy { $0 == "S2" } })
        let trigrams = WordFrequency.counts(conversation, length: 3, hideCommon: false, minimumCount: 2)
        #expect(trigrams.contains { $0.phrase == "you know the" })
    }
}

struct LongPhraseTests {
    @Test func phrasesLongerThanThreeWordsAndCustomPhrases() {
        let conversation = Conversation(segments: [
            Segment(id: "s001", speakerId: "A", rawText: "At the end of the day, we ship. At the end of the day it works."),
            Segment(id: "s002", speakerId: "B", rawText: "To be honest, at the end of the day I agree."),
        ])
        let fives = WordFrequency.counts(conversation, length: 5, hideCommon: false)
        #expect(fives.first == WordFrequency.Entry(phrase: "at the end of the", count: 3, bySpeaker: ["A": 2, "B": 1]))
        let custom = WordFrequency.customCounts(conversation, phrases: ["At the end of the day", "to be honest", "moving forward"])
        #expect(custom.map(\.phrase) == ["at the end of the day", "to be honest", "moving forward"])
        #expect(custom.map(\.count) == [3, 1, 0])
        #expect(WordFrequency.customCounts(conversation, phrases: ["to be honest"], speaker: "A").first?.count == 0)
    }

    @Test func customPhrasesAreTrackedInTheFillerProfile() throws {
        var profile = FillerProfile()
        profile.minimumSessions = 2
        profile.minimumWords = 10
        profile.customPhrases = ["at the end of the day"]
        for index in 1...2 {
            try profile.add(Conversation(segments: [
                Segment(id: "a", speakerId: "A", rawText: "We ship on Friday, at the end of the day, it is fine and ready."),
                Segment(id: "b", speakerId: "B", rawText: "Sounds good to me, the release looks fine."),
            ]), confirmedSpeaker: "A", sourceKey: "\(index)")
        }
        let candidate = try #require(profile.candidates.first)
        #expect(candidate.phrase == "at the end of the day" && candidate.custom)
        #expect(candidate.fillerUses == 2)   // set off by commas both times
    }
}
