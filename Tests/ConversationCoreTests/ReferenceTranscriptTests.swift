import Foundation
import Testing
@testable import ConversationCore

struct ReferenceTranscriptTests {
    // Shape of an AssemblyAI transcript with speaker_labels (values invented for the test).
    let json = """
    {"text":"Um I will send it. Uh huh.","words":[
     {"text":"Um","start":100,"end":300,"confidence":0.9,"speaker":"A"},
     {"text":"I","start":320,"end":400,"confidence":0.9,"speaker":"A"},
     {"text":"will","start":400,"end":600,"confidence":0.9,"speaker":"A"},
     {"text":"send","start":600,"end":900,"confidence":0.9,"speaker":"A"},
     {"text":"it.","start":900,"end":1100,"confidence":0.9,"speaker":"A"},
     {"text":"Uh","start":2000,"end":2200,"confidence":0.9,"speaker":"B"},
     {"text":"huh.","start":2200,"end":2400,"confidence":0.9,"speaker":"B"}]}
    """

    @Test func parsesWordsAndBuildsSpeakerTurns() throws {
        let reference = try ReferenceTranscript.assemblyAI(Data(json.utf8))
        #expect(reference.words.count == 7)
        #expect(reference.speakerIntervals.map(\.speakerId) == ["A", "B"])
        #expect(reference.speakerIntervals.first?.startMs == 100 && reference.speakerIntervals.first?.endMs == 1_100)
    }

    @Test func scoresTimingAndFillerLoss() throws {
        let reference = try ReferenceTranscript.assemblyAI(Data(json.utf8))
        // Ours dropped "Um" and the backchannel, with starts 50 ms late.
        let ours = Conversation(segments: [Segment(id: "s001", speakerId: "S1", startMs: 370, endMs: 1_150, rawText: "I will send it.",
            words: [Word(text: "I", startMs: 370, endMs: 450), Word(text: "will", startMs: 450, endMs: 650),
                    Word(text: "send", startMs: 650, endMs: 950), Word(text: "it.", startMs: 950, endMs: 1_150)])],
            speakerIntervals: [SpeakerInterval(speakerId: "S1", startMs: 370, endMs: 1_150)])
        let score = ReferenceScore.score(reference: reference, conversation: ours)
        #expect(score.alignedWords == 4)
        #expect(score.medianStartErrorMs == 50)
        #expect(score.referenceFillers == 2 && score.recoveredFillers == 0)  // "Um" and the "Uh" of "Uh huh"
        #expect(score.wordError.deletions == 3)
        #expect(score.diarizationError != nil)
    }

    @Test func rejectsOtherJSON() {
        #expect(throws: ConversationError.self) { try ReferenceTranscript.assemblyAI(Data("{\"text\":\"hi\"}".utf8)) }
    }
}

struct DeepgramReferenceTests {
    let json = """
    {"metadata":{},"results":{"channels":[{"alternatives":[{"transcript":"I will send it. Who owns the budget?","words":[
     {"word":"i","punctuated_word":"I","start":0.1,"end":0.2,"speaker":0},
     {"word":"will","punctuated_word":"will","start":0.2,"end":0.4,"speaker":0},
     {"word":"send","punctuated_word":"send","start":0.4,"end":0.7,"speaker":0},
     {"word":"it","punctuated_word":"it.","start":0.7,"end":0.9,"speaker":0},
     {"word":"who","punctuated_word":"Who","start":2.0,"end":2.2,"speaker":1},
     {"word":"owns","punctuated_word":"owns","start":2.2,"end":2.5,"speaker":1},
     {"word":"the","punctuated_word":"the","start":2.5,"end":2.6,"speaker":1},
     {"word":"budget","punctuated_word":"budget?","start":2.6,"end":3.0,"speaker":1}]}]}]}}
    """

    @Test func parsesDeepgramAndBuildsAConversation() throws {
        let reference = try ReferenceTranscript.load(Data(json.utf8))
        #expect(reference.words.count == 8)
        #expect(reference.speakerIntervals.map(\.speakerId) == ["D0", "D1"])
        let conversation = reference.conversation()
        #expect(conversation.segments.map(\.rawText) == ["I will send it.", "Who owns the budget?"])
        #expect(conversation.segments.map(\.speakerId) == ["D0", "D1"])
    }

    @Test func semanticAgreementMatchesByKindAndTime() throws {
        let reference = try ReferenceTranscript.load(Data(json.utf8)).conversation()
        let ours = Conversation(segments: [Segment(id: "s001", speakerId: "S1", startMs: 150, endMs: 900, rawText: "I will send it."),
                                           Segment(id: "s002", speakerId: "S2", startMs: 2_050, endMs: 3_000, rawText: "Who owns the budget?")])
        func f(_ kind: FindingKind, _ row: String) -> Finding { Finding(kind: kind, description: "x", evidence: [Evidence(segmentId: row, quote: "x")]) }
        let agreement = SemanticAgreement.compare(ours: [f(.commitment, "s001"), f(.decision, "s002")], in: ours,
                                                  reference: [f(.commitment, reference.segments[0].id), f(.openQuestion, reference.segments[1].id)],
                                                  in: reference)
        #expect(agreement.matched == 1)
        #expect(agreement.byKind["commitment"] == [1, 1, 1])
        #expect(agreement.byKind["open_question"] == [0, 1, 0])
    }
}
