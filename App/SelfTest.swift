import ConversationCore
import Foundation
import Network
import os
import SwiftUI
import UIKit

/// Headless on-device test run of the app's real pipelines. Launch with the `-SelfTest` argument:
///
///   xcrun devicectl device process launch --device <udid> <bundle id> -SelfTest
///
/// It writes Documents/SelfTest/results.json after every case and appends to progress.log, so a run
/// cut short still leaves evidence. Pull both with `devicectl device copy from` (scripts/device-selftest.sh).
///
/// Inputs (missing ones are reported as skipped, not failed):
/// - GGUF: the imported copy in Application Support/Models, else a pinned GGUF in Documents.
///   `-SelfTestModel 1.7b|4b|1.5b|3b` limits the run to one variant.
///   `-SelfTestOnly extraction|audio` runs one half; `-SelfTestFixtures alternating,overlap` limits the WAVs.
///   `-SelfTestExpectedSpeakers N` passes a speaker count to diarization; `-SelfTestCompareExpectedSpeakers`
///   re-runs each fixture with its gold speaker count and records both DERs.
///   `-SelfTestSoakMinutes N` then loops audio + extraction for N minutes (run unplugged for battery data).
/// Every 30 s the run samples thermal state, battery, available memory and the current stage. Network
/// reachability is recorded throughout, and any URLSession request made in the process is logged.
/// - Reference transcripts: Documents/SelfTest/<name>.assemblyai.json or <name>.deepgram.json, scored for WER,
///   DER, missed speakers, timing and fillers. `-SelfTestReferenceSemantics` also extracts findings from the
///   reference transcript with the first verified GGUF and reports agreement with ours.
/// - `-SelfTestASRCompare` also transcribes each clip with Apple SpeechTranscriber and scores Parakeet, Apple
///   and any AssemblyAI/Deepgram reference against Documents/SelfTest/<name>.reference.txt (human-verified
///   text you write or correct by hand), the synthetic gold text, and each other.
/// - `-SelfTestDiarizationSweep` diarizes each clip with gold under several speaker settings (baseline,
///   quiet-speaker check, thresholds 0.5/0.7, "at least" gold count, Nemotron) and records DER and missed speakers.
/// - Audio models: the installed copy, else Documents/AudioModels (installed through the normal checked path).
/// - Transcript gold: Documents/SelfTest/*Gold.json, else the bundled Transcript, HeldOut and DeviceRegression gold sets.
/// - Audio: Documents/SelfTest/<name>.wav with <name>.gold.json from scripts/make-audio-fixtures.py.
enum SelfTest {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-SelfTest") }
    /// The Settings entry: debug builds and TestFlight (sandbox receipt) only.
    static var entryVisible: Bool {
        #if DEBUG
        return true
        #else
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #endif
    }

    static let fullFlowFixtures: Set<String> = ["alternating"]

    struct Step: Encodable { let name: String; let status: String; let seconds: Double?; let detail: String }
    struct Device: Encodable {
        let model: String, system: String, physicalMemoryMB: Int, availableMemoryMBAtStart: Int
        let thermalState: String, lowPowerMode: Bool, appBuild: String
    }
    struct CaseResult: Encodable {
        let id: String
        let tp: Int, fp: Int, fn: Int
        let ownerCorrect: Int, dueCorrect: Int, statusCorrect: Int
        let rejected: Int, chunksFailed: Int
        var exampleCopies = 0, reclassified = 0
        var passTimings: [GGUFReasoning.PassTiming] = []
        let seconds: Double
        let predictions: [String]
        let missed: [String]
        let failures: [String]
    }
    struct ExtractionRun: Encodable {
        let model: String
        let goldFile: String
        var loadSeconds: Double?
        var availableMemoryMBBeforeLoad: Int
        var cases: [CaseResult] = []
        var tp = 0, fp = 0, fn = 0
        var precision: Double?, recall: Double?, f1: Double?
        var error: String?
    }
    struct AudioRun: Encodable {
        let fixture: String
        let durationMs: Int?
        var seconds: Double?
        var referenceText: String?
        var transcript: String?
        var wordError: WordError?
        var diarizationError: DiarizationError?
        var goldSpeakers: Int?
        var predictedSpeakers: Int?
        var wearerSession: WearerSession.Decision?
        var stageErrors: [String] = []
        var asrLoadSeconds: Double?, asrSeconds: Double?, diarizationLoadSeconds: Double?, diarizationSeconds: Double?
        var peakProcessMB: Int?
        var fullFlowFindings: [String]?
        var fullFlowError: String?
        /// Debug detail for the speech -> findings step: the segments the model saw, its raw output per
        /// chunk before quote validation, and the same turns re-imported as a plain "speaker: text" file.
        var fullFlowSegments: [String]?
        var fullFlowWords: [String]?
        var speakerIntervals: [String]?
        var fullFlowRejected: Int?
        var fullFlowChunks: String?
        var fullFlowRaw: [String]?
        var textFlowFindings: [String]?
        var textFlowRejected: Int?
        var textFlowRaw: [String]?
        var textFlowError: String?
        var fullFlowPasses: [GGUFReasoning.PassTiming]?
        var timing: TimingScore?
        var trace: TraceSize?
        var assemblyAI: ReferenceScore?
        var expectedSpeakers: Int?
        var diarizationErrorWithGoldSpeakerCount: DiarizationError?
        var wearerSummary: String?
        var speakerCoverage: SpeakerCoverage?
        var recoveredSpeakers: [String]?
        var stageAvailableMemoryMB: [String: Int]?
        var references: [String: ReferenceScore] = [:]
        var referenceAgreement: [String: SemanticAgreement] = [:]
        var sweep: [SweepRow] = []
        /// `-SelfTestASRCompare`: Parakeet vs Apple SpeechTranscriber vs the commercial references, each scored
        /// against the human-verified `<name>.reference.txt` when present, else the fixture's gold text.
        var asrComparison: ASRComparison?
        var appleTranscript: String?
        var error: String?
    }
    struct SweepRow: Encodable {
        let setting: String
        let diarizationError: DiarizationError?
        let coverage: SpeakerCoverage?
        let recovered: [String]
        let seconds: Double?
        let error: String?
    }
    struct Sample: Encodable {
        let seconds: Double
        let thermalState: String
        let batteryLevel: Float?
        let batteryState: String
        let availableMemoryMB: Int
        let lowPowerMode: Bool
        let stage: String
    }
    struct NetworkRecord: Encodable {
        let seconds: Double
        let status: String
        let interfaces: [String]
    }
    struct SoakRun: Encodable {
        let minutesRequested: Int
        var iterations = 0
        var iterationSeconds: [Double] = []
        var audioSecondsProcessed = 0.0
        var batteryStart: Float?
        var batteryEnd: Float?
        var batteryPercentPerHour: Double?
        var batteryPercentPerAudioHour: Double?
        var secondsByThermalState: [String: Double] = [:]
        var error: String?
    }
    struct Results: Encodable {
        let startedAt: Date
        var finishedAt: Date?
        let device: Device
        var steps: [Step] = []
        var extraction: [ExtractionRun] = []
        var audio: [AudioRun] = []
        var samples: [Sample] = []
        var network: [NetworkRecord] = []
        /// Hosts of any URLSession request made while the self-test ran (expected: none).
        var urlRequests: [String] = []
        var soak: SoakRun?
    }

