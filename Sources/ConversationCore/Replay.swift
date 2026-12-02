public enum ReplayCadence {
    public static let frameMs = 100
    public static let maximumLagMs = 600
    public static let speakerWindowMs = 10_000
    public static let speakerHopMs = 5_000
    public static let minimumSpeakerWindowMs = 3_000

    public static func dropped(elapsedMs: Int, availableAtMs: Int) -> Bool {
        elapsedMs - availableAtMs > maximumLagMs
    }

    public static func speakerWindow(durationMs: Int, scheduledEndMs: Int, elapsedMs: Int) -> MillisecondSpan? {
        guard durationMs >= minimumSpeakerWindowMs, scheduledEndMs >= minimumSpeakerWindowMs,
              scheduledEndMs <= durationMs, scheduledEndMs <= elapsedMs else { return nil }
        let extraHops = (min(elapsedMs, durationMs) - scheduledEndMs) / speakerHopMs
        let end = scheduledEndMs + extraHops * speakerHopMs
        return MillisecondSpan(max(0, end - speakerWindowMs), end)
    }
}
