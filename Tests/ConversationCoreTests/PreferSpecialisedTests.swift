import Testing
@testable import ConversationCore

struct PreferSpecialisedTests {
    func f(_ kind: FindingKind, _ ids: [String]) -> Finding {
        Finding(kind: kind, description: kind.rawValue, evidence: ids.map { Evidence(segmentId: $0, quote: "q") })
    }

    @Test func specialisedCommitmentReplacesGeneralMisreading() {
        let general = [f(.objective, ["s001"]), f(.decision, ["s003"]), f(.commitment, ["s003"])]
        let specialised = [f(.commitment, ["s003"])]
        let merged = SemanticPipeline.preferSpecialised(general: general, specialised: specialised, specialisedKinds: [.commitment])
        #expect(merged.map(\.kind) == [.objective, .commitment])
    }

    @Test func otherKindsFromTheSpecialisedPassDoNotSuppressGeneralFindings() {
        // Both passes found the same decision; only the general one survives the kind filter.
        let merged = SemanticPipeline.preferSpecialised(general: [f(.decision, ["s002"])],
                                                        specialised: [f(.decision, ["s002"]), f(.commitment, ["s003"])],
                                                        specialisedKinds: [.commitment])
        #expect(merged.map(\.kind) == [.decision, .commitment])
    }

    @Test func keepsGeneralFindingsWithTheirOwnEvidence() {
        let general = [f(.decision, ["s002", "s003"])]
        let merged = SemanticPipeline.preferSpecialised(general: general, specialised: [f(.commitment, ["s003"])],
                                                        specialisedKinds: [.commitment])
        #expect(merged.map(\.kind) == [.decision, .commitment])
        #expect(SemanticPipeline.preferSpecialised(general: general, specialised: [], specialisedKinds: [.commitment]).count == 1)
    }
}
