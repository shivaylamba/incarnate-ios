import ConversationCore
import Foundation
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
/// - Audio models: the installed copy, else Documents/AudioModels (installed through the normal checked path).
/// - Transcript gold: Documents/SelfTest/*Gold.json, else the bundled TranscriptGold.json.
/// - Audio: Documents/SelfTest/<name>.wav with <name>.gold.json from scripts/make-audio-fixtures.py.
enum SelfTest {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-SelfTest") }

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
        var error: String?
    }
    struct Results: Encodable {
        let startedAt: Date
        var finishedAt: Date?
        let device: Device
        var steps: [Step] = []
        var extraction: [ExtractionRun] = []
        var audio: [AudioRun] = []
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
            appBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        func save() { if let data = try? encoder.encode(results) { try? data.write(to: resultsURL) } }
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
            return Bundle.main.url(forResource: "TranscriptGold", withExtension: "json").map { [$0] } ?? []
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
                    do {
                        let conversation = try Conversation.imported(Data(c.text.utf8), isJSON: c.id == "malformed_json")
                        let report = try await SemanticPipeline.run(conversation, provider: provider)
                        found = report.findings; rejected = report.rejectedFindings; failed = report.chunksFailed; failures = report.failures
                    } catch { failures = ["import/run: \(error.localizedDescription)"] }
                    let s = score(c, found)
                    let result = CaseResult(id: c.id, tp: s.tp, fp: s.fp, fn: s.fn, ownerCorrect: s.owner, dueCorrect: s.due,
                                            statusCorrect: s.status, rejected: rejected, chunksFailed: failed,
                                            seconds: seconds(start.duration(to: clock.now)),
                                            predictions: found.map(describe), missed: s.missed, failures: failures)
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
            log.add("Audio \(name) (\(availableMB) MB available)")
            let start = clock.now
            do {
                let report = try await AudioPipeline.run(url: wav, assets: assets, synthetic: true, clusteringThreshold: 0.6,
                                                         expectedSpeakerCount: nil, wearerTemplate: template,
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
                run.stageErrors = report.stageErrors
                run.asrLoadSeconds = report.asrLoadSeconds; run.asrSeconds = report.asrSeconds
                run.diarizationLoadSeconds = report.diarizationLoadSeconds; run.diarizationSeconds = report.diarizationSeconds
                run.peakProcessMB = report.peakProcessBytes.map { Int($0 / 1_000_000) }
                results.audio[index] = run
                save()
                log.add(String(format: "  WER=%@ DER=%@ speakers %d/%d %.1fs%@",
                               run.wordError?.rate.map { String(format: "%.2f", $0) } ?? "-",
                               run.diarizationError?.rate.map { String(format: "%.2f", $0) } ?? "-",
                               run.predictedSpeakers ?? 0, run.goldSpeakers ?? 0, run.seconds ?? 0,
                               report.stageErrors.isEmpty ? "" : " ERR: \(report.stageErrors.joined(separator: "; "))"))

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
                    do {
                        try await gguf.load()
                        let provider = RecordingProvider(gguf)
                        let semantic = try await SemanticPipeline.run(report.conversation, provider: provider)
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
        results.finishedAt = Date()
        save()
        log.finish()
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
    @StateObject private var log = SelfTestLog()

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(Array(log.lines.enumerated()), id: \.offset) { item in
                    Text(item.element).font(.caption.monospaced()).id(item.offset)
                }
                .onChange(of: log.lines.count) { _, count in proxy.scrollTo(count - 1, anchor: .bottom) }
            }
            .navigationTitle(log.done ? "Self-test done" : "Self-test running…")
        }
        .task {
            UIApplication.shared.isIdleTimerDisabled = true
            await SelfTest.run(log: log)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
