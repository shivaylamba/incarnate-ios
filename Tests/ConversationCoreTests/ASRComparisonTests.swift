import Testing
@testable import ConversationCore

@Suite struct ASRComparisonTests {
    @Test func formattingDifferencesAreNotErrors() {
        let reference = "OK, I'm sending 3 slides tomorrow."
        let comparison = ASRComparison.compare(systems: ["parakeet": ("okay i am sending three slides tomorrow", 1.0)],
                                               references: ["human": reference])
        #expect(comparison.rows.count == 1)
        #expect(comparison.rows[0].wordError.rate == 0)
    }

    @Test func prefersHumanReferenceAndRanksSystems() {
        let comparison = ASRComparison.compare(
            systems: ["parakeet": ("we will ship the beta on friday", 2.0),
                      "apple": ("we will ship the data on friday", 1.5),
                      "assemblyai": ("we will ship the beta on friday", nil)],
            references: ["gold": "we will ship the beta on friday", "human": "we will ship the beta on friday",
                         "assemblyai": "we will ship the beta on friday"])
        #expect(comparison.primaryReference == "human")
        // AssemblyAI is scored as a system but never against itself.
        #expect(!comparison.rows.contains { $0.system == "assemblyai" && $0.reference == "assemblyai" })
        #expect(comparison.ranking.map(\.system).last == "apple")
        #expect(comparison.ranking.first { $0.system == "apple" }?.wordError.substitutions == 1)
    }

    @Test func emptyReferenceIsSkipped() {
        let comparison = ASRComparison.compare(systems: ["apple": ("hello", nil)], references: ["human": "  "])
        #expect(comparison.rows.isEmpty)
        #expect(comparison.primaryReference == nil)
    }
}
