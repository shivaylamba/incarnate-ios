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

    @Test func selfAssignedActionItemBecomesACommitment() throws {
        let ask = TranscriptChunk(turns: [
            TranscriptTurn(id: "s001", speaker: "A", text: "B, please upload the deck by Monday.", sourceCharacterOffset: 0),
            TranscriptTurn(id: "s002", speaker: "B", text: "Yes, I will upload the deck by Monday.", sourceCharacterOffset: 0),
        ])
        func item(_ owner: String?, _ rows: [String]) -> Finding {
            Finding(kind: .actionItem, description: "Upload the deck", ownerSpeakerId: owner,
                    evidence: rows.map { Evidence(segmentId: $0, quote: $0 == "s001" ? "please upload the deck" : "I will upload the deck") })
        }
        #expect(SemanticPipeline.validated(item("B", ["s001", "s002"]), in: ask, speakers: ["A", "B"])?.kind == .actionItem)
        #expect(SemanticPipeline.validated(item("B", ["s001"]), in: ask, speakers: ["A", "B"])?.kind == .actionItem)
        #expect(SemanticPipeline.validated(item(nil, ["s002"]), in: ask, speakers: ["A", "B"])?.kind == .actionItem)
        let relabelled = try #require(SemanticPipeline.validated(item("B", ["s002"]), in: ask, speakers: ["A", "B"]))
        #expect(relabelled.kind == .commitment)
        #expect(relabelled.ownerSpeakerId == "B")
        #expect(relabelled.status == .open)
    }

    /// The device miss: "I can review the budget if the numbers arrive today." labelled action_item.
    @Test func conditionalSelfAssignedOfferIsAnUncertainCommitment() throws {
        let rows = TranscriptChunk(turns: [
            TranscriptTurn(id: "s004", speaker: "B", text: "Who owns the budget for the next round?", sourceCharacterOffset: 0),
            TranscriptTurn(id: "s005", speaker: "A", text: "I can review the budget if the numbers arrive today.", sourceCharacterOffset: 0),
        ])
        let offer = Finding(kind: .actionItem, description: "Review the budget", ownerSpeakerId: "A",
                            evidence: [Evidence(segmentId: "s005", quote: "I can review the budget if the numbers arrive today.")])
        let result = try #require(SemanticPipeline.validated(offer, in: rows, speakers: ["A", "B"]))
        #expect(result.kind == .commitment)
        #expect(result.status == .uncertain)
    }

    /// Regression r01: "Please bring the new prototype to the review." given to its own speaker.
    @Test func selfAssignedRequestKeepsItsKindButLosesTheOwner() throws {
        let rows = TranscriptChunk(turns: [
            TranscriptTurn(id: "s006", speaker: "B", text: "Please bring the new prototype to the review.", sourceCharacterOffset: 0),
            TranscriptTurn(id: "s007", speaker: "B", text: "The weather is nice.", sourceCharacterOffset: 0),
        ])
        let request = Finding(kind: .actionItem, description: "Bring the prototype", ownerSpeakerId: "B",
                              evidence: [Evidence(segmentId: "s006", quote: "Please bring the new prototype")])
        let result = try #require(SemanticPipeline.validated(request, in: rows, speakers: ["A", "B"]))
        #expect(result.kind == .actionItem)
        #expect(result.ownerSpeakerId == nil)
        let statement = Finding(kind: .actionItem, description: "Weather", ownerSpeakerId: "B",
                                evidence: [Evidence(segmentId: "s007", quote: "The weather is nice.")])
        #expect(SemanticPipeline.validated(statement, in: rows, speakers: ["A", "B"]) == nil)
    }

    @Test func requestAndFirstPersonWords() {
        #expect(SemanticPipeline.isRequest("Could you send me the file?"))
        #expect(SemanticPipeline.isRequest("Please bring the new prototype"))
        #expect(SemanticPipeline.isRequest("You need to call the vendor"))
        #expect(!SemanticPipeline.isRequest("I can review the budget if you send the numbers"))
        #expect(SemanticPipeline.isFirstPerson("I\u{2019}ll send it"))
        #expect(!SemanticPipeline.isFirstPerson("We decided to use the blue prototype."))
    }

    /// Held-out t04/t00: refusals reported as open commitments.
    @Test func refusalsAreNotOpenCommitments() {
        #expect(SemanticPipeline.isRefusal("Then we wait for the revised draft. I won't send anything before that."))
        #expect(SemanticPipeline.isRefusal("I'd rather not take that on this week"))
        #expect(SemanticPipeline.isRefusal("I\u{2019}m not doing that."))
        #expect(!SemanticPipeline.isRefusal("I won't be late: I'll send it on Friday."))
        #expect(!SemanticPipeline.isRefusal("That's not something I said. Anyway, I will finalize the checklist tomorrow."))
        let rows = TranscriptChunk(turns: [
            TranscriptTurn(id: "s004", speaker: "Leo", text: "I won't send anything before that.", sourceCharacterOffset: 0),
        ])
        func commitment(_ status: FindingStatus) -> Finding {
            Finding(kind: .commitment, description: "x", ownerSpeakerId: "Leo", status: status,
                    evidence: [Evidence(segmentId: "s004", quote: "I won't send anything before that.")])
        }
        #expect(SemanticPipeline.validated(commitment(.uncertain), in: rows, speakers: ["Leo"]) == nil)
        #expect(SemanticPipeline.validated(commitment(.open), in: rows, speakers: ["Leo"]) == nil)
        #expect(SemanticPipeline.validated(commitment(.superseded), in: rows, speakers: ["Leo"]) != nil)
    }

    @Test func conditionWords() {
        #expect(SemanticPipeline.isConditional("I can review it if the numbers arrive"))
        #expect(SemanticPipeline.isConditional("Once legal signs, I'll send it"))
        #expect(SemanticPipeline.isConditional("I'll do it as long as we have time"))
        #expect(!SemanticPipeline.isConditional("I will send the pilot report on Friday."))
        #expect(!SemanticPipeline.isConditional("Send the gift card"))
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
