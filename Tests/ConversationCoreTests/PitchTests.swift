import Foundation
import Testing
@testable import ConversationCore

struct PitchTests {
    /// A 110 to 140 Hz glide is 4.2 semitones. Octave errors (every 6th frame doubled, every 7th halved)
    /// used to stretch the p10–p90 spread far beyond that.
    @Test func octaveErrorsNoLongerInflateTheSpread() throws {
        let frames = (0..<120).map { 110 * pow(140.0 / 110.0, Double($0) / 119) }
        let corrupted = frames.enumerated().map { i, p in i % 6 == 0 ? p * 2 : (i % 7 == 0 ? p / 2 : p) }
        let raw = try #require(PitchAnalysis.spread(corrupted))
        let fixed = try #require(PitchAnalysis.spread(PitchAnalysis.cleaned(corrupted)))
        #expect(raw > 12)
        #expect(abs(fixed - (12 * log2(140.0 / 110.0)) * 0.8) < 1.0)   // p10-p90 of a linear-in-log glide covers 80%
    }

    @Test func isolatedGlitchesAreDropped() {
        let steady = [Double](repeating: 120, count: 20)
        var withGlitch = steady
        withGlitch[10] = 170   // +6 semitones for one frame, not an octave
        let cleaned = PitchAnalysis.cleaned(withGlitch)
        #expect(cleaned.count == 19)
        #expect(!cleaned.contains(170))
    }

    /// End to end on synthetic voiced audio: a 150 Hz harmonic tone for one speaker gives ~0 spread.
    @Test func steadyVoiceHasNearZeroSpread() throws {
        let rate = 16_000.0
        var samples: [Float] = []
        for i in 0..<(16_000 * 3) {
            let phase: Double = 2 * Double.pi * 150 * Double(i) / rate
            let value: Double = 0.3 * sin(phase) + 0.15 * sin(2 * phase) + 0.08 * sin(3 * phase)
            samples.append(Float(value))
        }
        let timeline = SpeakerTimeline([SpeakerInterval(speakerId: "S1", startMs: 0, endMs: 3_000)])
        let metric = try #require(PitchAnalysis.measure(samples16k: samples, timeline: timeline).first)
        let value = try #require(metric.value)
        #expect(value < 1)
    }
}
