import AVFoundation
import ConversationCore
import CoreML
import CryptoKit
import Darwin
@preconcurrency import FluidAudio
import Foundation
import os
import Speech

enum BatchSpeechProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case parakeet = "Parakeet TDT v3"
    case apple = "Apple SpeechTranscriber (en-US)"

    var id: Self { self }
}

enum AppleSpeech {
    private static let locale = Locale(identifier: "en-US")

    private static func transcriber() async -> SpeechTranscriber {
        let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        return SpeechTranscriber(locale: supported ?? locale, transcriptionOptions: [], reportingOptions: [],
                                 attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    static func readiness(install: Bool) async throws -> String {
        let transcriber = await transcriber()
        let status = await AssetInventory.status(forModules: [transcriber])
        if install, status != .installed {
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                throw ConversationError.unavailable("\(description(status)): \(systemError(error))")
            }
        }
        return description(await AssetInventory.status(forModules: [transcriber]))
    }

    private static func description(_ status: AssetInventory.Status) -> String {
        "SpeechTranscriber.isAvailable = \(SpeechTranscriber.isAvailable); en-US assets: \(status)"
    }

    static func systemError(_ error: Error) -> String {
        let value = error as NSError
        return "\(value.domain) Code \(value.code): \(value.localizedDescription)"
    }

    static func analyze(url: URL) async throws -> (results: [SpeechTranscriber.Result], setup: Double, inference: Double) {
        let clock = ContinuousClock()
        let start = clock.now
        let transcriber = await transcriber()
        let status = await AssetInventory.status(forModules: [transcriber])
        guard SpeechTranscriber.isAvailable, status == .installed else {
            throw ConversationError.unavailable(description(status) + ". Use Install Apple Speech Assets to request the locale.")
        }
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: file.processingFormat)
        let setup = seconds(start.duration(to: clock.now))
        let inference = clock.now
        async let results: [SpeechTranscriber.Result] = {
            var final: [SpeechTranscriber.Result] = []
            for try await result in transcriber.results where result.isFinal { final.append(result) }
            return final
        }()
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return (try await results, setup, seconds(inference.duration(to: clock.now)))
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

struct AudioReport: Codable, Sendable {
    let conversation: Conversation
    let rawASR: String?
    let behavior: BehaviorReport
    let sampleRate: Double
    let channelCount: Int
    let modelRevision: String
    let speechProvider: BatchSpeechProvider
    let decodeSeconds: Double
    let asrLoadSeconds: Double?
    let asrSeconds: Double?
    let diarizationLoadSeconds: Double?
    let diarizationSeconds: Double?
    let clusteringThreshold: Double
    let expectedSpeakerCount: Int?
    let wearerWindows: [WearerWindow]?
    /// Session-level wearer decision (one speaker at most, or absent/abstain); nil when not run.
    let wearerSession: WearerSession.Decision?
    let metricsSeconds: Double
    let endToEndSeconds: Double
    let modelBytes: Int64
    let peakProcessBytes: Int64?
    let stageErrors: [String]
    /// Speaker engine and options used, labels added by the quiet-speaker check, and the process
    /// memory still available to the app after each stage (MB) — nil in reports from earlier builds.
    var speakerEngine: String? = nil
    var recoveredSpeakers: [String]? = nil
    var stageAvailableMemoryMB: [String: Int]? = nil
}

enum SpeakerEngine: String, CaseIterable, Codable, Identifiable, Sendable {
    case community = "Community-1 VBx"
    case nemotron = "Nemotron 3 (whole file)"
    var id: Self { self }
}

/// Diarization choices for a batch run. Defaults are the app's: Community-1 with the quiet-speaker check.
struct SpeakerOptions: Codable, Sendable {
    var engine = SpeakerEngine.community
    /// Re-check turns that fit no speaker's voice and give them a new label (`RareSpeakerRecovery`).
    var recoverRareSpeakers = true
    /// "At least N speakers": a lower bound only, unlike `expectedSpeakerCount`, which is exact.
    var minimumSpeakers: Int? = nil
    var recovery = RareSpeakerRecovery.Config()
}

/// Memory headroom for per-stage reporting: what iOS still lets this process allocate before a jetsam
/// kill (os_proc_available_memory). Lower after a stage means that stage holds more memory.
enum MemoryProbe {
    static func availableMB() -> Int? {
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Int(bytes / 1_000_000) : nil
    }
}
struct AudioAssets: Sendable {
    let directory: URL
    static let asrNames = ["Preprocessor", "Encoder", "Decoder", "JointDecision"]
    static let diarizerNames = ["Segmentation", "Embedding", "FBank", "PldaRho"]
    var asr: URL { directory.appending(path: "Parakeet") }
    var diarizer: URL { directory.appending(path: "Diarizer") }
    /// Nemotron 3 Diarization (streaming Sortformer, 8 arrival-ordered speakers), preset
    /// `fast32-split-w8a8`, pinned at FluidInference/nemotron-3-diarization-coreml 25a90f9 (OpenMDW 1.1).
    var nemotron: URL { directory.appending(path: "Nemotron3") }
    static let nemotronPreset = "fast32-split-w8a8"
    var nemotronReady: Bool {
        let files = FileManager.default
        let bundle = nemotron.appending(path: "Nemotron3Diarizer_s32_split_w8a8.mlmodelc")
        return ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy {
            files.fileExists(atPath: bundle.appending(path: $0).path)
        } && ["learnable_sil_emb.bin", "pre_encode_proj_t.bin"].allSatisfy {
            files.fileExists(atPath: nemotron.appending(path: $0).path)
        }
    }
    var asrReady: Bool { ready(asr, Self.asrNames, "parakeet_v3_vocab.json") }
    var diarizerReady: Bool { ready(diarizer, Self.diarizerNames, "plda-parameters.json") }

    func install(from source: URL, manifest: URL) throws {
        let files = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let entries = try String(contentsOf: manifest, encoding: .utf8).split(whereSeparator: \.isNewline)
        let parent = directory.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard try parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0 >= 640_000_000 else {
            throw ConversationError.invalid("Free at least 640 MB to install the audio models.")
        }
        var staging = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? files.removeItem(at: staging) }
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: nil)
        var protection = URLResourceValues()
        protection.isExcludedFromBackup = true
        try staging.setResourceValues(protection)
        for line in entries {
            try Task.checkCancellation()
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2 else { throw ConversationError.invalid("Invalid audio-model manifest.") }
            let path = fields[1].trimmingCharacters(in: .whitespaces)
            let input = source.appending(path: path)
            let output = staging.appending(path: path)
            guard try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ConversationError.invalid("The selected AudioModels folder is missing \(path).")
            }
            try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)
            try files.copyItem(at: input, to: output)
            let reader = try FileHandle(forReadingFrom: output)
            defer { try? reader.close() }
            var digest = SHA256()
            while let bytes = try reader.read(upToCount: 1_048_576), !bytes.isEmpty {
                try Task.checkCancellation()
                digest.update(data: bytes)
            }
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == fields[0] else {
                throw ConversationError.invalid("Audio-model checksum differs for \(path).")
            }
        }
        try Task.checkCancellation()
        if files.fileExists(atPath: directory.path) { _ = try files.replaceItemAt(directory, withItemAt: staging) }
        else { try files.moveItem(at: staging, to: directory) }
    }

    private func ready(_ url: URL, _ models: [String], _ metadata: String) -> Bool {
        let files = FileManager.default
        return models.allSatisfy {
            let model = url.appending(path: "\($0).mlmodelc")
            return ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy {
                files.fileExists(atPath: model.appending(path: $0).path)
            }
        } && files.fileExists(atPath: url.appending(path: metadata).path)
    }

    func totalBytes() -> Int64 {
        var bytes: Int64 = 0
        if let contents = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let file as URL in contents {
                bytes += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return bytes
    }
}

