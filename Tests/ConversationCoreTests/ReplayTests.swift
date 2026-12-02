import Testing
import ConversationCore

struct ReplayTests {
    @Test func dropsOnlyAfterTheBoundedLagBudget() {
        #expect(!ReplayCadence.dropped(elapsedMs: 99, availableAtMs: 100))
        #expect(!ReplayCadence.dropped(elapsedMs: 700, availableAtMs: 100))
        #expect(ReplayCadence.dropped(elapsedMs: 701, availableAtMs: 100))
    }

    @Test func rollingSpeakerWindowNeverUsesFutureAudioOrQueuesOldWindows() {
        #expect(ReplayCadence.speakerWindow(durationMs: 30_000, scheduledEndMs: 10_000, elapsedMs: 9_999) == nil)
        #expect(ReplayCadence.speakerWindow(durationMs: 30_000, scheduledEndMs: 10_000, elapsedMs: 10_450)
                == MillisecondSpan(0, 10_000))
        #expect(ReplayCadence.speakerWindow(durationMs: 30_000, scheduledEndMs: 10_000, elapsedMs: 22_000)
                == MillisecondSpan(10_000, 20_000))
        #expect(ReplayCadence.speakerWindow(durationMs: 4_600, scheduledEndMs: 4_600, elapsedMs: 9_000)
                == MillisecondSpan(0, 4_600))
        #expect(ReplayCadence.speakerWindow(durationMs: 2_900, scheduledEndMs: 2_900, elapsedMs: 9_000) == nil)
    }
}