    struct GoldCase: Decodable {
        struct Item: Decodable {
            let kind: String; let description: String; let owner: String?; let due: String?
            let evidenceIds: [String]; let status: String; let optional: Bool?
        }
        let id: String
        let source: String
        let gold: [Item]
        let repeatBeforeSuffix: Int?
        let suffix: String?
        var text: String {
            repeatBeforeSuffix.map { String(repeating: source + "\n", count: $0) + (suffix ?? "").drop(while: \.isNewline) } ?? source
        }
    }
    struct AudioGold: Decodable {
        let fixture: String
        let durationMs: Int
        let referenceText: String
        let speakerIntervals: [SpeakerInterval]
    }

    static var documents: URL { URL.documentsDirectory }
    static var inputDirectory: URL { documents.appending(path: "SelfTest", directoryHint: .isDirectory) }
    static var modelDirectory: URL { URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory) }

    /// Same matching as Sources/ExtractEval: one-to-one on kind plus at least one cited gold row.
    static func score(_ c: GoldCase, _ found: [Finding]) -> (tp: Int, fp: Int, fn: Int, owner: Int, due: Int, status: Int, missed: [String]) {
        var used = Set<Int>()
        var tp = 0, fn = 0, owner = 0, due = 0, status = 0
        var missed: [String] = []
        for g in c.gold.sorted(by: { ($0.optional ?? false ? 1 : 0) < ($1.optional ?? false ? 1 : 0) }) {
            let ids = Set(g.evidenceIds)
            if let i = found.indices.first(where: { !used.contains($0) && found[$0].kind.rawValue == g.kind
                    && !ids.isDisjoint(with: found[$0].evidence.map(\.segmentId)) }) {
                used.insert(i)
                if g.optional == true { continue }
                tp += 1
                let f = found[i]
                if f.ownerSpeakerId == g.owner { owner += 1 }
                if (f.dueText?.lowercased()).map({ $0.contains((g.due ?? "\u{1}").lowercased()) }) ?? (g.due == nil) { due += 1 }
                if f.status.rawValue == g.status { status += 1 }
            } else if g.optional != true {
                fn += 1
                missed.append("\(g.kind): \(g.description)")
            }
        }
        return (tp, found.count - used.count, fn, owner, due, status, missed)
    }

    static func describe(_ f: Finding) -> String {
        "\(f.kind.rawValue) | \(f.description) | owner=\(f.ownerSpeakerId ?? "-") due=\(f.dueText ?? "-") status=\(f.status.rawValue) | \(f.evidence.map(\.segmentId).joined(separator: ","))"
    }

    static func describeRaw(_ f: Finding) -> String {
        "\(f.kind.rawValue) | \(f.description) | owner=\(f.ownerSpeakerId ?? "-") | "
            + f.evidence.map { "\($0.segmentId): \"\($0.quote)\"" }.joined(separator: " + ")
    }

    static func value(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var availableMB: Int { Int(os_proc_available_memory() / 1_000_000) }

    static func machine() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func requestedVariants() -> [GGUFVariant] {
        let args = ProcessInfo.processInfo.arguments
        let names: [String: GGUFVariant] = ["1.7b": .qwen3, "4b": .qwen3Instruct4B, "1.5b": .small, "3b": .large]
        if let i = args.firstIndex(of: "-SelfTestModel"), i + 1 < args.count, let v = names[args[i + 1].lowercased()] { return [v] }
        return GGUFVariant.allCases
    }

    @MainActor
    static func run(log: SelfTestLog) async {
        try? FileManager.default.createDirectory(at: inputDirectory, withIntermediateDirectories: true)
        let resultsURL = inputDirectory.appending(path: "results.json")
        let logURL = inputDirectory.appending(path: "progress.log")
        try? FileManager.default.removeItem(at: resultsURL)
        try? Data().write(to: logURL)
        log.attach(logURL)

        let info = ProcessInfo.processInfo
        var results = Results(startedAt: Date(), device: Device(
            model: machine(), system: info.operatingSystemVersionString,
            physicalMemoryMB: Int(info.physicalMemory / 1_000_000), availableMemoryMBAtStart: availableMB,
            thermalState: "\(info.thermalState.rawValue)", lowPowerMode: info.isLowPowerModeEnabled,
            appBuild: BuildInfo.summary))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let monitor = SelfTestMonitor()
        monitor.start()
        defer { monitor.stop() }
        func save() {
            results.samples = monitor.samples
            results.network = monitor.network
            results.urlRequests = URLRequestLog.shared.hosts
            if let data = try? encoder.encode(results) { try? data.write(to: resultsURL) }
        }
        func step(_ name: String, _ status: String, _ seconds: Double? = nil, _ detail: String) {
            results.steps.append(Step(name: name, status: status, seconds: seconds, detail: detail))
            log.add("[\(status.uppercased())] \(name): \(detail)")
            save()
        }
        let clock = ContinuousClock()
        log.add("Self-test on \(results.device.model), \(results.device.system), \(results.device.physicalMemoryMB) MB RAM, \(availableMB) MB available")
        save()

        // 1. Apple providers (expected unavailable on iPhone 15).
        step("Apple Foundation Models", AppleReasoning.availability == nil ? "pass" : "skip", nil,
             AppleReasoning.availability ?? "available")

        // 2. Reasoning models: find, verify checksum, extract on gold transcripts.
        var verified: [(GGUFVariant, URL)] = []
        for variant in requestedVariants() {
            let candidates = [modelDirectory.appending(path: variant.filename), documents.appending(path: variant.filename)]
            guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { continue }
            let start = clock.now
            do {
                let found = try await Task.detached { try GGUFAsset.verify(url) }.value
                guard found == variant else { throw ConversationError.invalid("size matched \(found.name)") }
                verified.append((variant, url))
                step("GGUF checksum \(variant.name)", "pass", seconds(start.duration(to: clock.now)), url.lastPathComponent)
            } catch {
                step("GGUF checksum \(variant.name)", "fail", seconds(start.duration(to: clock.now)), error.localizedDescription)
            }
        }
        if verified.isEmpty { step("GGUF", "skip", nil, "No pinned GGUF in Application Support/Models or Documents.") }

        let goldFiles: [URL] = {
            let local = (try? FileManager.default.contentsOfDirectory(at: inputDirectory, includingPropertiesForKeys: nil))?
                .filter { $0.lastPathComponent.hasSuffix("Gold.json") }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
            if !local.isEmpty { return local }
            // Without files pushed from a Mac (Settings entry on a tester's phone), use the bundled sets.
            return ["TranscriptGold", "HeldOutGold", "DeviceRegressionGold"]
                .compactMap { Bundle.main.url(forResource: $0, withExtension: "json") }
        }()
        let includeLong = info.arguments.contains("-SelfTestIncludeLong")

        let only = value("-SelfTestOnly")
        for (variant, url) in verified where only == nil || only == "extraction" {
            for goldURL in goldFiles {
                let cases: [GoldCase]
                do { cases = try JSONDecoder().decode([GoldCase].self, from: Data(contentsOf: goldURL)) }
                catch { step("Read \(goldURL.lastPathComponent)", "fail", nil, error.localizedDescription); continue }
                let provider = GGUFReasoning(asset: GGUFAsset(url: url, variant: variant))
                var run = ExtractionRun(model: provider.modelName, goldFile: goldURL.lastPathComponent,
                                        availableMemoryMBBeforeLoad: availableMB)
                let index = results.extraction.count
                results.extraction.append(run)
                monitor.stage = "extraction \(variant.name) \(goldURL.lastPathComponent)"
                log.add("Loading \(variant.name) (\(availableMB) MB available)")
                let loadStart = clock.now
                do {
                    try await provider.load()
                    run.loadSeconds = seconds(loadStart.duration(to: clock.now))
                    log.add(String(format: "Loaded in %.1f s (%d MB available)", run.loadSeconds ?? 0, availableMB))
                } catch {
                    run.error = "load: \(error.localizedDescription)"
                    results.extraction[index] = run
                    step("Load \(variant.name)", "fail", nil, error.localizedDescription)
                    continue
                }
                for c in cases where includeLong || c.id != "long_input" {
                    let start = clock.now
                    var found: [Finding] = [], rejected = 0, failed = 0, failures: [String] = []
                    var copies = 0, relabelled = 0
                    await provider.clearPassTimings()
                    do {
                        let conversation = try Conversation.imported(Data(c.text.utf8), isJSON: c.id == "malformed_json")
                        let report = try await SemanticPipeline.run(conversation, provider: provider)
                        found = report.findings; rejected = report.rejectedFindings; failed = report.chunksFailed; failures = report.failures
                        copies = report.exampleCopies; relabelled = report.reclassified
                    } catch { failures = ["import/run: \(error.localizedDescription)"] }
                    let s = score(c, found)
                    var result = CaseResult(id: c.id, tp: s.tp, fp: s.fp, fn: s.fn, ownerCorrect: s.owner, dueCorrect: s.due,
                                            statusCorrect: s.status, rejected: rejected, chunksFailed: failed,
                                            seconds: seconds(start.duration(to: clock.now)),
                                            predictions: found.map(describe), missed: s.missed, failures: failures)
                    result.exampleCopies = copies; result.reclassified = relabelled
                    result.passTimings = await provider.passTimings
                    run.cases.append(result)
                    run.tp += s.tp; run.fp += s.fp; run.fn += s.fn
                    let p = run.tp + run.fp > 0 ? Double(run.tp) / Double(run.tp + run.fp) : nil
                    let r = run.tp + run.fn > 0 ? Double(run.tp) / Double(run.tp + run.fn) : nil
                    run.precision = p; run.recall = r
                    run.f1 = p.flatMap { p in r.map { r in p + r > 0 ? 2 * p * r / (p + r) : 0 } }
                    results.extraction[index] = run
                    save()
                    log.add(String(format: "%@ tp=%d fp=%d fn=%d %.1fs%@", c.id, s.tp, s.fp, s.fn, result.seconds,
                                   failures.isEmpty ? "" : " FAIL: \(failures.joined(separator: "; "))"))
                    log.add("  " + passSummary(result.passTimings))
                }
                await provider.unload()
                log.add(String(format: "%@ on %@: tp=%d fp=%d fn=%d precision=%.2f recall=%.2f",
                               variant.name, goldURL.lastPathComponent, run.tp, run.fp, run.fn, run.precision ?? 0, run.recall ?? 0))
            }
        }

        if only == "extraction" { results.finishedAt = Date(); save(); log.finish(); return }

        // 3. Audio models: installed copy, else install from Documents/AudioModels through the checked path.
        let assets = AudioAssets(directory: modelDirectory.appending(path: "AudioModels"))
        if !(assets.asrReady && assets.diarizerReady) {
            let source = documents.appending(path: "AudioModels", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: source.path),
               let manifest = Bundle.main.url(forResource: "AudioModels", withExtension: "sha256") {
                let start = clock.now
                log.add("Installing audio models from Documents/AudioModels")
                do {
                    try await Task.detached { try assets.install(from: source, manifest: manifest) }.value
                    step("Install audio models", "pass", seconds(start.duration(to: clock.now)), "checksums verified")
                } catch {
                    step("Install audio models", "fail", seconds(start.duration(to: clock.now)), error.localizedDescription)
                }
            }
        }
        guard assets.asrReady && assets.diarizerReady else {
            step("Audio", "skip", nil, "Audio models are not installed.")
            results.finishedAt = Date(); save(); log.finish(); return
        }
        step("Audio models", "pass", nil, "Parakeet and diarizer ready\(assets.nemotronReady ? ", Nemotron ready" : "")")

        // 4. Wearer enrollment (if the fixture is present).
        var template: [Double]?
        let enrollment = inputDirectory.appending(path: "wearer-enrollment.wav")
        if FileManager.default.fileExists(atPath: enrollment.path) {
            let start = clock.now
            do {
                template = try await AudioPipeline.enrollWearer(url: enrollment, assets: assets)
                step("Wearer enrollment", "pass", seconds(start.duration(to: clock.now)), "template from wearer-enrollment.wav (voice A)")
            } catch {
                step("Wearer enrollment", "fail", seconds(start.duration(to: clock.now)), error.localizedDescription)
            }
        }

        // 5. Batch audio on each fixture, scored against its scheduled-activity gold.
        let wavs = ((try? FileManager.default.contentsOfDirectory(at: inputDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "wav" && $0.lastPathComponent != "wearer-enrollment.wav" }
            .filter { wav in value("-SelfTestFixtures").map { $0.split(separator: ",").contains(Substring(wav.deletingPathExtension().lastPathComponent)) } ?? true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if wavs.isEmpty { step("Audio fixtures", "skip", nil, "No WAV files in Documents/SelfTest.") }
        for wav in wavs {
            let name = wav.deletingPathExtension().lastPathComponent
            let gold = try? JSONDecoder().decode(AudioGold.self, from: Data(contentsOf: wav.deletingPathExtension().appendingPathExtension("gold.json")))
            var run = AudioRun(fixture: name, durationMs: gold?.durationMs)
            run.referenceText = gold?.referenceText
            run.goldSpeakers = gold.map { Set($0.speakerIntervals.map(\.speakerId)).count }
            let index = results.audio.count
            results.audio.append(run)
            monitor.stage = "audio \(name)"
            log.add("Audio \(name) (\(availableMB) MB available)")
            let start = clock.now
            do {
                let expected = value("-SelfTestExpectedSpeakers").flatMap(Int.init)
                run.expectedSpeakers = expected
                let report = try await AudioPipeline.run(url: wav, assets: assets, synthetic: true, clusteringThreshold: 0.6,
                                                         expectedSpeakerCount: expected, wearerTemplate: template,
                                                         speechProvider: .parakeet) { stage in
                    await MainActor.run { log.add("  \(stage)") }
                }
                run.seconds = seconds(start.duration(to: clock.now))
                let transcript = report.conversation.segments.map(\.rawText).joined(separator: " ")
                run.transcript = transcript
                if let gold, !gold.referenceText.isEmpty {
                    run.wordError = Evaluation.wordError(reference: gold.referenceText, prediction: transcript)
                }
                if let gold {
                    run.diarizationError = try? Evaluation.diarizationError(reference: gold.speakerIntervals,
                                                                           prediction: report.conversation.speakerIntervals)
                }
                run.predictedSpeakers = Set(report.conversation.speakerIntervals.map(\.speakerId)).count
                run.wearerSession = report.wearerSession
                run.wearerSummary = report.wearerSession?.summary
                if let gold {
                    run.timing = TimingEvaluation.score(schedule: gold.speakerIntervals, referenceText: gold.referenceText,
                                                        words: report.conversation.segments.flatMap(\.words))
                }
                run.trace = try? TraceSize.measure(report.conversation)
                run.stageErrors = report.stageErrors
                run.recoveredSpeakers = report.recoveredSpeakers
                run.stageAvailableMemoryMB = report.stageAvailableMemoryMB
                if let gold {
                    run.speakerCoverage = SpeakerCoverage.measure(reference: gold.speakerIntervals,
                                                                  prediction: report.conversation.speakerIntervals)
                }
                for service in ["assemblyai", "deepgram"] {
                    let referenceURL = wav.deletingPathExtension().appendingPathExtension("\(service).json")
                    guard FileManager.default.fileExists(atPath: referenceURL.path) else { continue }
                    do {
                        let reference = try ReferenceTranscript.load(Data(contentsOf: referenceURL))
                        let score = ReferenceScore.score(reference: reference, conversation: report.conversation)
                        run.references[service] = score
                        if service == "assemblyai" { run.assemblyAI = score }
                        log.add(String(format: "  vs %@: WER %@ (no fillers %@), DER %@, missed speakers %@, median start error %@ ms",
                                       service, score.wordError.rate.map { String(format: "%.2f", $0) } ?? "-",
                                       score.wordErrorWithoutFillers.rate.map { String(format: "%.2f", $0) } ?? "-",
                                       score.diarizationError?.rate.map { String(format: "%.2f", $0) } ?? "-",
                                       score.speakerCoverage.map { $0.missedSpeakers.isEmpty ? "none" : $0.missedSpeakers.joined(separator: ",") } ?? "-",
                                       score.medianStartErrorMs.map(String.init) ?? "-"))
                        if info.arguments.contains("-SelfTestReferenceSemantics"), let first = verified.first {
                            monitor.stage = "reference semantics \(name) \(service)"
                            let gguf = GGUFReasoning(asset: GGUFAsset(url: first.1, variant: first.0))
                            do {
                                try await gguf.load()
                                let referenceConversation = reference.conversation()
                                let ours = try await SemanticPipeline.run(report.conversation, provider: gguf)
                                let theirs = try await SemanticPipeline.run(referenceConversation, provider: gguf)
                                let agreement = SemanticAgreement.compare(ours: ours.findings, in: report.conversation,
                                                                          reference: theirs.findings, in: referenceConversation)
                                run.referenceAgreement[service] = agreement
                                log.add("  findings vs \(service) transcript: \(agreement.matched) matched, \(agreement.ours) ours, \(agreement.reference) from reference")
                            } catch { run.stageErrors.append("Reference semantics (\(service)): \(error.localizedDescription)") }
                            await gguf.unload()
                        }
                    } catch { run.stageErrors.append("\(service) reference: \(error.localizedDescription)") }
                }
                if info.arguments.contains("-SelfTestASRCompare") {
                    monitor.stage = "asr compare \(name)"
                    var systems: [String: (text: String, seconds: Double?)] = ["parakeet": (report.rawASR ?? transcript, report.asrSeconds)]
                    var references: [String: String] = [:]
                    if let gold, !gold.referenceText.isEmpty { references["gold"] = gold.referenceText }
                    let humanURL = wav.deletingPathExtension().appendingPathExtension("reference.txt")
                    if let human = try? String(contentsOf: humanURL, encoding: .utf8),
                       !human.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { references["human"] = human }
                    for service in ["assemblyai", "deepgram"] {
                        let url = wav.deletingPathExtension().appendingPathExtension("\(service).json")
                        if let data = try? Data(contentsOf: url), let reference = try? ReferenceTranscript.load(data) {
                            systems[service] = (reference.text, nil)
                            references[service] = reference.text
                        }
                    }
                    do {
                        let apple = try await AppleSpeech.analyze(url: wav)
                        let text = apple.results.map { String($0.text.characters) }.joined(separator: " ")
                        run.appleTranscript = text
                        systems["apple"] = (text, apple.inference)
                    } catch { run.stageErrors.append("Apple SpeechTranscriber: \(error.localizedDescription)") }
                    let comparison = ASRComparison.compare(systems: systems, references: references)
                    run.asrComparison = comparison
                    for row in comparison.ranking {
                        log.add(String(format: "  ASR %@ vs %@: WER %@ (no fillers %@)%@", row.system, row.reference,
                                       row.wordError.rate.map { String(format: "%.3f", $0) } ?? "-",
                                       row.wordErrorWithoutFillers.rate.map { String(format: "%.3f", $0) } ?? "-",
                                       row.seconds.map { String(format: " %.1fs", $0) } ?? ""))
                    }
                }
                run.asrLoadSeconds = report.asrLoadSeconds; run.asrSeconds = report.asrSeconds
                run.diarizationLoadSeconds = report.diarizationLoadSeconds; run.diarizationSeconds = report.diarizationSeconds
                run.peakProcessMB = report.peakProcessBytes.map { Int($0 / 1_000_000) }
                results.audio[index] = run
                save()
                if let coverage = run.speakerCoverage, !coverage.missedSpeakers.isEmpty {
                    log.add("  missed speakers: \(coverage.missedSpeakers.joined(separator: ", "))")
                }
                log.add(String(format: "  WER=%@ DER=%@ speakers %d/%d %.1fs%@",
                               run.wordError?.rate.map { String(format: "%.2f", $0) } ?? "-",
                               run.diarizationError?.rate.map { String(format: "%.2f", $0) } ?? "-",
                               run.predictedSpeakers ?? 0, run.goldSpeakers ?? 0, run.seconds ?? 0,
                               report.stageErrors.isEmpty ? "" : " ERR: \(report.stageErrors.joined(separator: "; "))"))
                if let timing = run.timing {
                    log.add(String(format: "  pauses %d/%d within %d ms, WPM %@ vs %@, longest word %d ms",
                                   timing.pausesWithinTolerance, timing.goldPauses, timing.toleranceMs,
                                   timing.predictedWPM.map { String(format: "%.0f", $0) } ?? "-",
                                   timing.goldWPM.map { String(format: "%.0f", $0) } ?? "-", timing.longestWordMs ?? 0))
                }
                if let summary = run.wearerSummary { log.add("  wearer: \(summary)") }
                // Item 3 before/after: diarization only, several speaker settings, same clip and gold.
                if info.arguments.contains("-SelfTestDiarizationSweep"), let gold, let count = run.goldSpeakers {
                    var settings: [(String, Double, Int?, SpeakerOptions)] = []
                    var baseline = SpeakerOptions(); baseline.recoverRareSpeakers = false
                    settings.append(("community 0.60 (before)", 0.6, nil, baseline))
                    settings.append(("community 0.60 + quiet-speaker check", 0.6, nil, SpeakerOptions()))
                    settings.append(("community 0.50 + check", 0.5, nil, SpeakerOptions()))
                    settings.append(("community 0.70 + check", 0.7, nil, SpeakerOptions()))
                    var atLeast = SpeakerOptions(); atLeast.minimumSpeakers = count
                    settings.append(("community 0.60 at least \(count)", 0.6, nil, atLeast))
                    settings.append(("community 0.60 exactly \(count)", 0.6, count, baseline))
                    var nemotron = SpeakerOptions(); nemotron.engine = .nemotron
                    settings.append(("nemotron 3", 0.6, nil, nemotron))
                    for (label, threshold, exact, options) in settings {
                        monitor.stage = "diarization sweep \(name) \(label)"
                        do {
                            let result = try await AudioPipeline.diarizeOnly(url: wav, assets: assets, threshold: threshold,
                                                                             expectedSpeakerCount: exact, options: options)
                            let row = SweepRow(setting: label,
                                               diarizationError: try? Evaluation.diarizationError(reference: gold.speakerIntervals, prediction: result.intervals),
                                               coverage: SpeakerCoverage.measure(reference: gold.speakerIntervals, prediction: result.intervals),
                                               recovered: result.recovered, seconds: result.seconds,
                                               error: result.notes.isEmpty ? nil : result.notes.joined(separator: "; "))
                            run.sweep.append(row)
                            log.add(String(format: "  sweep %@: DER %@, speakers %d/%d, missed %@", label,
                                           row.diarizationError?.rate.map { String(format: "%.3f", $0) } ?? "-",
                                           row.coverage?.predictedSpeakers ?? 0, count,
                                           row.coverage.map { $0.missedSpeakers.isEmpty ? "none" : $0.missedSpeakers.joined(separator: ",") } ?? "-"))
                        } catch {
                            run.sweep.append(SweepRow(setting: label, diarizationError: nil, coverage: nil, recovered: [],
                                                      seconds: nil, error: error.localizedDescription))
                        }
                        results.audio[index] = run
                        save()
                    }
                }
                // R-5: the same clip with the gold speaker count, to measure what "Expected speakers" buys.
                if info.arguments.contains("-SelfTestCompareExpectedSpeakers"), expected == nil, let gold, let count = run.goldSpeakers {
                    monitor.stage = "audio \(name) expected speakers"
                    if let again = try? await AudioPipeline.run(url: wav, assets: assets, synthetic: true, clusteringThreshold: 0.6,
                                                                expectedSpeakerCount: count, wearerTemplate: template,
                                                                speechProvider: .parakeet, progress: { _ in }) {
                        run.diarizationErrorWithGoldSpeakerCount = try? Evaluation.diarizationError(
                            reference: gold.speakerIntervals, prediction: again.conversation.speakerIntervals)
                        log.add("  DER with \(count) expected speakers: \(run.diarizationErrorWithGoldSpeakerCount?.rate.map { String(format: "%.2f", $0) } ?? "-")")
                    }
                }
                results.audio[index] = run
                save()

                // 6. Full flow: speech -> transcript -> findings, with the first verified GGUF.
                if fullFlowFixtures.contains(name), let first = verified.first {
                    let gguf = GGUFReasoning(asset: GGUFAsset(url: first.1, variant: first.0))
                    run.speakerIntervals = report.conversation.speakerIntervals.map { "\($0.speakerId) \($0.startMs)-\($0.endMs)" }
                    run.fullFlowWords = report.conversation.segments.flatMap { segment in
                        segment.words.map { "\(segment.speakerId ?? "-") [\($0.startMs ?? -1)-\($0.endMs ?? -1)] \($0.text) \(segment.qualityFlags?.first ?? "")" }
                    }
                    run.fullFlowSegments = report.conversation.segments.map {
                        "\($0.id) \($0.speakerId ?? "-") [\($0.startMs ?? -1)-\($0.endMs ?? -1)] \($0.rawText)"
                    }
                    monitor.stage = "full flow \(name)"
                    do {
                        try await gguf.load()
                        await gguf.clearPassTimings()
                        let provider = RecordingProvider(gguf)
                        let semantic = try await SemanticPipeline.run(report.conversation, provider: provider)
                        run.fullFlowPasses = await gguf.passTimings
                        run.fullFlowFindings = semantic.findings.map(describe)
                        run.fullFlowRejected = semantic.rejectedFindings
                        run.fullFlowChunks = "\(semantic.chunksProcessed) complete, \(semantic.chunksFailed) failed"
                        run.fullFlowRaw = provider.records
                        if !semantic.failures.isEmpty { run.fullFlowError = semantic.failures.joined(separator: "; ") }
                    } catch { run.fullFlowError = error.localizedDescription }
                    // Same turns as a plain transcript import: separates audio-structure problems from content.
                    do {
                        // Letters in order of appearance, the label style of Meeting.txt ("S1:" is not a speaker label to the importer).
                        var letters: [String: String] = [:]
                        let text = report.conversation.segments.map { segment -> String in
                            guard let id = segment.speakerId else { return segment.rawText }
                            let letter = letters[id] ?? String(UnicodeScalar(UInt8(65 + letters.count)))
                            letters[id] = letter
                            return "\(letter): \(segment.rawText)"
                        }.joined(separator: "\n")
                        let provider = RecordingProvider(gguf)
                        let semantic = try await SemanticPipeline.run(try Conversation.imported(Data(text.utf8), isJSON: false), provider: provider)
                        run.textFlowFindings = semantic.findings.map(describe)
                        run.textFlowRejected = semantic.rejectedFindings
                        run.textFlowRaw = provider.records
                        if !semantic.failures.isEmpty { run.textFlowError = semantic.failures.joined(separator: "; ") }
                    } catch { run.textFlowError = error.localizedDescription }
                    await gguf.unload()
                    results.audio[index] = run
                    save()
                    log.add("  full flow: \(run.fullFlowFindings?.count ?? 0) findings, \(run.fullFlowRejected ?? 0) rejected\(run.fullFlowError.map { " ERR: \($0)" } ?? "")")
                    log.add("  text flow: \(run.textFlowFindings?.count ?? 0) findings, \(run.textFlowRejected ?? 0) rejected\(run.textFlowError.map { " ERR: \($0)" } ?? "")")
                }
            } catch {
                run.seconds = seconds(start.duration(to: clock.now))
                run.error = error.localizedDescription
                results.audio[index] = run
                save()
                log.add("  FAIL: \(error.localizedDescription)")
            }
        }
        // 7. Soak (R-9): loop audio + extraction until the time is up; run unplugged for battery data.
        if let minutes = value("-SelfTestSoakMinutes").flatMap(Int.init), minutes > 0 {
            var soak = SoakRun(minutesRequested: minutes)
            soak.batteryStart = batteryLevel()
            let soakOffset = Date().timeIntervalSince(results.startedAt)
            let deadline = clock.now.advanced(by: .seconds(minutes * 60))
            let gguf = verified.first.map { GGUFReasoning(asset: GGUFAsset(url: $0.1, variant: $0.0)) }
            let texts = goldFiles.first.flatMap { try? JSONDecoder().decode([GoldCase].self, from: Data(contentsOf: $0)) }?
                .filter { $0.id != "long_input" }.map(\.text) ?? []
            log.add("Soak for \(minutes) min: \(wavs.count) WAVs per iteration\(gguf == nil ? ", no GGUF" : " + extraction")")
            do {
                try await gguf?.load()
                while clock.now < deadline, !(wavs.isEmpty && gguf == nil) {
                    let iterationStart = clock.now
                    monitor.stage = "soak \(soak.iterations + 1)"
                    for wav in wavs {
                        let report = try await AudioPipeline.run(url: wav, assets: assets, synthetic: true, clusteringThreshold: 0.6,
                                                                 expectedSpeakerCount: nil, wearerTemplate: template,
                                                                 speechProvider: .parakeet, progress: { _ in })
                        soak.audioSecondsProcessed += Double(report.conversation.durationMs ?? 0) / 1_000
                        if let gguf { _ = try await SemanticPipeline.run(report.conversation, provider: gguf) }
                    }
                    if wavs.isEmpty, let gguf {
                        for text in texts {
                            _ = try await SemanticPipeline.run(try Conversation.imported(Data(text.utf8), isJSON: false), provider: gguf)
                        }
                    }
                    soak.iterations += 1
                    soak.iterationSeconds.append(seconds(iterationStart.duration(to: clock.now)))
                    soak.batteryEnd = batteryLevel()
                    results.soak = soak
                    save()
                    log.add(String(format: "  soak %d: %.1f s, battery %@, thermal %@, %d MB available", soak.iterations,
                                   soak.iterationSeconds.last ?? 0, soak.batteryEnd.map { String(format: "%.0f%%", $0 * 100) } ?? "?",
                                   thermalName(info.thermalState), availableMB))
                }
            } catch { soak.error = error.localizedDescription }
            await gguf?.unload()
            let elapsedHours = (Date().timeIntervalSince(results.startedAt) - soakOffset) / 3_600
            if let start = soak.batteryStart, let end = soak.batteryEnd, elapsedHours > 0 {
                soak.batteryPercentPerHour = Double(start - end) * 100 / elapsedHours
                if soak.audioSecondsProcessed > 0 {
                    soak.batteryPercentPerAudioHour = Double(start - end) * 100 / (soak.audioSecondsProcessed / 3_600)
                }
            }
            for sample in monitor.samples where sample.seconds >= soakOffset {
                soak.secondsByThermalState[sample.thermalState, default: 0] += SelfTestMonitor.interval
            }
            results.soak = soak
            log.add("Soak done: \(soak.iterations) iterations\(soak.error.map { ", stopped: \($0)" } ?? "")")
        }
        results.finishedAt = Date()
        save()
        log.finish()
    }

    static func passSummary(_ timings: [GGUFReasoning.PassTiming]) -> String {
        guard !timings.isEmpty else { return "no GGUF passes" }
        let prefill = timings.reduce(0) { $0 + $1.prefillSeconds }, decode = timings.reduce(0) { $0 + $1.decodeSeconds }
        let generated = timings.reduce(0) { $0 + $1.generatedTokens }
        let prefilled = timings.reduce(0) { $0 + $1.prefixTokens + $1.tailTokens }
        return String(format: "%d passes: prefill %d tok %.1f s, decode %d tok %.1f s (%.1f tok/s), full-vocab grammar steps %d",
                      timings.count, prefilled, prefill, generated, decode, decode > 0 ? Double(generated) / decode : 0,
                      timings.reduce(0) { $0 + $1.fullVocabularyGrammarSteps })
    }

    @MainActor static func batteryLevel() -> Float? {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? nil : level
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

/// Samples thermal state, battery, memory and stage every 30 s, and records network path changes
/// (R-9, R-10). Battery monitoring is switched on for the run.
@MainActor
final class SelfTestMonitor {
    nonisolated static let interval = 30.0
    private(set) var samples: [SelfTest.Sample] = []
    var stage = "start"
    private let started = Date()
    private var task: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private let networkLog = NetworkLog()

    var network: [SelfTest.NetworkRecord] { networkLog.records }

    func start() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        URLProtocol.registerClass(URLRequestRecorder.self)
        let started = self.started, networkLog = self.networkLog
        pathMonitor.pathUpdateHandler = { path in
            let status: String
            switch path.status {
            case .satisfied: status = "satisfied"
            case .unsatisfied: status = "unsatisfied"
            case .requiresConnection: status = "requiresConnection"
            @unknown default: status = "unknown"
            }
            networkLog.append(SelfTest.NetworkRecord(seconds: Date().timeIntervalSince(started), status: status,
                                                     interfaces: path.availableInterfaces.map { "\($0.type)" }))
        }
        pathMonitor.start(queue: DispatchQueue(label: "selftest.network"))
        sample()
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.interval))
                self?.sample()
            }
        }
    }

    func stop() {
        task?.cancel()
        pathMonitor.cancel()
        URLProtocol.unregisterClass(URLRequestRecorder.self)
    }

    private func sample() {
        let info = ProcessInfo.processInfo
        let state: String
        switch UIDevice.current.batteryState {
        case .charging: state = "charging"
        case .full: state = "full"
        case .unplugged: state = "unplugged"
        default: state = "unknown"
        }
        samples.append(SelfTest.Sample(seconds: Date().timeIntervalSince(started), thermalState: SelfTest.thermalName(info.thermalState),
                                       batteryLevel: SelfTest.batteryLevel(), batteryState: state,
                                       availableMemoryMB: SelfTest.availableMB, lowPowerMode: info.isLowPowerModeEnabled,
                                       stage: stage))
    }
}