private struct DecodedAudio {
    static let rate = 16_000.0
    /// Longest accepted input: 60 minutes (about 230 MB of 16 kHz float samples, held once and shared
    /// by ASR and diarization; Parakeet transcribes it in overlapping chunks with global timestamps).
    static let maximumSeconds = 3_600.0
    let samples: [Float]
    let sampleRate: Double
    let channelCount: Int

    static func read(_ url: URL) throws -> Self {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) }
        catch { throw ConversationError.invalid("Could not decode the audio. Choose a playable WAV or M4A file.") }
        let input = file.processingFormat
        guard input.sampleRate.isFinite, input.sampleRate > 0, file.length > 0 else {
            throw ConversationError.invalid("This audio is empty or unreadable. Choose a WAV or M4A recording.")
        }
        let seconds = Double(file.length) / input.sampleRate
        guard seconds <= maximumSeconds else {
            throw ConversationError.invalid("This recording is \(Int(seconds / 60)) minutes long. The limit is \(Int(maximumSeconds / 60)) minutes.")
        }
        guard let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 8192) else {
            throw ConversationError.invalid("Could not prepare the audio for decoding.")
        }
        let frameLength = file.length
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(frameLength) / input.sampleRate * rate))
        func append(_ buffer: AVAudioPCMBuffer) {
            if let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
        }
        if input.sampleRate == rate && input.channelCount == 1 {
            while file.framePosition < frameLength {
                try Task.checkCancellation()
                try file.read(into: source, frameCount: AVAudioFrameCount(min(Int64(source.frameCapacity), frameLength - file.framePosition)))
                guard source.frameLength > 0 else { throw ConversationError.invalid("Audio file ended before its reported duration.") }
                append(source)
            }
            guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else {
                throw ConversationError.invalid("Decoded audio has no usable samples.")
            }
            return Self(samples: samples, sampleRate: input.sampleRate, channelCount: Int(input.channelCount))
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) else {
            throw ConversationError.invalid("Could not initialize mono 16 kHz audio conversion.")
        }
        var finished = false
        var readError: Error?
        while !finished {
            try Task.checkCancellation()
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { count, next in
                do {
                    let remaining = frameLength - file.framePosition
                    guard remaining > 0 else {
                        next.pointee = .endOfStream
                        return nil
                    }
                    try file.read(into: source, frameCount: AVAudioFrameCount(min(Int64(min(count, source.frameCapacity)), remaining)))
                    next.pointee = source.frameLength == 0 ? .endOfStream : .haveData
                    return source.frameLength == 0 ? nil : source
                } catch {
                    readError = error
                    next.pointee = .endOfStream
                    return nil
                }
            }
            if let readError { throw ConversationError.invalid("Reading source audio failed: \(readError.localizedDescription)") }
            if let error { throw ConversationError.invalid("Resampling audio failed (\(error.domain) \(error.code)).") }
            append(output)
            guard samples.count <= limit else { throw ConversationError.invalid("Decoded audio exceeded the 10-minute limit.") }
            switch status {
            case .endOfStream: finished = true
            case .haveData: break
            case .inputRanDry, .error: throw ConversationError.invalid("Audio conversion did not finish.")
            @unknown default: throw ConversationError.invalid("Unsupported audio converter state.")
            }
        }
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else {
            throw ConversationError.invalid("Decoded audio has no usable samples.")
        }
        return Self(samples: samples, sampleRate: input.sampleRate, channelCount: Int(input.channelCount))
    }
}

struct ReplayUpdate: Sendable {
    var text = ""
    var gaps: [MillisecondSpan] = []
    var deliveredMs = 0
    var lastLatencyMs: Int?
}

enum ReplaySpeakerUpdate: Sendable {
    case window(MillisecondSpan, intervals: [SpeakerInterval], latencyMs: Int)
    case unavailable(String)
}

/// UI handle for a live microphone session: graceful stop, input level and recorded duration.
final class MicrophoneControl: @unchecked Sendable {
    private let lock = NSLock()
    private var stopHandler: (@Sendable () -> Void)?
    private var stopped = false
    private var writer: RecordingWriter?

    var level: Float { lock.withLock { writer }?.level ?? 0 }
    var recordedSeconds: Double { lock.withLock { writer }?.seconds ?? 0 }
    var isStopping: Bool { lock.withLock { stopped } }

    func stop() {
        let handler = lock.withLock { () -> (@Sendable () -> Void)? in
            stopped = true
            return stopHandler
        }
        handler?()
    }

    func onStop(_ handler: @escaping @Sendable () -> Void) {
        let alreadyStopped = lock.withLock { () -> Bool in
            stopHandler = handler
            return stopped
        }
        if alreadyStopped { handler() }
    }

    func attach(_ writer: RecordingWriter?) { lock.withLock { self.writer = writer } }
}

/// Writes microphone input to a 16 kHz mono 16-bit WAV from the input tap thread.
final class RecordingWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let converter: AVAudioConverter
    private let mono: AVAudioFormat
    private let output: AVAudioFormat
    private var frames: AVAudioFramePosition = 0
    private var currentLevel: Float = 0

    var level: Float { lock.withLock { currentLevel } }
    var seconds: Double { lock.withLock { Double(frames) / 16_000 } }

    init(url: URL, inputRate: Double) throws {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: mono, to: output) else {
            throw ConversationError.unavailable("Could not configure the recording format.")
        }
        self.mono = mono; self.output = output; self.converter = converter
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, !samples.isEmpty else { return }
        var power: Float = 0
        for value in samples { power += value * value }
        let rms = (power / Float(samples.count)).squareRoot()
        guard let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(samples.count)),
              let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity:
                AVAudioFrameCount(Double(samples.count) * output.sampleRate / mono.sampleRate) + 64),
              let destination = input.floatChannelData?[0] else { return }
        input.frameLength = AVAudioFrameCount(samples.count)
        destination.update(from: base, count: samples.count)
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: converted, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return input
        }
        lock.withLock {
            currentLevel = rms
            guard let file, converted.frameLength > 0 else { return }
            do {
                try file.write(from: converted)
                frames += AVAudioFramePosition(converted.frameLength)
            } catch {}
        }
    }

    /// Releases the file, which finalizes the WAV header.
    func finish() { lock.withLock { file = nil } }
}

