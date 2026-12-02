import Testing
@testable import ConversationCore

struct CommitmentOwnerTests {
    let chunk = TranscriptChunk(turns: [
        TranscriptTurn(id: "s001", speaker: "A", text: "I will send the report Friday.", sourceCharacterOffset: 0),
        TranscriptTurn(id: "s002", speaker: "B", text: "Someone will need to handle the checklist.", sourceCharacterOffset: 0),
    ])
    func commitment(owner: String?, row: String, quote: String) -> Finding {
        Finding(kind: .commitment, description: "x", ownerSpeakerId: owner, evidence: [Evidence(segmentId: row, quote: quote)])
    }

    @Test func requiresTheSpeakerOfTheCitedRow() {
        #expect(SemanticPipeline.validated(commitment(owner: "A", row: "s001", quote: "I will send the report"), in: chunk, speakers: ["A", "B"]) != nil)
        #expect(SemanticPipeline.validated(commitment(owner: nil, row: "s002", quote: "handle the checklist"), in: chunk, speakers: ["A", "B"]) == nil)
        #expect(SemanticPipeline.validated(commitment(owner: "A", row: "s002", quote: "handle the checklist"), in: chunk, speakers: ["A", "B"]) == nil)
    }

    @Test func unlabelledRowsKeepTheOldBehaviour() {
        let unlabelled = TranscriptChunk(turns: [TranscriptTurn(id: "s001", speaker: nil, text: "I will go.", sourceCharacterOffset: 0)])
        #expect(SemanticPipeline.validated(commitment(owner: nil, row: "s001", quote: "I will go."), in: unlabelled, speakers: []) != nil)
    }

    @Test func v2PromptPutsTranscriptBeforeTheTask() throws {
        let m = try SemanticPrompt.focusedV2Messages(for: chunk, kind: .commitment)
        let transcript = try #require(m.user.range(of: "s001"))
        let task = try #require(m.user.range(of: "Task: extract ONLY commitment"))
        #expect(transcript.lowerBound < task.lowerBound)
        #expect(m.system == SemanticPrompt.focusedV2System)
    }
}
