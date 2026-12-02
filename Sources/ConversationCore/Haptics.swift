public struct HapticDemoPolicy: Sendable {
    public enum Decision: Equatable, Sendable {
        case allowed, consentRequired, sessionLimit
        case coolingDown(Duration)
    }

    public static let maximumPulses = 3
    public private(set) var pulses = 0
    private var lastPulse: ContinuousClock.Instant?

    public init() {}

    public mutating func request(consented: Bool, cooldown: Duration = .seconds(60),
                                 now: ContinuousClock.Instant) -> Decision {
        guard consented else { return .consentRequired }
        guard pulses < Self.maximumPulses else { return .sessionLimit }
        if let lastPulse {
            let remaining = max(.zero, cooldown) - lastPulse.duration(to: now)
            if remaining > .zero { return .coolingDown(remaining) }
        }
        lastPulse = now
        pulses += 1
        return .allowed
    }
}