enum AudioPipeline {
    /// The simulator has no Neural Engine, so it stays on the CPU. On a device, Core ML may use the
    /// Neural Engine, which FluidAudio uses by default for these models; fp16 on the ANE can shift
    /// results slightly, so the choice is recorded in every report.
    static let computeUnits: MLComputeUnits = {
        #if targetEnvironment(simulator)
        return .cpuOnly
        #else
        return .cpuAndNeuralEngine
        #endif
    }()
    static let computeLabel: String = computeUnits == .cpuOnly ? "CPU" : "CPU+ANE"
    static let revision = "FluidAudio v0.18.5 (84f3724) · Parakeet TDT v3 (7dd20fe) · Community-1 VBx (7eab74f) · \(computeLabel)"

    /// Loads Parakeet, runs `body`, and always releases the models. `AsrManager` became an actor
    /// in FluidAudio 0.13+, so cleanup must be awaited and cannot live in a `defer`.
    private static func withASR<T>(_ assets: AudioAssets, _ body: (AsrManager) async throws -> T) async throws -> T {
        let manager = AsrManager()
        do {
            try await manager.loadModels(asrModels(assets.asr, computeUnits: computeUnits))
        } catch {
            guard computeUnits != .cpuOnly else { throw error }
            // FluidAudio #828: a quantized Parakeet encoder failed to load on A16 (iPhone 14 Pro /
            // iPhone 15). Fall back to the CPU, which the simulator runs measured, rather than fail.
            try await manager.loadModels(asrModels(assets.asr, computeUnits: .cpuOnly))
        }
        do {
            let value = try await body(manager)
            await manager.cleanup()
            return value
        } catch {
            await manager.cleanup()
            throw error
        }
    }

    /// Offline Community-1/VBx settings, FluidAudio 0.18.5. Each value is backed by FluidAudio's
    /// published fixes and benchmarks (see docs/RESEARCH.md):
    /// - `threshold` is now a direct Euclidean AHC cut (pyannote parity, #802). The old pin inverted
    ///   it: its "0.60" behaved like a 0.894 cut, which invalidated earlier threshold sweeps.
    /// - Overlap is kept in the output (#1081); exclusive output dropped every second speaker.
    /// - Step ratio 0.1 with no minimum segment duration lowered overlap-scored AMI DER from
    ///   20.3% to 18.3% in FluidAudio's benchmark, at roughly twice the segmentation cost.
    /// - Zero-vote re-embedding recovers short turns that were absorbed into a neighbour (#751).
    /// - Constrained assignment keeps two local speakers in one window on different clusters (#802).
    static func diarizerConfig(threshold: Double, numSpeakers: Int?, minimumSpeakers: Int? = nil) -> OfflineDiarizerConfig {
        var config = OfflineDiarizerConfig.default
        config.clustering.threshold = threshold
        // A supplied count is a min/max bound, not `numSpeakers`: the bound only re-clusters when the
        // automatic count disagrees, so a correct automatic partition keeps constrained assignment.
        // "At least N" sets only the lower bound, so a quiet extra person is kept rather than merged.
        config.clustering.minSpeakers = numSpeakers ?? minimumSpeakers
        config.clustering.maxSpeakers = numSpeakers
        config.clustering.constrainedAssignment = true
        // ~13 MB per 10 s window in a batch: 32 peaks near 400 MB (jetsam risk on iPhone), 8 near 100 MB,
        // with identical output.
        config.segmentation.batchSize = 8
        config.segmentation.stepRatio = 0.1
        config.embedding.minSegmentDurationSeconds = 0
        config.zeroVoteReembed = OfflineDiarizerConfig.ZeroVoteReembed(enabled: true)
        config.postProcessing.exclusiveSegments = false
        // Chunk embeddings stay off: wearer matching uses tiled `embedSpans` on solo speech instead.
        config.exposeChunkEmbeddings = false
        return config
    }

    /// One-shot transcription with a fresh TDT decoder state (0.18.5 API).
    private static func transcribe(_ manager: AsrManager, _ samples: [Float]) async throws -> ASRResult {
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(samples, decoderState: &state)
    }

    private struct StreamTranscriber {
        let manager: AsrManager
        /// Carried across 3 s blocks so the prediction network keeps language context between them.
        var decoderState: TdtDecoderState
        let clock = ContinuousClock()
        let epoch = ContinuousClock.now
        var state = ReplayUpdate()
        var block: [Float] = []
        var blockEndMs = 0

        var elapsedMs: Int { Int(seconds(epoch.duration(to: clock.now)) * 1_000) }

        mutating func accept(_ samples: ArraySlice<Float>, endMs: Int) async throws {
            block.append(contentsOf: samples)
            blockEndMs = endMs
            state.deliveredMs = endMs
            if block.count >= 48_000 { try await flush() }
        }

        mutating func gap(from startMs: Int, to endMs: Int) async throws {
            try await flush()
            if let gap = MillisecondSpan(startMs, endMs) {
                state.gaps = MillisecondSpan.union(state.gaps + [gap])
            }
            state.deliveredMs = endMs
        }

        mutating func flush() async throws {
            guard !block.isEmpty else { return }
            try Task.checkCancellation()
            if block.count >= 8_000 {
                var decoder = decoderState
                let result = try await manager.transcribe(block, decoderState: &decoder)
                decoderState = decoder
                try Task.checkCancellation()
                if !result.text.isEmpty {
                    state.text += (state.text.isEmpty ? "" : " ") + result.text
                    state.lastLatencyMs = max(0, elapsedMs - blockEndMs)
                }
            } else if let gap = MillisecondSpan(blockEndMs - block.count / 16, blockEndMs) {
                state.gaps = MillisecondSpan.union(state.gaps + [gap])
            }
            block.removeAll(keepingCapacity: true)
        }
    }

