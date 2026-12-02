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

    @Test func selfAssignedActionItemIsRejected() {
        let ask = TranscriptChunk(turns: [
            TranscriptTurn(id: "s001", speaker: "A", text: "B, please upload the deck by Monday.", sourceCharacterOffset: 0),
            TranscriptTurn(id: "s002", speaker: "B", text: "Yes, I will upload the deck by Monday.", sourceCharacterOffset: 0),
        ])
        func item(_ owner: String?, _ rows: [String]) -> Finding {
            Finding(kind: .actionItem, description: "Upload the deck", ownerSpeakerId: owner,
                    evidence: rows.map { Evidence(segmentId: $0, quote: $0 == "s001" ? "please upload the deck" : "I will upload the deck") })
        }
        #expect(SemanticPipeline.validated(item("B", ["s001", "s002"]), in: ask, speakers: ["A", "B"]) != nil)
        #expect(SemanticPipeline.validated(item("B", ["s001"]), in: ask, speakers: ["A", "B"]) != nil)
        #expect(SemanticPipeline.validated(item("B", ["s002"]), in: ask, speakers: ["A", "B"]) == nil)
        #expect(SemanticPipeline.validated(item(nil, ["s002"]), in: ask, speakers: ["A", "B"]) != nil)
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
