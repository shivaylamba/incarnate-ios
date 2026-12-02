import Testing
@testable import ConversationCore

struct WearerTests {
    @Test func fixedThresholdAndUnsafeEvidenceAbstain() throws {
        let template = try #require(WearerMatch.template([[2, 0], [1, 0], [3, 0]]))
        #expect(WearerMatch.decide([1, 0], template: template, durationMs: 3_000, overlap: false) == .wearer)
        #expect(WearerMatch.decide([0, 1], template: template, durationMs: 3_000, overlap: false) == .unknown)
        #expect(WearerMatch.decide([2, 1.3], template: template, durationMs: 3_000, overlap: false) == .abstain)
        #expect(WearerMatch.decide([1, 0], template: template, durationMs: 2_999, overlap: false) == .abstain)
        #expect(WearerMatch.decide([1, 0], template: template, durationMs: 3_000, overlap: true) == .abstain)
        #expect(WearerMatch.decide(nil, template: template, durationMs: 3_000, overlap: false) == .abstain)
        #expect(WearerMatch.decide([.infinity, 0], template: template, durationMs: 3_000, overlap: false) == .abstain)
        #expect(WearerMatch.template([[1, 0], [1, 0], [0]]) == nil)
    }
}
