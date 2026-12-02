import ConversationCore
import Testing

struct ReplaySpeakerTrackerTests {
    private func interval(_ label: String, _ start: Int, _ end: Int) -> SpeakerInterval {
        SpeakerInterval(speakerId: label, startMs: start, endMs: end)
    }

    @Test func matchesReorderedLabelsThenUsesCentroidsAfterAGap() throws {
        var tracker = ReplaySpeakerTracker()
        let first = tracker.map(window: try #require(MillisecondSpan(0, 10_000)), intervals: [
            interval("A", 0, 1_000), interval("B", 5_000, 6_000), interval("A", 7_000, 9_000),
        ], embeddings: ["A": [1, 0], "B": [0, 1]])
        #expect(first.map(\.speakerId) == ["S1", "S2", "S1"])
        let second = tracker.map(window: try #require(MillisecondSpan(5_000, 15_000)), intervals: [
            interval("A", 0, 1_000), interval("B", 2_000, 4_000),
        ], embeddings: [:])
        #expect(second.map(\.speakerId) == ["S2", "S1"])
        #expect(second.map(\.startMs) == [0, 2_000])
        let returning = tracker.map(window: try #require(MillisecondSpan(20_000, 30_000)), intervals: [
            interval("local", 1_000, 3_000), interval("new", 4_000, 6_000),
        ], embeddings: ["local": [0, 2], "new": [-1, 0]])
        #expect(returning.map(\.speakerId) == ["S2", "S3"])
    }

    @Test func doesNotForceAmbiguousOrDuplicateCentroidMatches() throws {
        var tracker = ReplaySpeakerTracker()
        _ = tracker.map(window: try #require(MillisecondSpan(0, 10_000)), intervals: [
            interval("A", 0, 3_000), interval("B", 3_000, 6_000),
        ], embeddings: ["A": [1, 0.25], "B": [1, -0.25]])
        let next = tracker.map(window: try #require(MillisecondSpan(15_000, 25_000)), intervals: [
            interval("local", 0, 2_000), interval("A", 2_000, 4_000), interval("B", 4_000, 6_000),
        ], embeddings: ["local": [1, 0], "A": [1, 0.25], "B": [1, 0.25]])
        let labels = next.map(\.speakerId)
        #expect(labels.first == "S3")
        #expect(labels.filter { $0 == "S1" }.count == 1)
        #expect(Set(labels).count == 3)
    }
}
