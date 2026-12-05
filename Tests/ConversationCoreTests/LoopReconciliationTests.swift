import Testing
@testable import ConversationCore

/// Regression tests for the 4 Dec 2026 feedback: completed promises and answered questions were
/// surfaced as open; suggestions and habits were reported as commitments.
struct LoopReconciliationTests {
    func conversation(_ rows: [(String, String)]) -> Conversation {
        Conversation(segments: rows.enumerated().map { index, row in
            Segment(id: String(format: "s%03d", index + 1), speakerId: row.0, rawText: row.1)
        })
    }
    func finding(_ kind: FindingKind, _ description: String, _ owner: String?, _ row: String, _ quote: String) -> Finding {
        Finding(kind: kind, description: description, ownerSpeakerId: owner, evidence: [Evidence(segmentId: row, quote: quote)])
    }

    @Test func promiseDoneLaterInTheMeetingIsClosed() throws {
        let c = conversation([("Asha", "I'll send the pilot deck to Priya before we finish."),
                              ("Ben", "Great. Can you also add the latency numbers?"),
                              ("Asha", "Sure, I'll add them tonight."),
                              ("Ben", "Let's move on to hiring."),
                              ("Asha", "Done, I just sent the deck to Priya.")])
        let result = LoopReconciliation.reconcile([
            finding(.commitment, "Send the pilot deck to Priya", "Asha", "s001", "I'll send the pilot deck to Priya"),
            finding(.actionItem, "Add the latency numbers", "Asha", "s002", "Can you also add the latency numbers?"),
        ], segments: c.segments)
        #expect(result[0].status == .resolved)
        #expect(result[0].evidence.map(\.segmentId) == ["s001", "s005"])
        #expect(result[1].status == .open)     // "I'll add them tonight" is a promise, not completion
    }

    /// Model output seen on the baseline: the action item cites the owner's acceptance, so the next
    /// utterance is a "done" about a different task. It must not close this one.
    @Test func doneAboutAnotherTaskDoesNotClose() {
        let c = conversation([("Asha", "I'll send the pilot deck to Priya before we finish."),
                              ("Ben", "Great. Can you also add the latency numbers?"),
                              ("Asha", "Sure, I'll add them tonight."),
                              ("Ben", "Let's move on to hiring."),
                              ("Asha", "Done, I just sent the deck to Priya.")])
        let result = LoopReconciliation.reconcile([
            Finding(kind: .actionItem, description: "Add the latency numbers", ownerSpeakerId: "Asha",
                    evidence: [Evidence(segmentId: "s002", quote: "Can you also add the latency numbers?"),
                               Evidence(segmentId: "s003", quote: "Sure, I'll add them tonight.")]),
            Finding(kind: .commitment, description: "Asha will send the pilot deck to Priya", ownerSpeakerId: "Asha",
                    evidence: [Evidence(segmentId: "s001", quote: "I'll send the pilot deck to Priya")]),
        ], segments: c.segments)
        #expect(result.map(\.status) == [.open, .resolved])
    }

    @Test func requestFulfilledLiveIsClosedButAcceptanceIsNot() {
        let c = conversation([("Cara", "Ben, can you share the dashboard link in the chat?"),
                              ("Ben", "Sure, one second."),
                              ("Ben", "Shared, it's in the chat now."),
                              ("Cara", "Thanks. Asha, please book the room for the retro next week."),
                              ("Asha", "Will do.")])
        let result = LoopReconciliation.reconcile([
            finding(.actionItem, "Share the dashboard link in the chat", "Ben", "s001", "can you share the dashboard link in the chat?"),
            finding(.actionItem, "Book the room for the retro", "Asha", "s004", "please book the room for the retro next week."),
        ], segments: c.segments)
        #expect(result.map(\.status) == [.resolved, .open])
    }

    @Test func answeredQuestionsCloseUnansweredStayOpen() {
        let c = conversation([("Ben", "When is the customer demo?"),
                              ("Asha", "The demo is on Thursday at ten."),
                              ("Ben", "Do we have budget for the offsite?"),
                              ("Cara", "Let me think."),
                              ("Asha", "Anyway, the venue looks fine."),
                              ("Cara", "Finance confirmed the offsite budget yesterday."),
                              ("Ben", "Who is handling the visa letters for the new hires?")])
        let result = LoopReconciliation.reconcile([
            finding(.openQuestion, "When is the customer demo", nil, "s001", "When is the customer demo?"),
            finding(.openQuestion, "Is there budget for the offsite", nil, "s003", "Do we have budget for the offsite?"),
            finding(.openQuestion, "Who is handling the visa letters", nil, "s007", "Who is handling the visa letters for the new hires?"),
        ], segments: c.segments)
        #expect(result.map(\.status) == [.resolved, .resolved, .open])
        #expect(result[1].evidence.last?.segmentId == "s006")
    }

