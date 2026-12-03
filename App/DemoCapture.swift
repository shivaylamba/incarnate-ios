import AVFoundation
import ConversationCore
import Foundation
import UIKit

/// Records 16 kHz mono WAV into the private recordings folder for the batch pipeline.
/// Stops automatically at 60 minutes, the pipeline's input limit. Keeps recording with the screen
/// locked (UIBackgroundModes audio) and keeps the screen awake while the record sheet is open.
@MainActor
final class DemoRecorder: ObservableObject {
    static let limit: TimeInterval = 3_600

    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 48)
    @Published var error: String?
    /// Set when the 10-minute limit stopped the recording, so the UI can analyse it.
    @Published var autoStopped: URL?

    private var recorder: AVAudioRecorder?
    private var meter: Task<Void, Never>?
    private(set) var url: URL?

    func start() async {
        guard !isRecording else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Microphone access is off. Turn it on in Settings › Privacy & Security › Microphone › Incarnate."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            try DemoStore.makeRecordingsDirectory()
            let url = DemoStore.recordingsDirectory.appending(path: "\(UUID().uuidString).wav")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: Self.limit) else { throw ConversationError.unavailable("Recording could not start.") }
            self.recorder = recorder
            self.url = url
            elapsed = 0
            levels = Array(repeating: 0, count: levels.count)
            isRecording = true
            UIApplication.shared.isIdleTimerDisabled = true
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(80))
                    self?.tick()
                }
            }
        } catch {
            self.error = "Recording could not start: \(error.localizedDescription)"
        }
    }

    private func tick() {
        guard let recorder else { return }
        if !recorder.isRecording { if isRecording { autoStopped = stop() }; return }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)            // dBFS, about -60...0
        let level = max(0, min(1, (power + 55) / 50))
        levels.removeFirst()
        levels.append(level)
        elapsed = recorder.currentTime
    }

    /// Stops and returns the recorded file (nil if nothing usable was captured).
    @discardableResult
    func stop() -> URL? {
        meter?.cancel()
        meter = nil
        let duration = recorder?.currentTime ?? elapsed
        recorder?.stop()
        recorder = nil
        isRecording = false
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard let url else { return nil }
        if duration < 1 && elapsed < 1 {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    func discard() {
        if let url = stop() { try? FileManager.default.removeItem(at: url) }
        url = nil
    }
}

/// Plays a moment's audio from a given point (tap a transcript line or a quote to hear it).
@MainActor
final class DemoPlayer: ObservableObject {
    @Published private(set) var playingSegment: String?
    private var player: AVAudioPlayer?
    private var stopper: Task<Void, Never>?

    func play(_ url: URL, from startMs: Int, to endMs: Int?, segment: String) {
        if playingSegment == segment { stop(); return }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.currentTime = Double(startMs) / 1_000
            player.play()
            self.player = player
            playingSegment = segment
            let seconds = endMs.map { Double(max(500, $0 - startMs)) / 1_000 + 0.3 } ?? player.duration
            stopper = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { self?.stop() }
            }
        } catch { stop() }
    }

    func stop() {
        stopper?.cancel()
        player?.stop()
        player = nil
        playingSegment = nil
    }
}