final class NetworkLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SelfTest.NetworkRecord] = []
    var records: [SelfTest.NetworkRecord] { lock.withLock { stored } }
    func append(_ record: SelfTest.NetworkRecord) { lock.withLock { stored.append(record) } }
}

/// Records the host of every request made through URLSession.shared or a default-configuration
/// session while the self-test runs, and never handles it (the request proceeds or fails as usual).
/// The app makes no requests during inference, so this list should stay empty. Sessions created with
/// a custom protocolClasses list are not covered.
final class URLRequestLog: @unchecked Sendable {
    static let shared = URLRequestLog()
    private let lock = NSLock()
    private var stored: [String] = []
    var hosts: [String] { lock.withLock { stored } }
    func add(_ host: String) { lock.withLock { if !stored.contains(host) { stored.append(host) } } }
}

final class URLRequestRecorder: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        URLRequestLog.shared.add(request.url?.host() ?? request.url?.absoluteString ?? "?")
        return false
    }
}

/// Passes chunks to a real provider and keeps each chunk's input rows and raw output (before the
/// pipeline's quote and owner validation), so rejected findings stay visible in the results.
final class RecordingProvider: ConversationReasoningProvider, @unchecked Sendable {
    private let base: any ConversationReasoningProvider
    private let lock = NSLock()
    private var stored: [String] = []
    init(_ base: any ConversationReasoningProvider) { self.base = base }
    var records: [String] { lock.withLock { stored } }
    var modelName: String { base.modelName }
    var inputBudget: Int { base.inputBudget }
    func readiness() async -> String? { await base.readiness() }
    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        let rows = (try? chunk.encoded()) ?? "?"
        do {
            let result = try await base.analyze(chunk: chunk, options: options)
            let raw = result.findings.isEmpty ? "(no findings)" : result.findings.map(SelfTest.describeRaw).joined(separator: "\n")
            lock.withLock { stored.append("ROWS \(rows)\nRAW \(raw)") }
            return result
        } catch {
            lock.withLock { stored.append("ROWS \(rows)\nERROR \(error.localizedDescription)") }
            throw error
        }
    }
}