    @Test func unrelatedLaterRowsDoNotCloseLoops() {
        let c = conversation([("Ben", "Who owns the billing migration?"),
                              ("Asha", "The demo went well yesterday."),
                              ("Asha", "I will update the forecast on Friday."),
                              ("Ben", "The weather is great.")])
        let result = LoopReconciliation.reconcile([
            finding(.openQuestion, "Who owns the billing migration", nil, "s001", "Who owns the billing migration?"),
            finding(.commitment, "Update the forecast", "Asha", "s003", "I will update the forecast on Friday."),
        ], segments: c.segments)
        #expect(result.map(\.status) == [.open, .open])
    }

    @Test func suggestionsHabitsAndWishesAreNotCommitments() {
        #expect(SemanticPipeline.isSuggestionOrHabit("We should probably think about pricing at some point."))
        #expect(SemanticPipeline.isSuggestionOrHabit("I usually review the dashboards on Mondays."))
        #expect(SemanticPipeline.isSuggestionOrHabit("It would be good to hire another designer."))
        #expect(SemanticPipeline.isSuggestionOrHabit("I'd like to get better at estimates."))
        #expect(!SemanticPipeline.isSuggestionOrHabit("I'll draft the pricing options by Wednesday."))
        #expect(!SemanticPipeline.isSuggestionOrHabit("We should ship it, so I'll do the release notes."))
        let chunk = TranscriptChunk(turns: [TranscriptTurn(id: "s001", speaker: "Ben", text: "I usually review the dashboards on Mondays.", sourceCharacterOffset: 0)])
        let habit = finding(.commitment, "Review the dashboards", "Ben", "s001", "I usually review the dashboards on Mondays.")
        #expect(SemanticPipeline.validated(habit, in: chunk, speakers: ["Ben"]) == nil)
        #expect(SemanticPipeline.validated(habit, in: chunk, speakers: ["Ben"], rules: .v23) != nil)
    }

    @Test func surfacedExcludesClosedItems() {
        let report = SemanticReport(model: "m", findings: [
            Finding(kind: .commitment, description: "a", status: .open, evidence: []),
            Finding(kind: .commitment, description: "b", status: .resolved, evidence: []),
            Finding(kind: .decision, description: "c", status: .superseded, evidence: []),
            Finding(kind: .commitment, description: "d", status: .uncertain, evidence: []),
        ], chunksProcessed: 1, chunksFailed: 0, rejectedFindings: 0, exampleCopies: 0, reclassified: 0, mergedFindings: 0,
           seconds: 0, failures: [])
        #expect(report.surfaced.map(\.description) == ["a", "d"])
        #expect(report.closed.map(\.description) == ["b", "c"])
    }

    /// Local 4B output on LoopsRegressionGold d01/d04: promises ("I'll add them tonight", "Will do") were
    /// labelled resolved. With nothing later reporting the work done they must stay outstanding.
    @Test func modelClosureWithoutCompletionIsReopened() {
        let d01 = conversation([("Asha", "I'll send the pilot deck to Priya before we finish."),
                                ("Ben", "Great. Can you also add the latency numbers?"),
                                ("Asha", "Sure, I'll add them tonight."),
                                ("Ben", "Let's move on to hiring."),
                                ("Asha", "Done, I just sent the deck to Priya.")])
        let latency = Finding(kind: .actionItem, description: "Asha will add the latency numbers.", ownerSpeakerId: "Asha",
                              dueText: "tonight", status: .resolved,
                              evidence: [Evidence(segmentId: "s002", quote: "Can you also add the latency numbers?"),
                                         Evidence(segmentId: "s003", quote: "Sure, I'll add them tonight.")])
        let deck = Finding(kind: .commitment, description: "I'll send the pilot deck to Priya before we finish.", ownerSpeakerId: "Asha",
                           status: .resolved, evidence: [Evidence(segmentId: "s001", quote: "I'll send the pilot deck to Priya"),
                                                         Evidence(segmentId: "s005", quote: "Done, I just sent the deck to Priya.")])
        let result = LoopReconciliation.reconcile([latency, deck], segments: d01.segments)
        #expect(result[0].status == .open)
        #expect(result[0].validation == LoopReconciliation.reopenedMarker)
        #expect(result[1].status == .resolved)

        let d04 = conversation([("Cara", "Ben, can you share the dashboard link in the chat?"),
                                ("Ben", "Sure, one second."),
                                ("Ben", "Shared, it's in the chat now."),
                                ("Cara", "Thanks. Asha, please book the room for the retro next week."),
                                ("Asha", "Will do.")])
        let room = Finding(kind: .actionItem, description: "Asha, please book the room for the retro next week.", ownerSpeakerId: "Asha",
                           dueText: "next week", status: .resolved,
                           evidence: [Evidence(segmentId: "s004", quote: "Asha, please book the room for the retro next week."),
                                      Evidence(segmentId: "s005", quote: "Will do.")])
        let link = Finding(kind: .actionItem, description: "Share the dashboard link in the chat", ownerSpeakerId: "Ben",
                           status: .resolved, evidence: [Evidence(segmentId: "s001", quote: "Ben, can you share the dashboard link in the chat?")])
        let reconciled = LoopReconciliation.reconcile([room, link], segments: d04.segments)
        #expect(reconciled[0].status == .open)
        #expect(reconciled[1].status == .resolved)
    }

