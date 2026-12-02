import ConversationCore
import Testing

@Suite struct SpeakerTurnClusteringTests {
    @Test func repeatedVoicesNeedNotSpeakEqually() {
        let labels = SpeakerTurnClustering.labels(vectors: [
            [1, 0], [0, 1], [1, 0.1], [0.1, 1], [1, -0.1],
        ], expectedSpeakers: 2)
        #expect(labels == [1, 2, 1, 2, 1])
    }

    @Test func rejectsSingletonAndIndistinguishableClusters() {
        #expect(SpeakerTurnClustering.labels(vectors: [[1, 0], [1, 0.1], [1, -0.1], [0, 1]], expectedSpeakers: 2) == nil)
        #expect(SpeakerTurnClustering.labels(vectors: [[1, 0], [1, 0], [1, 0], [1, 0]], expectedSpeakers: 2) == nil)
    }

    @Test func estimatesCountOnlyForRepeatedAndSeparatedTurns() {
        #expect(SpeakerTurnClustering.labels(vectors: [
            [1, 0, 0], [0, 1, 0], [0, 0, 1], [1, 0.1, 0], [0.1, 1, 0], [0.1, 0, 1],
        ]) == [1, 2, 3, 1, 2, 3])
        #expect(SpeakerTurnClustering.labels(vectors: [[1, 0], [0, 1], [1, 0.1], [1, -0.1]]) == nil)
        #expect(SpeakerTurnClustering.labels(vectors: Array(repeating: [1, 0], count: 6)) == nil)
    }
}
