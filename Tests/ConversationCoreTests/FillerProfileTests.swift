import Testing
@testable import ConversationCore

struct FillerProfileTests {
    @Test func profileGatesHistoryAndUsesOnlyConfirmedSpeaker() throws {
        var profile = FillerProfile()
        for index in 1...3 {
            let text = String(repeating: "topic ", count: 170) + " um um you know i mean well "
                + (index == 3 ? "you know" : "")
            let source = Conversation(segments: [
                Segment(id: "a", speakerId: "A", rawText: text),
                Segment(id: "b", speakerId: "B", rawText: "unrelated unrelated unrelated")
            ])
            try profile.add(source, confirmedSpeaker: "A", sourceKey: "\(index)")
            if index < 3 { #expect(!profile.ready) }
            if index == 3 {
                #expect(throws: ConversationError.self) { try profile.add(source, confirmedSpeaker: "A", sourceKey: "3") }
            }
        }
        #expect(profile.ready)
        #expect(!profile.candidates.contains { $0.phrase.contains("unrelated") })
        let candidate = try #require(profile.candidates.first { $0.phrase == "you know" })
        #expect(candidate.sessions == 3)
        #expect(candidate.examples.count == 3)
        #expect(candidate.latestPer100 > candidate.priorPer100)
        profile.review("you know", as: .dismissed)
        #expect(profile.candidates.first { $0.phrase == "you know" }?.review == .dismissed)
        #expect(profile.candidates.first { $0.phrase == "topic" }?.review == nil)
        #expect(profile.candidates.contains { $0.phrase == "i mean well" && !$0.seeded })
    }
}