    /// Only an owned promise or request is reopened. A handover with no owner ("Marketing will own it") and an
    /// agreement with no promise ("Fine by me, Contoso it is") keep the model's label (HeldOutGold t00, t07).
    @Test func handoverAndAgreementAreNotReopened() {
        let c = conversation([("Maya", "I said I'd write the press release, but I won't be doing that anymore. Marketing will own it."),
                              ("Leo", "We'll go with Contoso for the vendor."),
                              ("Maya", "Fine by me, Contoso it is.")])
        let handover = Finding(kind: .actionItem, description: "Marketing will own the press release.", status: .resolved,
                               evidence: [Evidence(segmentId: "s001", quote: "Marketing will own it.")])
        let agreement = Finding(kind: .commitment, description: "Fine by me, Contoso it is", ownerSpeakerId: "Maya", status: .resolved,
                                evidence: [Evidence(segmentId: "s003", quote: "Fine by me, Contoso it is.")])
        let result = LoopReconciliation.reconcile([handover, agreement], segments: c.segments)
        #expect(result.allSatisfy { $0.status == .resolved })
        #expect(result.allSatisfy { $0.validation != LoopReconciliation.reopenedMarker })
    }

    /// A completion reported in other words ("The contractor just replied") keeps the model's closure.
    @Test func closureReportedInOtherWordsIsKept() {
        let c = conversation([("Leo", "Do we know if the Android build is ready?"),
                              ("Priya", "Not yet. I'll find out from the contractor."),
                              ("Maya", "Okay."),
                              ("Priya", "The contractor just replied. The Android build is ready.")])
        let promise = Finding(kind: .commitment, description: "Priya committed to find out from the contractor about the Android build.",
                              ownerSpeakerId: "Priya", status: .resolved,
                              evidence: [Evidence(segmentId: "s002", quote: "I'll find out from the contractor."),
                                         Evidence(segmentId: "s004", quote: "The contractor just replied.")])
        #expect(LoopReconciliation.reconcile([promise], segments: c.segments)[0].status == .resolved)
    }

    /// Baseline output on HeldOutGold t00: a request the owner declined stayed open.
    @Test func declinedRequestIsNotPending() {
        let c = conversation([("Maya", "Leo, could you also look at the pricing page?"),
                              ("Leo", "I'd rather not take that on this week, I'm, like, fully booked."),
                              ("Maya", "Okay, then the pricing page waits until next sprint.")])
        let request = finding(.actionItem, "Look at the pricing page", "Leo", "s001", "Leo, could you also look at the pricing page?")
        let result = LoopReconciliation.reconcile([request], segments: c.segments)
        #expect(result[0].status == .superseded)
        #expect(result[0].evidence.map(\.segmentId) == ["s001", "s002"])
        // An accepted request stays open.
        let yes = conversation([("Maya", "Leo, could you also look at the pricing page?"), ("Leo", "Sure, I can do that this week.")])
        #expect(LoopReconciliation.reconcile([request], segments: yes.segments)[0].status == .open)
    }

    /// Baseline output on HeldOutGold t00: "Berlin first" (chunk 1) and "Lisbon instead" (chunk 2) were both open.
    @Test func laterDecisionSupersedesEarlierAcrossChunks() {
        let c = conversation([("Maya", "We decided last week to launch the pilot in Berlin first."),
                              ("Leo", "Okay."),
                              ("Priya", "Actually, change of plan, Berlin is too expensive. We'll launch the pilot in Lisbon instead."),
                              ("Maya", "Agreed, Lisbon it is.")])
        let berlin = finding(.decision, "Launch the pilot in Berlin first", nil, "s001", "launch the pilot in Berlin first")
        let lisbon = finding(.decision, "Launch the pilot in Lisbon instead of Berlin", nil, "s003", "We'll launch the pilot in Lisbon instead.")
        let unrelated = finding(.decision, "Hire a designer", nil, "s002", "Okay.")
        let result = LoopReconciliation.reconcile([berlin, lisbon, unrelated], segments: c.segments)
        #expect(result[0].status == .superseded)
        #expect(result[1].status == .open)
        #expect(result[2].status == .open)
    }
}
