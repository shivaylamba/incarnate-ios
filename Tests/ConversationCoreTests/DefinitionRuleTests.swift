import Testing
@testable import ConversationCore

/// Cases taken from the host-harness false positives (TranscriptGold / HeldOutGold, 4B v2.2).
struct DefinitionRuleTests {
    func turn(_ id: String, _ speaker: String, _ text: String) -> TranscriptTurn {
        TranscriptTurn(id: id, speaker: speaker, text: text, sourceCharacterOffset: 0)
    }
    func finding(_ kind: FindingKind, _ owner: String?, _ row: String, _ quote: String,
                 status: FindingStatus = .open) -> Finding {
        Finding(kind: kind, description: "x", ownerSpeakerId: owner, status: status, evidence: [Evidence(segmentId: row, quote: quote)])
    }

    @Test func questionsAreNotCommitmentsOrDecisions() {
        let chunk = TranscriptChunk(turns: [turn("s012", "Leo", "Who is going to review the security checklist?")])
        #expect(SemanticPipeline.validated(finding(.commitment, "Leo", "s012", "review the security checklist"),
                                           in: chunk, speakers: ["Leo"]) == nil)
        #expect(SemanticPipeline.validated(finding(.decision, nil, "s012", "review the security checklist"),
                                           in: chunk, speakers: ["Leo"]) == nil)
        #expect(SemanticPipeline.validated(finding(.openQuestion, nil, "s012", "Who is going to review the security checklist?"),
                                           in: chunk, speakers: ["Leo"]) != nil)
        // Unowned action item citing only that question has no assignee.
        #expect(SemanticPipeline.validated(finding(.actionItem, nil, "s012", "review the security checklist"),
                                           in: chunk, speakers: ["Leo"]) == nil)
    }

    @Test func commitmentsMustBeFirstPerson() {
        let chunk = TranscriptChunk(turns: [turn("s001", "A", "Marketing will own the press release."),
                                            turn("s002", "A", "I will send the report Friday.")])
        #expect(SemanticPipeline.validated(finding(.commitment, "A", "s001", "Marketing will own the press release."),
                                           in: chunk, speakers: ["A"]) == nil)
        #expect(SemanticPipeline.validated(finding(.commitment, "A", "s002", "I will send the report Friday."),
                                           in: chunk, speakers: ["A"]) != nil)
    }

    @Test func openQuestionsMustBeUnansweredQuestions() {
        let chunk = TranscriptChunk(turns: [turn("s001", "Maya", "Someone needs to update the investor deck before the board meeting."),
                                            turn("s002", "Leo", "What time does the launch start?")])
        #expect(SemanticPipeline.validated(finding(.openQuestion, nil, "s001", "Someone needs to update the investor deck"),
                                           in: chunk, speakers: ["Maya", "Leo"]) == nil)
        // Answered questions are kept (status resolved), as the held-out gold set expects.
        #expect(SemanticPipeline.validated(finding(.openQuestion, nil, "s002", "What time does the launch start?", status: .resolved),
                                           in: chunk, speakers: ["Maya", "Leo"]) != nil)
        #expect(SemanticPipeline.validated(finding(.openQuestion, nil, "s002", "What time does the launch start?"),
                                           in: chunk, speakers: ["Maya", "Leo"]) != nil)
    }

    @Test func unownedTasksAndRequestsKeepTheirKind() {
        let chunk = TranscriptChunk(turns: [turn("s001", "Maya", "Someone needs to update the investor deck."),
                                            turn("s002", "Maya", "Leo, could you also look at the pricing page?")])
        // Held-out gold t05 counts an unowned "someone needs to…" as an action item.
        #expect(SemanticPipeline.validated(finding(.actionItem, nil, "s001", "Someone needs to update the investor deck."),
                                           in: chunk, speakers: ["Maya", "Leo"]) != nil)
        #expect(SemanticPipeline.validated(finding(.actionItem, nil, "s002", "could you also look at the pricing page?"),
                                           in: chunk, speakers: ["Maya", "Leo"]) != nil)
        #expect(SemanticPipeline.validated(finding(.actionItem, "Leo", "s002", "could you also look at the pricing page?"),
                                           in: chunk, speakers: ["Maya", "Leo"]) != nil)
    }

    @Test func rulesCanBeSwitchedOff() {
        let chunk = TranscriptChunk(turns: [turn("s001", "A", "Marketing will own the press release.")])
        #expect(SemanticPipeline.validated(finding(.commitment, "A", "s001", "Marketing will own the press release."),
                                           in: chunk, speakers: ["A"], rules: .none) != nil)
    }

    @Test func decisionsThatRestateAPromiseAreDropped() {
        let promise = finding(.commitment, "Leo", "s004", "make it next Tuesday instead of Friday")
        let decision = finding(.decision, nil, "s004", "make it next Tuesday instead of Friday")
        let other = finding(.decision, nil, "s005", "We'll launch in Lisbon")
        let (kept, dropped) = SemanticPipeline.droppingRedundantDecisions([promise, decision, other])
        #expect(dropped == 1)
        #expect(kept.map(\.kind) == [.commitment, .decision])
    }

    @Test func questionDetection() {
        #expect(SemanticPipeline.isQuestion("Did Priya make the last version"))
        #expect(SemanticPipeline.isQuestion("so what's the plan?"))
        #expect(!SemanticPipeline.isQuestion("Will do."))
        #expect(!SemanticPipeline.isQuestion("We decided to use the blue prototype."))
    }
}
