import ConversationCore
import Testing

struct HapticsTests {
    @Test func requiresConsentAndRetainsCooldownAfterConsentChanges() {
        var policy = HapticDemoPolicy()
        let now = ContinuousClock.now
        #expect(policy.request(consented: false, now: now) == .consentRequired)
        #expect(policy.pulses == 0)
        #expect(policy.request(consented: true, now: now) == .allowed)
        #expect(policy.request(consented: false, now: now.advanced(by: .seconds(10))) == .consentRequired)
        #expect(policy.request(consented: true, now: now.advanced(by: .seconds(10))) == .coolingDown(.seconds(50)))
        #expect(policy.pulses == 1)
        #expect(policy.request(consented: true, now: now.advanced(by: .seconds(60))) == .allowed)
    }

    @Test func respectsConfiguredCooldownAndCapsSessionPulses() {
        var policy = HapticDemoPolicy()
        let start = ContinuousClock.now
        for elapsed in [0, 30, 60] {
            #expect(policy.request(consented: true, cooldown: .seconds(30),
                                   now: start.advanced(by: .seconds(elapsed))) == .allowed)
        }
        #expect(policy.request(consented: true, now: start.advanced(by: .seconds(120))) == .sessionLimit)
        #expect(policy.pulses == HapticDemoPolicy.maximumPulses)
    }
}
