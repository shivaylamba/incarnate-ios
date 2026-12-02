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
