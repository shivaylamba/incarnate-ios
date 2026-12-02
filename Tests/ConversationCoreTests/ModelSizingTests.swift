import Testing
@testable import ConversationCore

struct ModelSizingTests {
    let fourB: UInt64 = 2_497_280_736

    /// iPhone 15 on device: 4,264-4,281 MB available at launch.
    @Test func iPhone15DefaultsToTheLargeModel() {
        let choice = ModelSizing.defaultChoice(availableBytes: 4_264_000_000, largeModelBytes: fourB,
                                               largeName: "Qwen3-4B", fallbackName: "Qwen3-1.7B")
        #expect(choice.large)
    }

    @Test func lowMemoryFallsBackAndSaysWhy() {
        let choice = ModelSizing.defaultChoice(availableBytes: 3_500_000_000, largeModelBytes: fourB,
                                               largeName: "Qwen3-4B", fallbackName: "Qwen3-1.7B")
        #expect(!choice.large)
        #expect(choice.reason.contains("3500 MB"))
        #expect(choice.reason.contains("low-memory fallback"))
    }

    @Test func marginIsOnTopOfTheLoadGuard() {
        let guardBytes = ModelSizing.neededBytes(modelBytes: fourB)
        #expect(!ModelSizing.defaultChoice(availableBytes: guardBytes, largeModelBytes: fourB, largeName: "L", fallbackName: "S").large)
        #expect(ModelSizing.defaultChoice(availableBytes: guardBytes + ModelSizing.defaultMarginBytes, largeModelBytes: fourB, largeName: "L", fallbackName: "S").large)
    }
}