@MainActor
final class SelfTestLog: ObservableObject {
    @Published private(set) var lines: [String] = []
    @Published private(set) var done = false
    private var file: URL?
    private let started = Date()

    func attach(_ url: URL) { file = url }

    func add(_ line: String) {
        let stamped = String(format: "%6.1fs ", Date().timeIntervalSince(started)) + line
        lines.append(stamped)
        if let file, let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data((stamped + "\n").utf8))
            try? handle.close()
        }
    }

    func finish() {
        add("SELFTEST DONE")
        done = true
    }
}

struct SelfTestView: View {
    /// True when opened from Settings rather than the `-SelfTest` launch argument.
    var dismissible = false
    @StateObject private var log = SelfTestLog()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(Array(log.lines.enumerated()), id: \.offset) { item in
                    Text(item.element).font(.caption.monospaced()).id(item.offset)
                }
                .onChange(of: log.lines.count) { _, count in proxy.scrollTo(count - 1, anchor: .bottom) }
            }
            .navigationTitle(log.done ? "Self-test done" : "Self-test running…")
            .toolbar {
                if log.done {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: SelfTest.inputDirectory.appending(path: "results.json")) {
                            Label("Share results", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if dismissible {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(log.done ? "Close" : "Stop") { dismiss() }
                    }
                }
            }
        }
        .task {
            UIApplication.shared.isIdleTimerDisabled = true
            await SelfTest.run(log: log)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