    static func replay(url: URL, assets: AudioAssets, clusteringThreshold: Double,
                       started: @Sendable () async -> Void, update: @Sendable (ReplayUpdate) async -> Void,
                       speakers: @Sendable (ReplaySpeakerUpdate) async -> Void) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let samples = try DecodedAudio.read(url).samples
        try await withASR(assets) { manager in
            try Task.checkCancellation()
            await started()
            var stream = StreamTranscriber(manager: manager,
                                           decoderState: TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount))
            let epoch = stream.epoch
            async let diarization: Void = replaySpeakers(samples, assets: assets, clusteringThreshold: clusteringThreshold,
                                                         epoch: epoch, publish: speakers)
            let frameSize = ReplayCadence.frameMs * 16
            for start in stride(from: 0, to: samples.count, by: frameSize) {
                try Task.checkCancellation()
                let end = min(start + frameSize, samples.count)
                let endMs = (end + 15) / 16
                try await stream.clock.sleep(until: stream.epoch.advanced(by: .milliseconds(endMs)))
                if ReplayCadence.dropped(elapsedMs: stream.elapsedMs, availableAtMs: endMs) {
                    try await stream.gap(from: start / 16, to: endMs)
                } else {
                    try await stream.accept(samples[start..<end], endMs: endMs)
                }
                if end == samples.count { try await stream.flush() }
                if endMs.isMultiple(of: 500) || end == samples.count { await update(stream.state) }
            }
            await diarization
            try Task.checkCancellation()
        }
    }

    /// Live speaker activity for paced replay with Nemotron 3 Diarization.
    ///
    /// The previous approach re-ran the offline diarizer on rolling 10 s windows and matched labels
    /// across windows with a centroid tracker; label switches rose (18/96 → 41/94 eligible pairs on
    /// VoxConverse) because every run permutes labels. Nemotron 3 is a streaming Sortformer with an
    /// arrival-order speaker cache: slots keep their identity for the whole stream, so no
    /// cross-window matching is needed (arXiv 2611.12246; FluidAudio #883). The streaming path is
    /// frame-exact with its offline path, sees only audio that has been released by the pacing
    /// clock, and reports up to 8 speakers at 10 ms resolution. `fast32` adds ~2.88 s of lookahead.
    private static func replaySpeakers(_ samples: [Float], assets: AudioAssets, clusteringThreshold: Double,
                                       epoch: ContinuousClock.Instant,
                                       publish: @Sendable (ReplaySpeakerUpdate) async -> Void) async {
        _ = clusteringThreshold // not used by the streaming diarizer
        guard assets.nemotronReady else {
            await publish(.unavailable("Install the AudioModels folder that includes Nemotron3 (scripts/download-audio-models.sh)."))
            return
        }
        do {
            guard let config = Nemotron3Config.preset(named: AudioAssets.nemotronPreset) else {
                throw ConversationError.unavailable("Unknown Nemotron 3 preset.")
            }
            let models = try await Nemotron3Models.load(config: config, directory: assets.nemotron, computeUnits: computeUnits)
            let diarizer = Nemotron3Diarizer(config: config, models: models)
            diarizer.reset()
            let clock = ContinuousClock()
            func elapsedMs() -> Int { Int(seconds(epoch.duration(to: clock.now)) * 1_000) }
            var probabilities: [Float] = []
            var frames = 0
            var lastPublishedFrames = 0
            func publishActivity() async {
                let segments = Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames,
                                                          numSpeakers: config.numSpeakers)
                let intervals = segments.compactMap { segment -> SpeakerInterval? in
                    let start = Int((Double(segment.startSeconds) * 1_000).rounded())
                    let end = Int((Double(segment.endSeconds) * 1_000).rounded())
                    guard end > start else { return nil }
                    return SpeakerInterval(speakerId: "S\(segment.speakerIndex + 1)", startMs: start, endMs: end,
                                           timestampProvenance: "nemotron3_streaming")
                }
                guard let window = MillisecondSpan(0, max(1, frames * 10)) else { return }
                await publish(.window(window, intervals: intervals, latencyMs: max(0, elapsedMs() - frames * 10)))
                lastPublishedFrames = frames
            }
            let frameSize = ReplayCadence.frameMs * 16
            for start in stride(from: 0, to: samples.count, by: frameSize) {
                try Task.checkCancellation()
                let end = min(start + frameSize, samples.count)
                // Release audio only once its end time has passed on the replay clock (no future access).
                try await clock.sleep(until: epoch.advanced(by: .milliseconds((end + 15) / 16)))
                diarizer.appendAudio(Array(samples[start..<end]))
                for chunk in try diarizer.processBufferedAudio() {
                    probabilities += chunk.probabilities
                    frames += chunk.frameCount
                }
                if frames - lastPublishedFrames >= 100 { await publishActivity() }
            }
            for chunk in try diarizer.finishStream() {
                probabilities += chunk.probabilities
                frames += chunk.frameCount
            }
            await publishActivity()
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { await publish(.unavailable(error.localizedDescription)) }
        }
    }

    private struct InputFrame: Sendable {
        let sampleTime: AVAudioFramePosition
        let samples: [Float]
    }

    /// Live microphone transcription. With `recordTo`, the captured audio is also written (16 kHz mono
    /// 16-bit WAV) straight from the input tap, independent of the live ASR's pace, so the file is complete
    /// even when live transcription drops frames. `control.stop()` ends capture gracefully: the buffered
    /// tail is still transcribed and the function returns normally; cancelling the task discards.
    static func microphone(assets: AudioAssets, started: @Sendable () async -> Void,
                           update: @Sendable (ReplayUpdate) async -> Void,
                           recordTo: URL? = nil, control: MicrophoneControl? = nil) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw ConversationError.unavailable("Microphone access is off. Allow it in iOS Settings to record.")
        }
        try Task.checkCancellation()
        try await withASR(assets) { manager in
            try Task.checkCancellation()

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            defer { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
                  format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
                throw ConversationError.unavailable("No supported microphone input is available.")
            }
            let inputRate = format.sampleRate
            guard let mono = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
                  let output = AVAudioFormat(standardFormatWithSampleRate: DecodedAudio.rate, channels: 1),
                  let converter = AVAudioConverter(from: mono, to: output) else {
                throw ConversationError.unavailable("Could not configure microphone resampling.")
            }
            let writer = try recordTo.map { try RecordingWriter(url: $0, inputRate: inputRate) }
            control?.attach(writer)
            defer { writer?.finish() }
            let (frames, continuation) = AsyncThrowingStream<InputFrame, Error>.makeStream(bufferingPolicy: .bufferingNewest(8))
            control?.onStop { continuation.finish() }
            let notifications = NotificationCenter.default
            let interruption = notifications.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
                if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                    continuation.finish(throwing: ConversationError.unavailable("Microphone capture was interrupted. Start again to resume."))
                }
            }
            let routeChange = notifications.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                continuation.finish(throwing: ConversationError.unavailable("Microphone configuration changed. Start again to resume."))
            }
            defer {
                notifications.removeObserver(interruption)
                notifications.removeObserver(routeChange)
                continuation.finish()
            }
            input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(inputRate / 10), format: format) { buffer, when in
                guard when.isSampleTimeValid, buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { return }
                writer?.append(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                continuation.yield(InputFrame(sampleTime: when.sampleTime, samples: samples))
            }
            defer { input.removeTap(onBus: 0); engine.stop() }
            var stream = StreamTranscriber(manager: manager,
                                           decoderState: TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount))
            try engine.start()
            await started()

            var origin: AVAudioFramePosition?
            var previousEnd: AVAudioFramePosition?
            func milliseconds(_ sample: AVAudioFramePosition, origin: AVAudioFramePosition) -> Int {
                Int((Double(sample - origin) * 1_000 / inputRate).rounded())
            }
            for try await frame in frames {
                try Task.checkCancellation()
                let start = origin ?? frame.sampleTime
                origin = start
                if let previousEnd, frame.sampleTime != previousEnd {
                    guard frame.sampleTime > previousEnd else {
                        throw ConversationError.unavailable("Microphone timing reset. Start again to resume.")
                    }
                    try await stream.gap(from: milliseconds(previousEnd, origin: start),
                                         to: milliseconds(frame.sampleTime, origin: start))
                    converter.reset()
                }
                let end = frame.sampleTime + Int64(frame.samples.count)
                previousEnd = end
                let endMs = milliseconds(end, origin: start)
                let samples = try resample(frame.samples, using: converter)
                try await stream.accept(samples[...], endMs: endMs)
                await update(stream.state)
                if endMs >= Int(DecodedAudio.maximumSeconds * 1_000) { break }
            }
            try Task.checkCancellation()
            try await stream.flush()
            await update(stream.state)
        }
    }

    private static func resample(_ samples: [Float], using converter: AVAudioConverter) throws -> [Float] {
        let count = AVAudioFrameCount(samples.count)
        let outputCount = AVAudioFrameCount(ceil(Double(count) * converter.outputFormat.sampleRate / converter.inputFormat.sampleRate))
        guard let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: count),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: outputCount + 64),
              let destination = input.floatChannelData?[0] else {
            throw ConversationError.invalid("Could not allocate microphone conversion buffers.")
        }
        samples.withUnsafeBufferPointer { source in
            if let address = source.baseAddress { destination.update(from: address, count: samples.count) }
        }
        input.frameLength = count
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, next in
            if fed { next.pointee = .noDataNow; return nil }
            fed = true
            next.pointee = .haveData
            return input
        }
        guard status != .error, let channel = output.floatChannelData?[0] else {
            throw ConversationError.invalid("Microphone resampling failed: \(error?.localizedDescription ?? "no PCM output").")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    static func run(url: URL, assets: AudioAssets, synthetic: Bool, clusteringThreshold: Double, expectedSpeakerCount: Int?,
                    wearerTemplate: [Double]?, speechProvider: BatchSpeechProvider, speakerOptions: SpeakerOptions = SpeakerOptions(),
                    progress: @Sendable (String) async -> Void) async throws -> AudioReport {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let clock = ContinuousClock()
        let began = clock.now
        let audio = try DecodedAudio.read(url)
        let decode = seconds(began.duration(to: clock.now))
        let duration = Int((Double(audio.samples.count) * 1_000 / DecodedAudio.rate).rounded())
        var stageMemory: [String: Int] = [:]
        stageMemory["after_decode"] = MemoryProbe.availableMB()
        var recoveredSpeakers: [String] = []
        var output: ASRResult?
        var appleOutput: [SpeechTranscriber.Result]?
        var intervals: [SpeakerInterval] = []
        var wearerWindows: [WearerWindow]?
        var wearerSession: WearerSession.Decision?
        var asrLoad: Double?, asr: Double?, diarizationLoad: Double?, diarization: Double?
        var failures: [String] = []
        if speechProvider == .apple {
            do {
                await progress("Running on-device Apple Speech")
                let result = try await AppleSpeech.analyze(url: url)
                appleOutput = result.results
                asrLoad = result.setup; asr = result.inference
            } catch is CancellationError { throw CancellationError() }
            catch {
                let detail = (error as? ConversationError)?.localizedDescription ?? AppleSpeech.systemError(error)
                failures.append("Apple Speech: \(detail)")
            }
        } else if assets.asrReady {
            do {
                await progress("Loading Parakeet speech model")
                let start = clock.now
                let timed: (load: Double, inference: Double, result: ASRResult) = try await withASR(assets) { manager in
                    let load = seconds(start.duration(to: clock.now))
                    try Task.checkCancellation()
                    await progress("Transcribing locally")
                    let inference = clock.now
                    let result = try await transcribe(manager, audio.samples)
                    return (load, seconds(inference.duration(to: clock.now)), result)
                }
                asrLoad = timed.load
                asr = timed.inference
                output = timed.result
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append("ASR: \(error.localizedDescription)") }
        } else {
            failures.append("ASR: install the pinned Parakeet files in Settings.")
        }
        // The ASR models were released when `withASR` returned; diarization loads only after that.
        stageMemory["after_asr"] = MemoryProbe.availableMB()
        try Task.checkCancellation()
        do {
            let speakers = try await diarize(audio.samples, duration: duration, assets: assets, threshold: clusteringThreshold,
                                             expectedSpeakerCount: expectedSpeakerCount, options: speakerOptions,
                                             progress: progress, failures: &failures)
            intervals = speakers.intervals
            diarizationLoad = speakers.load
            diarization = speakers.inference
            recoveredSpeakers = speakers.recovered
            if let wearerTemplate, let embedder = speakers.embedder {
                do {
                    await progress("Comparing eligible speech with local enrollment")
                    let matched = try await wearerMatches(audio.samples, intervals: intervals,
                                                          embedder: embedder, template: wearerTemplate)
                    wearerSession = matched.0
                    wearerWindows = matched.1
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append("Wearer matching: \(error.localizedDescription)") }
            } else if wearerTemplate != nil {
                failures.append("Wearer matching needs the Community-1 speaker engine.")
            }
        } catch is CancellationError { throw CancellationError() }
        catch { failures.append("Diarization: \(error.localizedDescription)") }
        stageMemory["after_diarization"] = MemoryProbe.availableMB()
        try Task.checkCancellation()
        await progress("Aligning words and measuring behavior")
        let metricStart = clock.now
        let timeline = SpeakerTimeline(intervals)
        let appleSegments = appleOutput.map { segments($0, duration: duration, timeline: timeline) }
        let conversation = Conversation(source: synthetic ? "synthetic_batch_audio" : "audio_file",
            segments: appleSegments ?? output.map { segments($0, duration: duration, timeline: timeline) } ?? [],
            speakerIntervals: intervals, durationMs: duration, hasAudio: true, hasOverlapCoverage: diarization != nil)
        let behavior = BehaviorAnalysis.analyze(conversation, samples16k: audio.samples)
        let metricSeconds = seconds(metricStart.duration(to: clock.now))
        var usage = rusage()
        let peak = getrusage(RUSAGE_SELF, &usage) == 0 ? Int64(usage.ru_maxrss) : nil
        return AudioReport(conversation: conversation, rawASR: appleOutput.map {
            $0.map { String($0.text.characters) }.joined(separator: " ")
        } ?? output?.text, behavior: behavior,
            sampleRate: audio.sampleRate, channelCount: audio.channelCount,
            modelRevision: speechProvider == .apple ? "Apple system Speech · Community-1 VBx (7eab74f) · \(computeLabel)" : revision,
            speechProvider: speechProvider,
            decodeSeconds: decode, asrLoadSeconds: asrLoad, asrSeconds: asr,
            diarizationLoadSeconds: diarizationLoad, diarizationSeconds: diarization, clusteringThreshold: clusteringThreshold,
            expectedSpeakerCount: expectedSpeakerCount,
            wearerWindows: wearerWindows,
            wearerSession: wearerSession,
            metricsSeconds: metricSeconds, endToEndSeconds: seconds(began.duration(to: clock.now)),
            modelBytes: assets.totalBytes(), peakProcessBytes: peak, stageErrors: failures,
            speakerEngine: speakerOptions.engine.rawValue + (speakerOptions.recoverRareSpeakers ? " + quiet-speaker check" : "")
                + (speakerOptions.minimumSpeakers.map { " · at least \($0)" } ?? ""),
            recoveredSpeakers: recoveredSpeakers, stageAvailableMemoryMB: stageMemory)
    }

    /// Diarization only, for the on-device before/after sweep (`-SelfTestDiarizationSweep`): no ASR.
    static func diarizeOnly(url: URL, assets: AudioAssets, threshold: Double, expectedSpeakerCount: Int?,
                            options: SpeakerOptions) async throws -> (intervals: [SpeakerInterval], seconds: Double,
                                                                       recovered: [String], notes: [String]) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let audio = try DecodedAudio.read(url)
        let duration = Int((Double(audio.samples.count) * 1_000 / DecodedAudio.rate).rounded())
        let clock = ContinuousClock(), start = clock.now
        var notes: [String] = []
        let result = try await diarize(audio.samples, duration: duration, assets: assets, threshold: threshold,
                                       expectedSpeakerCount: expectedSpeakerCount, options: options,
                                       progress: { _ in }, failures: &notes)
        return (result.intervals, seconds(start.duration(to: clock.now)), result.recovered, notes)
    }

    /// Speaker intervals with the chosen engine. Community-1 path: VBx clustering, isolated-turn
    /// refinement when a count is supplied (unchanged), then the quiet-speaker check unless an exact
    /// count was supplied. Returns the embedder (Community-1 only) for wearer matching.
    private static func diarize(_ samples: [Float], duration: Int, assets: AudioAssets, threshold: Double,
                                expectedSpeakerCount: Int?, options: SpeakerOptions,
                                progress: @Sendable (String) async -> Void, failures: inout [String]) async throws
        -> (intervals: [SpeakerInterval], load: Double?, inference: Double?, recovered: [String], embedder: SpanEmbedder?) {
        let clock = ContinuousClock()
        if options.engine == .nemotron {
            guard assets.nemotronReady else {
                failures.append("Nemotron diarization: install the AudioModels folder that includes Nemotron3.")
                return ([], nil, nil, [], nil)
            }
            await progress("Tracking speakers with Nemotron 3")
            let start = clock.now
            let intervals = try await nemotronIntervals(samples, assets: assets)
            return (intervals, nil, seconds(start.duration(to: clock.now)), [], nil)
        }
        guard assets.diarizerReady else {
            failures.append("Diarization: install the pinned speaker models in Settings.")
            return ([], nil, nil, [], nil)
        }
        await progress("Loading speaker models")
        let start = clock.now
        let tryIsolatedTurns = expectedSpeakerCount.map { (2...6).contains($0) } ?? false
        var config = diarizerConfig(threshold: threshold, numSpeakers: tryIsolatedTurns ? nil : expectedSpeakerCount,
                                    minimumSpeakers: expectedSpeakerCount == nil ? options.minimumSpeakers : nil)
        let manager = OfflineDiarizerManager(config: config)
        let models = try diarizerModels(assets.diarizer)
        manager.initialize(models: models)
        let load = seconds(start.duration(to: clock.now))
        try Task.checkCancellation()
        await progress("Clustering anonymous speakers")
        let inference = clock.now
        let result = try await manager.process(audio: samples)
        var intervals = speakerIntervals(result, duration: duration)
        let embedder = SpanEmbedder(manager: manager)
        let tryAutomaticTurns = expectedSpeakerCount == nil && Set(intervals.map(\.speakerId)).count == 1
        if tryIsolatedTurns || tryAutomaticTurns {
            var refined: [SpeakerInterval]?
            do {
                refined = try await refineSpeakerTurns(samples, intervals: intervals, embedder: embedder,
                                                       expectedSpeakers: expectedSpeakerCount)
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append("Speaker turn clustering: \(error.localizedDescription)") }
            if let refined {
                intervals = refined
            } else if let expectedSpeakerCount {
                config.clustering.minSpeakers = expectedSpeakerCount
                config.clustering.maxSpeakers = expectedSpeakerCount
                let fallback = OfflineDiarizerManager(config: config)
                fallback.initialize(models: models)
                do {
                    let result = try await fallback.process(audio: samples)
                    intervals = speakerIntervals(result, duration: duration)
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append("Supplied speaker count: \(error.localizedDescription)") }
            }
        }
        var recovered: [String] = []
        if options.recoverRareSpeakers, expectedSpeakerCount == nil, !intervals.isEmpty {
            do {
                await progress("Checking for quiet speakers")
                let candidates = RareSpeakerRecovery.turns(intervals)
                let vectors = try await embedder.vectors(samples, spans: candidates.map(\.span))
                let turns = zip(candidates, vectors).map {
                    RareSpeakerRecovery.Turn(span: $0.0.span, speakerId: $0.0.speaker, vector: $0.1)
                }
                let recovery = RareSpeakerRecovery.recover(intervals, turns: turns, config: options.recovery)
                intervals = recovery.intervals
                recovered = recovery.recovered.keys.sorted()
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append("Quiet-speaker check: \(error.localizedDescription)") }
        }
        return (intervals, load, seconds(inference.duration(to: clock.now)), recovered, embedder)
    }

    /// Nemotron 3 Diarization over a whole file (the streaming Sortformer used for live replay, without
    /// the pacing clock). Arrival-ordered slots, up to 8 speakers, 10 ms frames.
    private static func nemotronIntervals(_ samples: [Float], assets: AudioAssets) async throws -> [SpeakerInterval] {
        guard let config = Nemotron3Config.preset(named: AudioAssets.nemotronPreset) else {
            throw ConversationError.unavailable("Unknown Nemotron 3 preset.")
        }
        let models = try await Nemotron3Models.load(config: config, directory: assets.nemotron, computeUnits: computeUnits)
        let diarizer = Nemotron3Diarizer(config: config, models: models)
        diarizer.reset()
        var probabilities: [Float] = []
        var frames = 0
        let blockSize = 16_000 * 10
        for start in stride(from: 0, to: samples.count, by: blockSize) {
            try Task.checkCancellation()
            diarizer.appendAudio(Array(samples[start..<min(start + blockSize, samples.count)]))
            for chunk in try diarizer.processBufferedAudio() {
                probabilities += chunk.probabilities
                frames += chunk.frameCount
            }
        }
        for chunk in try diarizer.finishStream() {
            probabilities += chunk.probabilities
            frames += chunk.frameCount
        }
        return Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames, numSpeakers: config.numSpeakers)
            .compactMap { segment -> SpeakerInterval? in
                let start = Int((Double(segment.startSeconds) * 1_000).rounded())
                let end = Int((Double(segment.endSeconds) * 1_000).rounded())
                guard end > start else { return nil }
                return SpeakerInterval(speakerId: "S\(segment.speakerIndex + 1)", startMs: start, endMs: end,
                                       timestampProvenance: "nemotron3_batch")
            }
    }

    /// Apple SpeechTranscriber output goes through the same word grouping, trimming and row splitting
    /// as Parakeet. Previously each attributed run became its own row, which broke sentences into
    /// one-word lines and let quotes cross rows.
    private static func segments(_ output: [SpeechTranscriber.Result], duration: Int, timeline: SpeakerTimeline) -> [Segment] {
        var runs: [(text: String, span: MillisecondSpan?, confidence: Float?)] = []
        for result in output {
            for run in result.text.runs {
                let text = String(result.text[run.range].characters)
                let span = run.audioTimeRange.flatMap { clip($0.start.seconds, $0.end.seconds, duration) }
                runs.append((text, span, run.transcriptionConfidence.map(Float.init)))
            }
            runs.append((" ", nil, nil))   // results are separate utterances
        }
        let fallback = output.map { String($0.text.characters) }.joined(separator: " ")
        return ASRWordGrouping.segments(ASRWordGrouping.tokens(fromRuns: runs), timeline: timeline, fallbackText: fallback)
            .map { segment in
                var copy = Segment(id: segment.id, speakerId: segment.speakerId, startMs: segment.startMs, endMs: segment.endMs,
                                   rawText: segment.rawText, words: segment.words, timestampProvenance: "apple_speech")
                copy.qualityFlags = segment.qualityFlags
                return copy
            }
    }

    static func enrollWearer(url: URL, assets: AudioAssets) async throws -> [Double] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let samples = try DecodedAudio.read(url).samples
        guard (240_000...480_000).contains(samples.count) else {
            throw ConversationError.invalid("Choose 15–30 seconds of clean, single-speaker enrollment audio.")
        }
        let manager = OfflineDiarizerManager(config: diarizerConfig(threshold: 0.6, numSpeakers: nil))
        manager.initialize(models: try diarizerModels(assets.diarizer))
        // Same window length as the test windows (duration mismatch hurts verification), and only
        // windows that are mostly speech, so silence cannot dominate the template.
        let windowMs = WearerMatch.minimumWindowMs
        let windows = stride(from: 0, to: samples.count / 16 - windowMs + 1, by: windowMs).compactMap { start in
            MillisecondSpan(start, start + windowMs)
        }.filter { SpanEmbedder.speechFraction(samples, $0) >= 0.5 }
        let vectors = try await SpanEmbedder(manager: manager).vectors(samples, spans: windows).compactMap { $0 }
        guard let template = WearerMatch.template(vectors) else {
            throw ConversationError.invalid("Enrollment needs at least three usable speech windows.")
        }
        return template
    }

    private static func speakerIntervals(_ result: DiarizationResult, duration: Int,
                                         canonicalLabels: Bool = true) -> [SpeakerInterval] {
        let sorted = result.segments.sorted { $0.startTimeSeconds < $1.startTimeSeconds }
        var labels: [String: String] = [:]
        return sorted.compactMap { activity in
            guard let span = clip(Double(activity.startTimeSeconds), Double(activity.endTimeSeconds), duration) else { return nil }
            let speaker = canonicalLabels ? labels[activity.speakerId] ?? "S\(labels.count + 1)" : activity.speakerId
            labels[activity.speakerId] = speaker
            return SpeakerInterval(speakerId: speaker, startMs: span.startMs, endMs: span.endMs,
                                   timestampProvenance: "diarization")
        }
    }

    private static func refineSpeakerTurns(_ samples: [Float], intervals: [SpeakerInterval], embedder: SpanEmbedder,
                                           expectedSpeakers: Int?) async throws -> [SpeakerInterval]? {
        let timeline = SpeakerTimeline(intervals)
        guard timeline.overlap().isEmpty else { return nil }
        let turns = MillisecondSpan.union(timeline.speakers.values.flatMap { $0 })
        guard ((expectedSpeakers ?? 2) * 2...SpeakerTurnClustering.maximumTurns).contains(turns.count),
              turns.allSatisfy({ (1_500...10_000).contains($0.length) }) else { return nil }
        let embedded = try await embedder.vectors(samples, spans: turns)
        guard embedded.allSatisfy({ $0 != nil }) else { return nil }
        let vectors = embedded.compactMap { $0 }
        guard let labels = SpeakerTurnClustering.labels(vectors: vectors, expectedSpeakers: expectedSpeakers) else { return nil }
        return zip(turns, labels).map { turn, label in
            SpeakerInterval(speakerId: "S\(label)", startMs: turn.startMs, endMs: turn.endMs,
                            timestampProvenance: "diarization_turn_clustering")
        }
    }

    /// Closed-set wearer matching (see `WearerSession`): one centroid per diarized speaker from its
    /// solo speech, a session decision with a margin over the runner-up, then per-window decisions
    /// that must beat every other speaker's centroid. Other speakers' vectors stay in memory only.
    private static func wearerMatches(_ samples: [Float], intervals: [SpeakerInterval], embedder: SpanEmbedder,
                                      template: [Double]) async throws -> (WearerSession.Decision, [WearerWindow]) {
        let timeline = SpeakerTimeline(intervals)
        var speakers: [WearerSession.Speaker] = []
        for speaker in timeline.speakers.keys.sorted() {
            let solo = timeline.soloSpans(for: speaker)
            // Up to eight of the longest solo pieces, each at most one 10 s model window.
            let pieces = solo.flatMap { span in
                stride(from: span.startMs, to: span.endMs, by: 10_000).compactMap { MillisecondSpan($0, min(span.endMs, $0 + 10_000)) }
            }.filter { $0.length >= 1_500 }.sorted { ($0.length, $1.startMs) > ($1.length, $0.startMs) }.prefix(8)
            let vectors = try await embedder.vectors(samples, spans: Array(pieces)).compactMap { $0 }
            if let centroid = WearerSession.centroid(vectors) {
                speakers.append(WearerSession.Speaker(speakerId: speaker, centroid: centroid,
                                                      cleanMs: solo.reduce(0) { $0 + $1.length }))
            }
        }
        let session = WearerSession.decideSession(template: template, speakers: speakers)

        let windows = MillisecondSpan.union(timeline.speakers.values.flatMap { $0 }).flatMap { span in
            stride(from: span.startMs, to: span.endMs, by: WearerMatch.minimumWindowMs).compactMap { start in
                MillisecondSpan(start, min(span.endMs, start + WearerMatch.minimumWindowMs))
            }
        }
        // The single speaker active for the whole window, else nil (overlap or partial coverage).
        let owners = windows.map { region -> String? in
            let active = timeline.speakers.compactMap { id, spans -> (String, Int)? in
                let covered = spans.compactMap { $0.intersection(region)?.length }.reduce(0, +)
                return covered > 0 ? (id, covered) : nil
            }
            guard active.count == 1, active[0].1 == region.length, region.length >= WearerMatch.minimumWindowMs else { return nil }
            return active[0].0
        }
        let eligible = zip(windows, owners).filter { $0.1 != nil }.map(\.0)
        var vectors: [Int: [Double]] = [:]
        for (span, vector) in zip(eligible, try await embedder.vectors(samples, spans: eligible)) {
            if let vector { vectors[span.startMs] = vector }
        }
        let decisions = zip(windows, owners).map { region, owner in
            WearerWindow(startMs: region.startMs, endMs: region.endMs,
                         decision: WearerSession.decideWindow(vectors[region.startMs], template: template,
                                                              windowSpeakerId: owner, session: session,
                                                              speakers: speakers, durationMs: region.length))
        }
        return (session, decisions)
    }

    /// Speaker embeddings for arbitrary spans via FluidAudio 0.18.5 `embedSpans`, which repeats
    /// each span to fill the 10 s model window and re-centres the filter bank on non-silent frames.
    /// The previous extractor zero-padded spans into the window; the FBank model subtracts a mean
    /// over all 998 frames, so the padding dominated and short spans lost the voice (FluidAudio
    /// #968: 1–4 s AMI spans matched the right centroid 25–36% of the time, versus 81%+ tiled).
    struct SpanEmbedder {
        let manager: OfflineDiarizerManager

        func vectors(_ samples: [Float], spans: [MillisecondSpan]) async throws -> [[Double]?] {
            try Task.checkCancellation()
            let usable = spans.filter { $0.length >= 1_500 && $0.startMs * 16 < samples.count }
            guard !usable.isEmpty else { return spans.map { _ in nil } }
            let ranges = usable.map { Double($0.startMs) / 1_000 ..< Double($0.endMs) / 1_000 }
            let output = try await manager.embedSpans(audioSource: ArrayAudioSampleSource(samples: samples), spans: ranges)
            var byStart: [Int: [Double]] = [:]
            for (span, vector) in zip(usable, output)
            where !vector.isEmpty && vector.allSatisfy(\.isFinite) && vector.contains(where: { $0 != 0 }) {
                byStart[span.startMs] = vector.map(Double.init)
            }
            return spans.map { byStart[$0.startMs] }
        }

        /// Fraction of 20 ms frames whose mean power exceeds 1e-4 (about −40 dBFS).
        static func speechFraction(_ samples: [Float], _ span: MillisecondSpan) -> Double {
            let lower = min(samples.count, span.startMs * 16), upper = min(samples.count, span.endMs * 16)
            let frames = stride(from: lower, to: upper - 319, by: 320).map { start -> Bool in
                var power: Float = 0
                for index in start..<start + 320 { power += samples[index] * samples[index] }
                return power / 320 > 1e-4
            }
            return frames.isEmpty ? 0 : Double(frames.filter { $0 }.count) / Double(frames.count)
        }
    }

    private static func model(_ name: String, at directory: URL, configuration: MLModelConfiguration) throws -> MLModel {
        try MLModel(contentsOf: directory.appending(path: "\(name).mlmodelc"), configuration: configuration)
    }

    private static func asrModels(_ directory: URL, computeUnits: MLComputeUnits) throws -> AsrModels {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let data = try Data(contentsOf: directory.appending(path: "parakeet_v3_vocab.json"))
        let vocab = try JSONDecoder().decode([String: String].self, from: data)
        var vocabulary: [Int: String] = [:]
        for (key, text) in vocab { if let id = Int(key) { vocabulary[id] = text } }
        guard !vocabulary.isEmpty else { throw ConversationError.invalid("Parakeet vocabulary is empty.") }
        return try AsrModels(encoder: model("Encoder", at: directory, configuration: configuration),
            preprocessor: model("Preprocessor", at: directory, configuration: configuration),
            decoder: model("Decoder", at: directory, configuration: configuration),
            joint: model("JointDecision", at: directory, configuration: configuration), configuration: configuration,
            vocabulary: vocabulary, version: .v3)
    }

    private static func diarizerModels(_ directory: URL) throws -> OfflineDiarizerModels {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        struct Parameters: Decodable {
            struct Tensor: Decodable { let data_base64: String }
            let tensors: [String: Tensor]
        }
        let params = try JSONDecoder().decode(Parameters.self,
            from: Data(contentsOf: directory.appending(path: "plda-parameters.json")))
        guard let string = params.tensors["psi"]?.data_base64, let psi = Data(base64Encoded: string),
              !psi.isEmpty, psi.count.isMultiple(of: MemoryLayout<Float>.size) else {
            throw ConversationError.invalid("Invalid PLDA parameters.")
        }
        let floats: [Double] = psi.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 4).map { offset in
                Double(Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))))
            }
        }
        guard floats.allSatisfy(\.isFinite) else { throw ConversationError.invalid("Invalid PLDA values.") }
        return try OfflineDiarizerModels(segmentationModel: model("Segmentation", at: directory, configuration: configuration),
            fbankModel: model("FBank", at: directory, configuration: configuration),
            embeddingModel: model("Embedding", at: directory, configuration: configuration),
            pldaRhoModel: model("PldaRho", at: directory, configuration: configuration), pldaPsi: floats, compilationDuration: 0)
    }

    private static func clip(_ start: Double, _ end: Double, _ duration: Int) -> MillisecondSpan? {
        guard start.isFinite, end.isFinite, start < Double(duration) / 1_000, end > 0 else { return nil }
        return MillisecondSpan(Int((max(0, start) * 1_000).rounded()),
                               Int((min(Double(duration) / 1_000, end) * 1_000).rounded()))
    }

    /// Token-to-word grouping, word-span trimming and row splitting live in
    /// `ConversationCore.ASRWordGrouping`, where they are unit-tested.
    private static func segments(_ output: ASRResult, duration: Int, timeline: SpeakerTimeline) -> [Segment] {
        let tokens = (output.tokenTimings ?? []).map { token in
            ASRToken(text: token.token, span: clip(token.startTime, token.endTime, duration),
                     confidence: token.confidence.isFinite ? token.confidence : nil)
        }
        return ASRWordGrouping.segments(tokens, timeline: timeline, fallbackText: output.text)
    }
}
