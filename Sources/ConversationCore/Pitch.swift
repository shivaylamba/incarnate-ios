import Foundation

public enum PitchAnalysis {
    public static func measure(samples16k: [Float], timeline: SpeakerTimeline,
                               range: ClosedRange<Int> = 60...500) -> [DeliveryMetric] {
        guard !samples16k.isEmpty, !timeline.speakers.isEmpty else { return [unavailable] }
        let method = "Normalized autocorrelation · \(range.lowerBound)–\(range.upperBound) Hz · p10–p90"
        return timeline.speakers.keys.sorted().map { speaker in
            var eligible = 0
            var pitches: [Double] = []
            for span in timeline.speakers[speaker] ?? [] {
                let end = min(span.endMs, samples16k.count / 16)
                guard end - span.startMs >= 40 else { continue }
                let overlaps = timeline.overlap(in: span)
                var index = 0
                for start in stride(from: span.startMs, through: end - 40, by: 20) {
                    while index < overlaps.count, overlaps[index].endMs <= start { index += 1 }
                    if index < overlaps.count, overlaps[index].startMs < start + 40 { continue }
                    eligible += 1
                    if let pitch = fundamental(samples16k[(start * 16)..<((start + 40) * 16)], range: range) {
                        pitches.append(pitch)
                    }
                }
            }
            let coverage = eligible > 0 ? Double(pitches.count) / Double(eligible) : nil
            var spread: Double?
            let corrected = cleaned(pitches)
            if corrected.count >= 25, let coverage, coverage >= 0.30 {
                spread = PitchAnalysis.spread(corrected)
            }
            return DeliveryMetric(name: "Pitch spread", speakerId: speaker, value: spread, unit: "semitones",
                                  denominator: Double(eligible), coverage: coverage, method: method + " · octave-corrected",
                                  unavailable: spread == nil ? "Insufficient confident non-overlapping voiced frames" : nil)
        }
    }

    /// p10–p90 range in semitones.
    public static func spread(_ pitches: [Double]) -> Double? {
        guard pitches.count >= 2 else { return nil }
        let sorted = pitches.sorted()
        let p10 = sorted[Int(Double(sorted.count - 1) * 0.1)]
        let p90 = sorted[Int(Double(sorted.count - 1) * 0.9)]
        return 12 * log2(p90 / p10)
    }

    /// Autocorrelation trackers briefly lock onto half or double the true pitch ("octave errors"); a few
    /// such frames stretch the p10–p90 range by up to 12 semitones each way, which is how a 26-semitone
    /// "spread" appeared in testing. Each frame is compared with the median of its 9-frame neighbourhood
    /// (about 180 ms): a frame within 3 semitones of an octave above or below it is folded back. A real,
    /// sustained change of register moves the local median with it and is kept. Frames that then jump
    /// more than 4 semitones from both neighbours are dropped as isolated glitches. Input is in time order.
    public static func cleaned(_ pitches: [Double]) -> [Double] {
        guard pitches.count >= 5 else { return pitches }
        let folded = pitches.indices.map { i -> Double in
            let window = pitches[max(0, i - 4)...min(pitches.count - 1, i + 4)].sorted()
            let local = window[window.count / 2]
            let offset = 12 * log2(pitches[i] / local)
            if abs(offset - 12) < 3 { return pitches[i] / 2 }
            if abs(offset + 12) < 3 { return pitches[i] * 2 }
            return pitches[i]
        }
        func jump(_ a: Double, _ b: Double) -> Double { abs(12 * log2(a / b)) }
        return folded.indices.compactMap { i in
            let previous = i > 0 ? jump(folded[i], folded[i - 1]) : 0
            let next = i + 1 < folded.count ? jump(folded[i], folded[i + 1]) : 0
            return previous > 4 && next > 4 ? nil : folded[i]
        }
    }

    static let unavailable = DeliveryMetric(name: "Pitch spread", speakerId: nil, value: nil, unit: "semitones",
                                            denominator: nil, coverage: nil, method: "Normalized autocorrelation",
                                            unavailable: "Needs decoded audio and a timed speaker track")

    static func fundamental(_ frame: ArraySlice<Float>, range: ClosedRange<Int>) -> Double? {
        guard frame.count == 640, range.lowerBound >= 30, range.upperBound <= 1_000 else { return nil }
        var values: [Double] = []
        for index in stride(from: frame.startIndex, to: frame.endIndex, by: 4) {
            values.append(Double(frame[index] + frame[index + 1] + frame[index + 2] + frame[index + 3]) / 4)
        }
        let mean = values.reduce(0, +) / Double(values.count)
        values = values.map { $0 - mean }
        guard values.reduce(0, { $0 + $1 * $1 }) / Double(values.count) >= 0.000025 else { return nil }
        let low = Int(ceil(4_000 / Double(range.upperBound)))
        let high = Int(floor(4_000 / Double(range.lowerBound)))
        guard low <= high else { return nil }
        var correlation = [Double](repeating: 0, count: high + 2)
        for lag in (low - 1)...(high + 1) {
            var product = 0.0, left = 0.0, right = 0.0
            for i in 0..<(values.count - lag) {
                let a = values[i], b = values[i + lag]
                product += a * b; left += a * a; right += b * b
            }
            let norm = sqrt(left * right)
            if norm > 0 { correlation[lag] = product / norm }
        }
        let peaks = (low...high).filter { correlation[$0] > correlation[$0 - 1] && correlation[$0] >= correlation[$0 + 1] }
        guard let best = peaks.map({ correlation[$0] }).max(), best >= 0.75,
              let lag = peaks.first(where: { correlation[$0] >= max(0.75, best * 0.95) }) else { return nil }
        return 4_000 / Double(lag)
    }
}
