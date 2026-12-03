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
        // Repeated content words and arbitrary phrases are no longer candidates without filler-like use.
        #expect(!profile.candidates.contains { $0.phrase == "topic" })
        #expect(!profile.candidates.contains { $0.phrase == "i mean well" })
    }

    @Test func classifiesFillerAndLegitimateUse() {
        func usage(_ text: String, _ phrase: String) -> FillerUsage.Usage {
            let tokens = FillerUsage.tokens(Segment(id: "s", speakerId: "A", rawText: text))
            let words = phrase.split(separator: " ").map(String.init)
            let start = tokens.indices.first { i in i + words.count <= tokens.count && tokens[i..<(i + words.count)].map(\.word) == words }!
            return FillerUsage.classify(tokens, start: start, length: words.count)
        }
        #expect(usage("I like the blue one.", "like") == .legitimate)
        #expect(usage("It looks like rain.", "like") == .legitimate)
        #expect(usage("It was, like, five people.", "like") == .filler)
        #expect(usage("You know that we ship Friday.", "you know") == .legitimate)
        #expect(usage("We ship Friday, you know?", "you know") == .filler)
        #expect(usage("I mean, it works.", "i mean") == .filler)
        #expect(usage("I mean it.", "i mean") == .legitimate)
        #expect(usage("Thanks so much.", "so") == .legitimate)
        #expect(usage("So, what now?", "so") == .filler)
        #expect(usage("We launch Friday, right?", "right") == .filler)
        #expect(usage("That's the right answer.", "right") == .legitimate)
        #expect(usage("What kind of plan is it?", "kind of") == .legitimate)
        #expect(usage("Um, okay.", "um") == .filler)
    }

    @Test func discoversPersonalPhrasesBeyondTheList() throws {
        var profile = FillerProfile()
        profile.minimumWords = 50
        for index in 1...3 {
            // "at the end of the day" style personal tic, said in filler positions; "budget" is topic vocabulary.
            let mine = "Okay, to be fair, the budget is fine. The budget, to be fair, needs work. "
                + "We can ship, to be fair, on Friday. I like the budget plan and the budget review."
            let theirs = "The budget is late. The budget review is Monday. Send the budget please."
            try profile.add(Conversation(segments: [Segment(id: "a", speakerId: "A", rawText: mine),
                                                    Segment(id: "b", speakerId: "B", rawText: theirs)]),
                            confirmedSpeaker: "A", sourceKey: "\(index)")
        }
        let candidates = profile.candidates
        let personal = try #require(candidates.first { $0.phrase == "to be fair" })
        #expect(personal.discovered)
        #expect(personal.fillerUses >= 6 && personal.legitimateUses == 0)
        #expect(!personal.fillerExamples.isEmpty)
        #expect((personal.relativeToOthers ?? 0) >= 2)
        #expect(!candidates.contains { $0.phrase == "budget" })   // others say it as often: topic, not filler
        let like = try #require(candidates.first { $0.phrase == "like" })
        #expect(like.legitimateUses == 3 && like.fillerUses == 0 && !like.discovered)
    }
}
