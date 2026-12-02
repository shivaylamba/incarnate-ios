import ConversationCore
import os
import CoreHaptics
import CryptoKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct IncarnateEdgeApp: App {
    var body: some Scene {
        WindowGroup {
            // The simple demo UI is the default; the diagnostic workbench is under Settings › Developer tools.
            if SelfTest.requested { SelfTestView() } else { DemoRootView() }
        }
    }
}

private enum ModelChoice: String, CaseIterable, Identifiable {
    case apple = "Apple Foundation Models"
    case gguf = "Local GGUF"
    case ggufQwen3 = "Local GGUF · Qwen3 1.7B"
    case ggufLarge = "Local GGUF · 3B"
    case ggufQwen3Instruct4B = "Local GGUF · Qwen3 4B Instruct"
    var id: Self { self }
    /// Picker text. `rawValue` is the stored setting and must not change.
    var label: String {
        self == .ggufQwen3 ? rawValue + " (low memory fallback, lower accuracy)" : rawValue
    }
    var variant: GGUFVariant? {
        switch self {
        case .apple: nil
        case .gguf: .small
        case .ggufQwen3: .qwen3
        case .ggufLarge: .large
        case .ggufQwen3Instruct4B: .qwen3Instruct4B
        }
    }
}

private enum Tab: String { case transcript, audio, fillers, benchmarks, settings }

private enum StreamMode {
    case replay, microphone
}

private enum ImportKind {
    case transcript, gguf, audio, audioModels, wearerEnrollment, replay

    var types: [UTType] {
        switch self {
        case .transcript: [.plainText, .json]
        case .gguf: [.item]
        case .audio, .wearerEnrollment, .replay: [.wav, .mpeg4Audio]
        case .audioModels: [.folder]
        }
    }
}

private struct Export: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .commaSeparatedText]
    var data: Data

    init(_ data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct SessionExport: Codable {
    let conversation: Conversation
    let semantic: SemanticReport?
    let audio: AudioReport?
    let behavior: BehaviorReport?
    let reasoningLoadSeconds: Double?
    let platform: String
    let system: String
    let deviceModel: String
    let appBuild: String
    let networkPolicy: String
}

struct Workbench: View {
    @State private var tab: Tab = .transcript
    @State private var conversation: Conversation?
    @State private var semantic: SemanticReport?
    @State private var reasoningLoadSeconds: Double?
    @State private var audioReport: AudioReport?
    @State private var audioName = ""
    @State private var audioModelsReady = false
    @State private var speechProvider = BatchSpeechProvider.parakeet
    @State private var appleSpeechStatus: String?
    // Default for new installs: Qwen3-4B-Instruct-2507 with focused v2.1 passes, the best measured
    // configuration (docs/EVALUATION.md "Host extraction harness"). Saved preferences are kept.
    @AppStorage("reasoningProvider") private var model: ModelChoice = .ggufQwen3Instruct4B
    @State private var ggufReady: Set<GGUFVariant> = []
    @State private var clusteringThreshold = 0.6
    @State private var expectedSpeakerCount: Int?
    @State private var wearerTemplate: [Double]?
    @State private var wearerConsent = false
    @State private var fillerProfile = FillerProfile()
    @State private var fillerSpeaker: String?
    @State private var fillerConsent = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var replaySource: URL?
    @State private var replayUpdate = ReplayUpdate()
    @State private var replaySpeakers: ReplaySpeakerUpdate?
    @State private var replayStatus = "Idle"
    @State private var streamMode: StreamMode?
    @State private var streamSourceName: String?
    @State private var hapticConsent = false
    @State private var hapticCooldownSeconds = 60
    @State private var hapticDemo = HapticDemoPolicy()
    @State private var hapticStatus: String?
    @State private var selectedEvidence: String?
    @State private var operation: Task<Void, Never>?
    @State private var activity: String?
    @State private var since: Date?
    @State private var importKind = ImportKind.transcript
    @State private var importing = false
    @State private var exporting = false
    @State private var export = Export()
    @State private var exportType = UTType.json
    @State private var exportName = "incarnate-edge-session"
    @State private var notice: String?
    @State private var runningSelfTest = false
    @State private var passStatus: String?
    @State private var importName = ""

    private var modelDirectory: URL { URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory) }
    private func ggufURL(_ variant: GGUFVariant) -> URL { modelDirectory.appending(path: variant.filename) }
    private var audioAssets: AudioAssets { AudioAssets(directory: modelDirectory.appending(path: "AudioModels")) }
    // v2: templates from tiled FluidAudio 0.18.5 span embeddings. v1 templates came from zero-padded
    // windows (a different embedding distribution) and must be re-enrolled, never reused.
    private var wearerDirectory: URL { URL.applicationSupportDirectory.appending(path: "Wearer-v2", directoryHint: .isDirectory) }
    private var legacyWearerDirectory: URL { URL.applicationSupportDirectory.appending(path: "Wearer-v1", directoryHint: .isDirectory) }
    private var wearerURL: URL { wearerDirectory.appending(path: "template.json") }
    private var fillerDirectory: URL { URL.applicationSupportDirectory.appending(path: "FillerProfile-v1", directoryHint: .isDirectory) }
    private var fillerURL: URL { fillerDirectory.appending(path: "profile.json") }
    private var modelNotice: String? {
        switch model {
        case .apple: AppleReasoning.availability
        case .gguf, .ggufQwen3, .ggufLarge, .ggufQwen3Instruct4B:
            model.variant.map(ggufReady.contains) == true ? nil : "Import the selected Qwen model in Settings."
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { transcript }
                .tabItem { Label("Transcript", systemImage: "text.alignleft") }.tag(Tab.transcript)
            NavigationStack { audio }
                .tabItem { Label("Audio", systemImage: "waveform") }.tag(Tab.audio)
            NavigationStack { fillers }
                .tabItem { Label("Fillers", systemImage: "text.bubble") }.tag(Tab.fillers)
            NavigationStack { benchmarks }
                .tabItem { Label("Benchmarks", systemImage: "gauge.with.dots.needle.50percent") }.tag(Tab.benchmarks)
            NavigationStack { settings }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
        .tint(.indigo)
        .fileImporter(isPresented: $importing, allowedContentTypes: importKind.types) { result in
            switch importKind {
            case .transcript: loadTranscript(result)
            case .gguf: importModel(result)
            case .audio: loadAudio(result)
            case .audioModels: installAudioModels(result)
            case .wearerEnrollment: enrollWearer(result)
            case .replay:
                if let url = try? result.get() {
                    replaySource = url; replayUpdate = ReplayUpdate(); replayStatus = "Ready"
                    streamSourceName = nil; replaySpeakers = nil
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: exportType,
                      defaultFilename: exportName) { result in
            switch result {
            case .success: notice = "Export saved in the location you chose."
            case .failure(let error): notice = error.localizedDescription
            }
        }
        .alert("Incarnate Edge", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK") { notice = nil }
        } message: { Text(notice ?? "") }
        .task {
            // First launch: Qwen3-4B when the memory this app may use covers it with margin (the
            // iPhone 15 measured about 4,270 MB available against about 3,700 MB needed), else 1.7B.
            // A provider the user already picked is kept. `-SimulateAvailableMemoryMB N` tests the fallback.
            if UserDefaults.standard.object(forKey: "reasoningProvider") == nil {
                let simulated = UserDefaults.standard.integer(forKey: "SimulateAvailableMemoryMB")
                #if targetEnvironment(simulator)
                let measured = ProcessInfo.processInfo.physicalMemory
                #else
                let measured = UInt64(os_proc_available_memory())
                #endif
                let available = simulated > 0 ? UInt64(simulated) * 1_000_000 : measured
                let choice = ModelSizing.defaultChoice(availableBytes: available,
                                                       largeModelBytes: UInt64(GGUFVariant.qwen3Instruct4B.size),
                                                       largeName: "Qwen3-4B", fallbackName: "Qwen3-1.7B")
                model = choice.large ? .ggufQwen3Instruct4B : .ggufQwen3
                if !choice.large { notice = choice.reason }
            }
            audioModelsReady = audioAssets.asrReady && audioAssets.diarizerReady
            if FileManager.default.fileExists(atPath: fillerURL.path) {
                do { fillerProfile = try JSONDecoder().decode(FillerProfile.self, from: Data(contentsOf: fillerURL)) }
                catch { notice = "Could not load the local filler profile: \(error.localizedDescription)" }
            }
            if FileManager.default.fileExists(atPath: legacyWearerDirectory.path) {
                try? FileManager.default.removeItem(at: legacyWearerDirectory)
                notice = "The wearer template was deleted because the speaker-embedding method changed. Enroll again to use wearer matching."
            }
            if FileManager.default.fileExists(atPath: wearerURL.path) {
                do { wearerTemplate = try JSONDecoder().decode([Double].self, from: Data(contentsOf: wearerURL)) }
                catch { notice = "Could not load the local wearer template: \(error.localizedDescription)" }
            }
            for variant in GGUFVariant.allCases {
                let url = ggufURL(variant)
                if FileManager.default.fileExists(atPath: url.path),
                   await (try? Task.detached { try GGUFAsset.verify(url) }.value) == variant {
                    ggufReady.insert(variant)
                }
            }
        }
        .onChange(of: conversation?.sessionId) { _, _ in
            fillerSpeaker = nil; fillerConsent = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, streamMode != nil { operation?.cancel() }
        }
    }

    private var transcript: some View {
        ScrollViewReader { scroll in
            List {
                Section {
                    Button("Import TXT or JSON", systemImage: "doc.badge.plus") { selectImport(.transcript) }
                    Button("Load synthetic meeting", systemImage: "doc.text") {
                        if let url = Bundle.main.url(forResource: "Meeting", withExtension: "txt") {
                            loadTranscript(.success(url), sample: true)
                        }
                    }
                } header: { Text("Conversation source") }
                .disabled(operation != nil)

                Section("Local analysis") {
                    providerPicker
                    if let modelNotice {
                        Label(modelNotice, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Label(model.variant != nil || (semantic?.chunksProcessed ?? 0) > 0
                              ? "Offline-ready" : "System reports available · run to verify", systemImage: "checkmark.circle")
                            .font(.footnote).foregroundStyle(.green)
                    }
                    if activity != nil { progress }
                    Button(semantic == nil ? "Analyze transcript" : "Run analysis again", systemImage: "sparkles") {
                        analyze()
                    }
                    .disabled(conversation == nil || modelNotice != nil || operation != nil)
                    if let semantic {
                        LabeledContent("Model time", value: "\(semantic.seconds.formatted(.number.precision(.fractionLength(2)))) s")
                        LabeledContent("Chunks", value: "\(semantic.chunksProcessed) complete · \(semantic.chunksFailed) failed")
                        if semantic.rejectedFindings > 0 {
                            LabeledContent("Evidence rejected", value: "\(semantic.rejectedFindings)")
                        }
                        ForEach(semantic.failures, id: \.self) { Text($0).font(.footnote).foregroundStyle(.red) }
                    }
                }

                if let semantic {
                    if semantic.findings.isEmpty {
                        Section("Findings") {
                            Text(semantic.chunksFailed == 0 ? "No evidence-validated findings." : "No validated findings from completed chunks.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(FindingKind.allCases, id: \.self) { kind in
                        let group = semantic.findings.filter { $0.kind == kind }
                        if !group.isEmpty {
                            Section(kind.title) {
                                ForEach(group) { finding in
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(finding.description).font(.headline)
                                        Text([finding.status.rawValue.capitalized, finding.ownerSpeakerId, finding.dueText]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.subheadline).foregroundStyle(.secondary)
                                        ForEach(finding.evidence, id: \.self) { evidence in
                                            Button {
                                                selectedEvidence = evidence.segmentId
                                                withAnimation { scroll.scrollTo(evidence.segmentId, anchor: .center) }
                                            } label: {
                                                Label(evidence.quote, systemImage: "quote.opening")
                                            }
                                            .buttonStyle(.borderless)
                                        }
                                    }.padding(.vertical, 3)
                                }
                            }
                        }
                    }
                }

                if let conversation {
                    let candidates = BehaviorAnalysis.analyze(conversation).events.filter {
                        $0.type == "explicit_restart" || $0.type == "adjacent_repetition"
                    }
                    Section("Delivery candidates") {
                        if candidates.isEmpty { Text("No explicit restart or repetition candidates.") }
                        ForEach(candidates) { candidate in
                            Button {
                                selectedEvidence = candidate.evidenceSegmentIds.first
                                if let selectedEvidence { withAnimation { scroll.scrollTo(selectedEvidence, anchor: .center) } }
                            } label: {
                                LabeledContent(candidate.type == "explicit_restart" ? "Explicit restart" : "Adjacent repetition",
                                               value: candidate.unit)
                            }.buttonStyle(.plain)
                        }
                        Text("Transcript clues only; ASR can omit disfluencies. Pitch requires timed audio. Not clinical detection.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section {
                        LabeledContent("Timing", value: conversation.segments.contains { $0.startMs != nil } ? "Present" : "Unavailable")
                        LabeledContent("Speaker labels", value: "\(conversation.segments.filter { $0.speakerId != nil }.count)/\(conversation.segments.count) lines")
                        ForEach(conversation.segments) { segment in
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(segment.id) · \(segment.speakerId ?? "Unknown speaker")")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text(segment.rawText).textSelection(.enabled)
                            }
                            .listRowBackground(selectedEvidence == segment.id ? Color.indigo.opacity(0.16) : nil)
                            .id(segment.id)
                        }
                    } header: { Text(importName) }
                    Section {
                        Button("Export session JSON", systemImage: "square.and.arrow.up") { exportSession() }
                    }
                } else {
                    Section {
                        Text("Import a transcript to inspect source lines and run evidence-linked extraction.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Transcript")
    }

    private var audio: some View {
        List {
            Section("Live microphone and paced replay") {
                if streamMode == .microphone {
                    Button("Stop microphone", role: .cancel) { operation?.cancel() }
                } else {
                    Button("Start microphone", systemImage: "mic") { startStream(.microphone) }
                        .disabled(!audioModelsReady || operation != nil)
                }
                Button("Choose replay audio from Files") { selectImport(.replay) }.disabled(operation != nil)
                if let replaySource { Text(replaySource.lastPathComponent).font(.footnote) }
                if streamMode == .replay {
                    Button("Stop replay", role: .cancel) { operation?.cancel() }
                } else {
                    Button("Start replay") { startStream(.replay) }
                        .disabled(replaySource == nil || !audioModelsReady || operation != nil)
                }
                if let streamSourceName { LabeledContent("Stream input", value: streamSourceName) }
                LabeledContent("Stream status", value: replayStatus)
                if let replaySpeakers {
                    switch replaySpeakers {
                    case let .window(span, intervals, latency):
                        LabeledContent("Provisional speaker window",
                                       value: "\(timeText(Double(span.startMs) / 1_000)) – \(timeText(Double(span.endMs) / 1_000))")
                        LabeledContent("Speaker window latency", value: "\(latency) ms")
                        if intervals.isEmpty {
                            Text("No speaker intervals in this window.").foregroundStyle(.secondary)
                        } else {
                            SpeakerTracks(intervals: intervals, duration: span.length)
                        }
                    case .unavailable(let reason):
                        Text("Replay speakers unavailable: \(reason)").foregroundStyle(.secondary)
                    }
                    Text("Replay speaker labels are provisional across this session. They are not wearer identities.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if streamMode == .replay {
                    Text("Waiting for the first speaker window.").font(.footnote).foregroundStyle(.secondary)
                }
                if replayUpdate.deliveredMs > 0 {
                    LabeledContent("Source position", value: timeText(Double(replayUpdate.deliveredMs) / 1_000))
                    LabeledContent("Audio gaps", value: "\(replayUpdate.gaps.count) · \(replayUpdate.gaps.reduce(0) { $0 + $1.length }) ms")
                    if let lag = replayUpdate.lastLatencyMs { LabeledContent("Latest block latency", value: "\(lag) ms") }
                    ForEach(replayUpdate.gaps, id: \.self) { gap in
                        Text("Gap \(gap.startMs)–\(gap.endMs) ms").font(.caption.monospacedDigit())
                    }
                    if !replayUpdate.text.isEmpty { Text(replayUpdate.text).textSelection(.enabled) }
                }
                Text("Microphone recording is in-memory only. Replay uses a file at recorded cadence, not the microphone. No live speaker identity or interventions.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Haptic demo · manual only") {
                Toggle("Allow demo haptics", isOn: $hapticConsent)
                Stepper("Cooldown: \(hapticCooldownSeconds) s", value: $hapticCooldownSeconds, in: 30...120, step: 15)
                Button("Try demo pulse", systemImage: "waveform.path") { requestDemoHaptic() }
                    .disabled(!hapticConsent || operation != nil)
                LabeledContent("Demo slots used", value: "\(hapticDemo.pulses) / \(HapticDemoPolicy.maximumPulses)")
                if hapticConsent, let hapticStatus {
                    Text(hapticStatus).font(.footnote).foregroundStyle(.secondary)
                }
                Text("No microphone, replay, or wearer event triggers this demo. On unsupported hardware only the demo policy runs.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Batch audio · local-only") {
                Picker("Speech provider", selection: $speechProvider) {
                    ForEach(BatchSpeechProvider.allCases) { provider in Text(provider.rawValue).tag(provider) }
                }.disabled(operation != nil)
                if speechProvider == .apple {
                    Button("Install Apple Speech Assets (en-US)") { installAppleSpeech() }.disabled(operation != nil)
                    Text(appleSpeechStatus ?? "Apple manages the locale download. Audio is processed locally; no fallback.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Label(audioModelsReady ? "Offline-ready" : "Audio assets not installed",
                          systemImage: audioModelsReady ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.subheadline).foregroundStyle(audioModelsReady ? .green : .secondary)
                }
                Button("Import and process WAV or M4A", systemImage: "waveform.badge.plus") { selectImport(.audio) }
                    .disabled(operation != nil || (speechProvider == .parakeet && !audioModelsReady))
                // FluidAudio 0.18.5 applies this directly as the AHC Euclidean cut (pyannote parity):
                // larger values merge more and yield fewer speakers. Older builds inverted it.
                Picker("Clustering distance", selection: $clusteringThreshold) {
                    Text("0.50 · splits more").tag(0.5)
                    Text("0.60 · Community-1").tag(0.6)
                    Text("0.75 · merges more").tag(0.75)
                    Text("0.85").tag(0.85)
                }.disabled(operation != nil)
                Picker("Expected speakers", selection: $expectedSpeakerCount) {
                    Text("Automatic").tag(nil as Int?)
                    ForEach(1...6, id: \.self) { count in Text("\(count) · supplied").tag(Optional(count)) }
                }.disabled(operation != nil)
                if !audioModelsReady {
                    Button("Set up audio models", systemImage: "tray.and.arrow.down") { tab = .settings }
                }
                if activity != nil { progress }
            }
            Section("Wearer enrollment · experimental") {
                LabeledContent("Local template", value: wearerTemplate == nil ? "Not enrolled" : "Enrolled")
                Toggle("I consent to enroll my own voice", isOn: $wearerConsent).disabled(operation != nil)
                Button("Import 15–30 s of clean speech") { selectImport(.wearerEnrollment) }
                    .disabled(!wearerConsent || !audioModelsReady || operation != nil)
                Button("Delete wearer template", role: .destructive) {
                    do {
                        try FileManager.default.removeItem(at: wearerURL)
                        wearerTemplate = nil; wearerConsent = false; audioReport = nil; audioName = ""
                    } catch { notice = error.localizedDescription }
                }.disabled(wearerTemplate == nil || operation != nil)
                Text("Use only your own voice. The template stays on this device. Matches are not authentication.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let report = audioReport {
                Section("Source · \(audioName)") {
                    LabeledContent("Speech provider", value: report.speechProvider.rawValue)
                    LabeledContent("Input", value: "\(report.channelCount) ch · \(Int(report.sampleRate)) Hz")
                    LabeledContent("Model", value: report.modelRevision)
                    LabeledContent("Clustering distance", value: report.clusteringThreshold.formatted(.number.precision(.fractionLength(2))))
                    LabeledContent("Expected speakers", value: report.expectedSpeakerCount.map { "\($0) · supplied" } ?? "Automatic")
                    if report.diarizationSeconds != nil {
                        let refined = report.conversation.speakerIntervals.contains { $0.timestampProvenance == "diarization_turn_clustering" }
                        let attribution = report.expectedSpeakerCount == nil ? "Automatic · isolated turns" : "Assisted · isolated turns"
                        LabeledContent("Speaker attribution", value: refined ? attribution : "Community-1 VBx")
                    }
                    LabeledContent("Decode + inference + metrics", value: timeText(report.endToEndSeconds))
                    ForEach(report.stageErrors, id: \.self) { Text($0).foregroundStyle(.red).font(.footnote) }
                }
                Section("Anonymous speaker timeline") {
                    if report.conversation.speakerIntervals.isEmpty {
                        Text("No speaker intervals reported.").foregroundStyle(.secondary)
                    } else {
                        SpeakerTracks(intervals: report.conversation.speakerIntervals, duration: report.conversation.durationMs ?? 0)
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                        LabeledContent("Tracked intervals", value: "\(report.conversation.speakerIntervals.count)")
                        Text("Labels are anonymous and session-local. Aligned words may remain unknown where speakers overlap.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Measured behavior") {
                    ForEach(report.behavior.metrics) { metric in
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent([metric.name, metric.speakerId].compactMap { $0 }.joined(separator: " · "),
                                           value: metric.value.map { "\($0.formatted(.number.precision(.fractionLength(0...2)))) \(metric.unit)" } ?? "Unavailable")
                            if let reason = metric.unavailable { Text(reason).font(.caption).foregroundStyle(.secondary) }
                            if metric.name == "Pitch spread", let coverage = metric.coverage {
                                Text("\(coverage.formatted(.percent.precision(.fractionLength(0)))) confident voiced frames")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ForEach(report.behavior.events.filter { $0.type == "explicit_restart" || $0.type == "adjacent_repetition" }) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent(event.type == "explicit_restart" ? "Explicit restart" : "Adjacent repetition", value: event.unit)
                            if event.qualityFlags.contains("parakeet_word_timings"), let start = event.startMs, let end = event.endMs {
                                Text("Parakeet · \(timeText(Double(start) / 1_000))–\(timeText(Double(end) / 1_000))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("ASR may omit disfluencies. These are candidates, not clinical detection.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let windows = report.wearerWindows {
                    Section("Wearer matching · experimental") {
                        Text("Conservative matching: at least three seconds of single-speaker activity. Uncertain windows abstain.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let session = report.wearerSession {
                            LabeledContent("Session decision", value: Self.wearerSessionText(session))
                        }
                        if windows.isEmpty { Text("No eligible diarized speech.") }
                        ForEach(windows) { window in
                            LabeledContent("\(timeText(Double(window.startMs) / 1_000)) – \(timeText(Double(window.endMs) / 1_000))",
                                           value: window.decision.rawValue.capitalized)
                        }
                    }
                }
                Section("Aligned transcript") {
                    if report.conversation.segments.isEmpty { Text("No transcript from ASR.").foregroundStyle(.secondary) }
                    ForEach(report.conversation.segments) { segment in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(segment.speakerId ?? "Unknown") · \(segment.startMs.map { timeText(Double($0) / 1_000) } ?? "Untimed")")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(segment.rawText).textSelection(.enabled)
                        }
                    }
                    if let raw = report.rawASR {
                        DisclosureGroup("Raw ASR output") { Text(raw).textSelection(.enabled) }
                    }
                }
                Section {
                    Button("Export audio report JSON", systemImage: "square.and.arrow.up") { exportSession(audio: true) }
                    Button("Open aligned transcript in workbench", systemImage: "text.alignleft") {
                        conversation = report.conversation; semantic = nil; reasoningLoadSeconds = nil; selectedEvidence = nil
                        importName = "Aligned batch audio"; tab = .transcript
                    }.disabled(report.conversation.segments.isEmpty || operation != nil)
                }
            } else {
                Section { Text("Import a local audio file to run Parakeet and speaker diarization independently.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Audio")
        .toolbar {
            if audioReport != nil {
                Button("Export audio report", systemImage: "square.and.arrow.up") { exportSession(audio: true) }
            }
        }
    }

    private var benchmarks: some View {
        List {
            Section("Transcript extraction") {
                if let semantic {
                    LabeledContent("Provider", value: semantic.model)
                    LabeledContent("Elapsed", value: "\(semantic.seconds.formatted(.number.precision(.fractionLength(2)))) s")
                    LabeledContent("Accepted findings", value: "\(semantic.findings.count)")
                    LabeledContent("Rejected findings", value: "\(semantic.rejectedFindings)")
                    LabeledContent("Provider load", value: timeText(reasoningLoadSeconds))
                } else { Text("Not measured — run transcript analysis first.").foregroundStyle(.secondary) }
            }
            Section("Batch audio") {
                if let report = audioReport {
                    LabeledContent("Decode", value: timeText(report.decodeSeconds))
                    LabeledContent("ASR model load", value: timeText(report.asrLoadSeconds))
                    LabeledContent("ASR inference", value: timeText(report.asrSeconds))
                    LabeledContent("Diarizer model load", value: timeText(report.diarizationLoadSeconds))
                    LabeledContent("Diarization inference", value: timeText(report.diarizationSeconds))
                    LabeledContent("Metrics & alignment", value: timeText(report.metricsSeconds))
                    LabeledContent("End-to-end", value: timeText(report.endToEndSeconds))
                    if let ms = report.conversation.durationMs, ms > 0 {
                        LabeledContent("ASR real-time factor", value: report.asrSeconds.map { ($0 * 1_000 / Double(ms)).formatted(.number.precision(.fractionLength(3))) } ?? "Not measured")
                    }
                    LabeledContent("Audio asset storage", value: report.modelBytes.formatted(.byteCount(style: .file)))
                    LabeledContent("Peak process RSS", value: report.peakProcessBytes.map { $0.formatted(.byteCount(style: .memory)) } ?? "Not measured")
                    Text("RSS is process-lifetime high-water via getrusage, not a model footprint.").font(.footnote).foregroundStyle(.secondary)
                } else { Text("Not measured — import and process audio first.").foregroundStyle(.secondary) }
            }
            if semantic != nil || audioReport != nil {
                Section {
                    Button("Export benchmark CSV", systemImage: "square.and.arrow.up") { exportBenchmark() }
                }
            }
            Section("Environment") {
                LabeledContent("System", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Network policy", value: "Local inference only")
                LabeledContent("Energy", value: "Not measured")
            }
        }
        .navigationTitle("Benchmarks")
    }

    private var fillers: some View {
        let speakers = Set(conversation?.segments.compactMap(\.speakerId) ?? []).sorted()
        return List {
            Section("Add current transcript") {
                if speakers.isEmpty {
                    Text("Open a transcript with speaker labels first.").foregroundStyle(.secondary)
                } else {
                    Picker("Confirmed wearer speaker", selection: $fillerSpeaker) {
                        Text("Select speaker").tag(nil as String?)
                        ForEach(speakers, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Toggle("I confirm this is my voice", isOn: $fillerConsent)
                    Button("Add to filler history") { addFillerSession() }
                        .disabled(fillerSpeaker == nil || !fillerConsent)
                }
            }
            Section("Personal baseline") {
                LabeledContent("History", value: "\(fillerProfile.sessionCount) sessions · \(fillerProfile.wordCount) words")
                if !fillerProfile.ready { Text("Insufficient history").foregroundStyle(.secondary) }
                Stepper("Minimum sessions: \(fillerProfile.minimumSessions)", value: fillerRequirement(\.minimumSessions), in: 2...10)
                Stepper("Minimum words: \(fillerProfile.minimumWords)", value: fillerRequirement(\.minimumWords),
                        in: 100...2_000, step: 100)
                Button("Reset filler profile", role: .destructive) {
                    do {
                        if FileManager.default.fileExists(atPath: fillerURL.path) { try FileManager.default.removeItem(at: fillerURL) }
                        fillerProfile = FillerProfile(); fillerConsent = false
                    } catch { notice = error.localizedDescription }
                }
            }
            if fillerProfile.ready {
                Section("Candidates for review") {
                    Text("Repeated phrases can be topic vocabulary. Only mark a phrase when its examples show habitual filler use.")
                        .font(.footnote).foregroundStyle(.secondary)
                    let candidates = fillerProfile.candidates
                    if candidates.isEmpty { Text("No phrase meets minimum support.") }
                    ForEach(candidates) { candidate in
                        DisclosureGroup {
                            ForEach(Array(candidate.examples.enumerated()), id: \.offset) { _, example in Text(example) }
                            Picker("Review", selection: Binding(get: { candidate.review }, set: { review in
                                var updated = fillerProfile
                                updated.review(candidate.phrase, as: review)
                                saveFillerProfile(updated)
                            })) {
                                Text("Unreviewed").tag(nil as FillerProfile.Review?)
                                Text("Confirmed filler").tag(Optional(FillerProfile.Review.confirmed))
                                Text("Dismissed").tag(Optional(FillerProfile.Review.dismissed))
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(candidate.phrase)
                                Text("\(candidate.sessions) sessions · \(fillerRate(candidate.per100)) overall · \(candidate.review?.rawValue.capitalized ?? (candidate.seeded ? "Common candidate" : "Unreviewed"))")
                                Text("Latest \(fillerRate(candidate.latestPer100)) vs prior \(fillerRate(candidate.priorPer100))")
                            }.font(.subheadline)
                        }
                    }
                }
            }
        }.navigationTitle("Fillers")
    }

    private func fillerRate(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(2)))) / 100 words"
    }

    private func fillerRequirement(_ key: WritableKeyPath<FillerProfile, Int>) -> Binding<Int> {
        Binding(get: { fillerProfile[keyPath: key] }, set: { value in
            var updated = fillerProfile
            updated[keyPath: key] = value
            saveFillerProfile(updated)
        })
    }

    private func addFillerSession() {
        guard let conversation, let speaker = fillerSpeaker, fillerConsent else { return }
        let source = conversation.segments.map { "\($0.speakerId ?? ""):\($0.rawText)" }.joined(separator: "\n")
        let key = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        var updated = fillerProfile
        do {
            try updated.add(conversation, confirmedSpeaker: speaker, sourceKey: key)
            saveFillerProfile(updated)
            fillerConsent = false
        } catch { notice = error.localizedDescription }
    }

    private func saveFillerProfile(_ updated: FillerProfile) {
        do {
            var directory = fillerDirectory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            try JSONEncoder().encode(updated).write(to: fillerURL, options: [.atomic, .completeFileProtection])
            fillerProfile = updated
        } catch { notice = error.localizedDescription }
    }

    private var settings: some View {
        List {
            Section {
                providerPicker
                LabeledContent("Apple Foundation Models", value: AppleReasoning.availability ?? "System reports available")
                ForEach(GGUFVariant.allCases, id: \.self) { variant in
                    LabeledContent(variant.name, value: ggufReady.contains(variant) ? "Verified" : "Not imported")
                    if ggufReady.contains(variant) {
                        Button("Delete \(variant.name)", systemImage: "trash", role: .destructive) {
                            do {
                                try FileManager.default.removeItem(at: ggufURL(variant))
                                ggufReady.remove(variant)
                            } catch { notice = error.localizedDescription }
                        }.disabled(operation != nil)
                    }
                }
                Button("Import supported GGUF", systemImage: "square.and.arrow.down") { selectImport(.gguf) }
                    .disabled(operation != nil)
                if activity != nil { progress }
            } header: {
                Text("Reasoning models")
            } footer: {
                Text("Pinned Q4_K_M artifacts: Qwen3 4B Instruct 2507 (2.50 GB, recommended), Qwen3 1.7B (1.28 GB, low memory fallback, lower accuracy), Qwen2.5 1.5B (1.12 GB) or Qwen2.5 3B (2.10 GB, non-commercial). No automatic downloads.")
            }
            Section {
                LabeledContent("Audio assets", value: audioModelsReady ? "Verified local files" : "Not installed")
                Button("Install audio models from Files", systemImage: "tray.and.arrow.down") { selectImport(.audioModels) }
                    .disabled(operation != nil)
                if audioModelsReady {
                    Button("Delete audio models", systemImage: "trash", role: .destructive) {
                        do { try FileManager.default.removeItem(at: audioAssets.directory); audioModelsReady = false }
                        catch { notice = error.localizedDescription }
                    }.disabled(operation != nil)
                }
            } header: {
                Text("Speech & speaker models")
            } footer: {
                Text("Download the pinned Parakeet and Community-1 assets with the setup script, then select the AudioModels folder here. No conversation is sent during setup or inference.")
            }
            if SelfTest.entryVisible {
                Section {
                    Button("Run self-test", systemImage: "checklist") { runningSelfTest = true }
                        .disabled(operation != nil)
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("Runs the on-device checks and gold sets (several minutes per model; keep the phone unlocked). Results are saved to Files › On My iPhone › Incarnate Edge › SelfTest and can be shared when done.")
                }
            }
            Section("Privacy") {
                Label("Inference stays on this device", systemImage: "lock.shield")
                Text("Session results are kept in memory until you export or clear them. Imported originals are not modified.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Clear transcript session", systemImage: "trash", role: .destructive) {
                    conversation = nil; semantic = nil; reasoningLoadSeconds = nil; selectedEvidence = nil
                }.disabled(conversation == nil || operation != nil)
                Button("Clear audio session", systemImage: "trash", role: .destructive) {
                    audioReport = nil; audioName = ""
                }.disabled(audioReport == nil || operation != nil)
            }
        }
        .navigationTitle("Settings")
        .fullScreenCover(isPresented: $runningSelfTest) { SelfTestView(dismissible: true) }
    }

    private var providerPicker: some View {
        Picker("Provider", selection: $model) {
            ForEach(ModelChoice.allCases) { Text($0.label).tag($0) }
        }.disabled(operation != nil)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(activity ?? "Working")
            if let passStatus { Text(passStatus).font(.footnote) }
            if let since { Text(since, style: .timer).font(.footnote.monospacedDigit()) }
            Button("Cancel", role: .cancel) { operation?.cancel() }
        }
    }

    private func requestDemoHaptic() {
        switch hapticDemo.request(consented: hapticConsent, cooldown: .seconds(hapticCooldownSeconds), now: .now) {
        case .allowed:
            if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                hapticStatus = "Demo pulse requested."
            } else {
                hapticStatus = "Demo allowed. Haptic hardware is unavailable."
            }
        case .consentRequired:
            hapticStatus = "Enable demo haptics to continue."
        case .sessionLimit:
            hapticStatus = "Demo limit reached for this app session."
        case .coolingDown(let remaining):
            let seconds = remaining.components
            let rounded = seconds.seconds + (seconds.attoseconds > 0 ? 1 : 0)
            hapticStatus = "Cooldown active. Try again in \(rounded) s."
        }
    }

    private func selectImport(_ kind: ImportKind) {
        importKind = kind
        importing = true
    }

    private func loadTranscript(_ result: Result<URL, any Error>, sample: Bool = false) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 20_000_000 else {
                throw ConversationError.invalid("Choose a transcript smaller than 20 MB.")
            }
            conversation = try Conversation.imported(Data(contentsOf: url), isJSON: url.pathExtension.lowercased() == "json")
            if sample { conversation?.source = "synthetic_transcript" }
            importName = sample ? "Synthetic source lines" : url.lastPathComponent
            semantic = nil; reasoningLoadSeconds = nil; selectedEvidence = nil
        } catch { notice = error.localizedDescription }
    }

    private func importModel(_ result: Result<URL, any Error>) {
        guard operation == nil else { return }
        do {
            let source = try result.get()
            let modelDirectory = modelDirectory
            activity = "Verifying and copying model"; since = Date()
            operation = Task {
                defer { operation = nil; activity = nil; since = nil }
                let worker = Task.detached {
                    var directory = modelDirectory
                    let scoped = source.startAccessingSecurityScopedResource()
                    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                    let variant = try GGUFAsset.verify(source)
                    let destination = directory.appending(path: variant.filename)
                    let files = FileManager.default
                    try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                    var attributes = URLResourceValues()
                    attributes.isExcludedFromBackup = true
                    try directory.setResourceValues(attributes)
                    let available = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
                    guard (available ?? 0) >= variant.size else {
                        throw ConversationError.invalid("Not enough free storage to copy \(variant.name).")
                    }
                    if source != destination {
                        let staging = directory.appending(path: UUID().uuidString)
                        defer { try? files.removeItem(at: staging) }
                        try files.copyItem(at: source, to: staging)
                        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: staging.path)
                        try Task.checkCancellation()
                        if files.fileExists(atPath: destination.path) {
                            _ = try files.replaceItemAt(destination, withItemAt: staging)
                        } else { try files.moveItem(at: staging, to: destination) }
                    }
                    return variant
                }
                do {
                    let variant = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    ggufReady.insert(variant)
                } catch is CancellationError { notice = "Model import canceled." }
                catch { notice = error.localizedDescription }
            }
        } catch { notice = error.localizedDescription }
    }

    private func analyze() {
        guard let conversation, operation == nil else { return }
        let gguf = model.variant.map { GGUFReasoning(asset: GGUFAsset(url: ggufURL($0), variant: $0)) }
        let provider: any ConversationReasoningProvider = gguf as (any ConversationReasoningProvider)? ?? AppleReasoning()
        activity = "Preparing \(model.rawValue)"; since = Date()
        operation = Task {
            defer { operation = nil; activity = nil; since = nil; passStatus = nil }
            do {
                let clock = ContinuousClock()
                let loadStart = clock.now
                try await gguf?.load()
                reasoningLoadSeconds = gguf == nil ? nil : seconds(loadStart.duration(to: clock.now))
                // Per-pass progress ("Decisions 3/5") instead of a single spinner.
                await gguf?.observePasses { kinds, pass, of in
                    let name = kinds.count == 1 ? Self.passName(kinds[0]) : "All findings"
                    Task { @MainActor in passStatus = "\(name) \(pass)/\(of)" }
                }
                semantic = try await SemanticPipeline.run(conversation, provider: provider) { complete, total in
                    await MainActor.run { activity = "Analyzing chunks · \(complete)/\(total)" }
                }
            } catch is CancellationError { notice = "Transcript analysis canceled." }
            catch { notice = error.localizedDescription }
            await gguf?.unload()
        }
    }

    nonisolated private static func passName(_ kind: FindingKind) -> String {
        switch kind {
        case .actionItem: "Action items"
        case .commitment: "Commitments"
        case .decision: "Decisions"
        case .objective: "Objectives"
        case .openQuestion: "Open questions"
        }
    }

    private func installAudioModels(_ result: Result<URL, any Error>) {
        guard operation == nil,
              let manifest = Bundle.main.url(forResource: "AudioModels", withExtension: "sha256") else {
            notice = "The audio model manifest is unavailable."
            return
        }
        do {
            let directory = try result.get()
            let assets = audioAssets
            activity = "Verifying and installing audio models"; since = Date()
            operation = Task {
                defer { operation = nil; activity = nil; since = nil }
                let worker = Task.detached { try assets.install(from: directory, manifest: manifest) }
                do {
                    try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    audioModelsReady = assets.asrReady && assets.diarizerReady
                } catch is CancellationError { notice = "Audio model setup canceled." }
                catch { notice = error.localizedDescription }
            }
        } catch { notice = error.localizedDescription }
    }

    private func loadAudio(_ result: Result<URL, any Error>) {
        guard operation == nil else { return }
        do {
            let url = try result.get()
            let assets = audioAssets
            let threshold = clusteringThreshold
            let speakerCount = expectedSpeakerCount
            let enrollment = wearerTemplate
            let provider = speechProvider
            activity = "Decoding input audio"; since = Date()
            operation = Task {
                defer { operation = nil; activity = nil; since = nil }
                do {
                    let report = try await AudioPipeline.run(url: url, assets: assets, synthetic: false,
                                                             clusteringThreshold: threshold, expectedSpeakerCount: speakerCount,
                                                             wearerTemplate: enrollment, speechProvider: provider) { stage in
                        await MainActor.run { activity = stage }
                    }
                    audioReport = report; audioName = url.lastPathComponent
                } catch is CancellationError { notice = "Audio processing canceled." }
                catch { notice = error.localizedDescription }
            }
        } catch { notice = error.localizedDescription }
    }

    private func installAppleSpeech() {
        guard operation == nil else { return }
        activity = "Requesting Apple Speech assets"; since = Date()
        operation = Task {
            defer { operation = nil; activity = nil; since = nil }
            do { appleSpeechStatus = try await AppleSpeech.readiness(install: true) }
            catch is CancellationError { appleSpeechStatus = "Apple Speech setup canceled." }
            catch { appleSpeechStatus = error.localizedDescription }
        }
    }

    private func enrollWearer(_ result: Result<URL, any Error>) {
        guard operation == nil, wearerConsent else { return }
        do {
            let url = try result.get()
            let assets = audioAssets
            activity = "Computing local wearer template"; since = Date()
            operation = Task {
                defer { operation = nil; activity = nil; since = nil; wearerConsent = false }
                do {
                    let template = try await AudioPipeline.enrollWearer(url: url, assets: assets)
                    try Task.checkCancellation()
                    var directory = wearerDirectory
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                            attributes: [.protectionKey: FileProtectionType.complete])
                    var attributes = URLResourceValues()
                    attributes.isExcludedFromBackup = true
                    try directory.setResourceValues(attributes)
                    try JSONEncoder().encode(template).write(to: wearerURL, options: [.atomic, .completeFileProtection])
                    wearerTemplate = template; audioReport = nil; audioName = ""
                } catch is CancellationError { notice = "Wearer enrollment canceled." }
                catch { notice = error.localizedDescription }
            }
        } catch { notice = error.localizedDescription }
    }

    private func startStream(_ mode: StreamMode) {
        guard operation == nil, mode == .microphone || replaySource != nil else { return }
        let source = replaySource
        let assets = audioAssets
        let distance = clusteringThreshold
        replayUpdate = ReplayUpdate()
        replaySpeakers = nil
        replayStatus = mode == .microphone ? "Preparing microphone and local ASR" : "Loading local ASR"
        streamSourceName = mode == .microphone ? "Live microphone" : "Paced file replay"
        streamMode = mode
        operation = Task {
            defer { operation = nil; streamMode = nil }
            do {
                let started: @Sendable () async -> Void = {
                    await MainActor.run {
                        replayStatus = mode == .microphone ? "Recording microphone" : "Replaying at recorded cadence"
                    }
                }
                let update: @Sendable (ReplayUpdate) async -> Void = { result in
                    await MainActor.run { replayUpdate = result }
                }
                if mode == .microphone {
                    try await AudioPipeline.microphone(assets: assets, started: started, update: update)
                } else if let source {
                    try await AudioPipeline.replay(url: source, assets: assets, clusteringThreshold: distance,
                                                   started: started, update: update, speakers: { result in
                        await MainActor.run { replaySpeakers = result }
                    })
                }
                replayStatus = "Finished"
            } catch is CancellationError {
                replayStatus = "Stopped"
            } catch {
                replayStatus = "Failed"
                notice = error.localizedDescription
            }
        }
    }

    private static func wearerSessionText(_ decision: WearerSession.Decision) -> String { decision.summary }

    private func timeText(_ value: Double?) -> String {
        value.map { "\($0.formatted(.number.precision(.fractionLength(2...3)))) s" } ?? "Not measured"
    }

    private func exportBenchmark() {
        var rows: [(String, Double?)] = []
        if let semantic { rows += [("reasoning_load", reasoningLoadSeconds), ("semantic", semantic.seconds)] }
        if let audioReport {
            rows += [("decode", audioReport.decodeSeconds), ("asr_load", audioReport.asrLoadSeconds),
                     ("asr_inference", audioReport.asrSeconds), ("diarization_load", audioReport.diarizationLoadSeconds),
                     ("diarization_inference", audioReport.diarizationSeconds), ("metrics", audioReport.metricsSeconds),
                     ("audio_end_to_end", audioReport.endToEndSeconds)]
        }
        let lines = rows.map { stage, seconds in "\(stage),\(seconds.map { String($0) } ?? "")" }
        export = Export(Data((["stage,elapsed_seconds"] + lines).joined(separator: "\n").appending("\n").utf8))
        exportType = .commaSeparatedText; exportName = "incarnate-edge-benchmarks"; exporting = true
    }

    private func exportSession(audio: Bool = false) {
        let report = audio ? audioReport : nil
        guard let conversation = report?.conversation ?? conversation else { return }
        #if targetEnvironment(simulator)
        let platform = "iOS Simulator"
        #else
        let platform = "iOS device"
        #endif
        let value = SessionExport(conversation: conversation, semantic: audio ? nil : semantic, audio: report,
            behavior: report?.behavior ?? BehaviorAnalysis.analyze(conversation),
            reasoningLoadSeconds: audio ? nil : reasoningLoadSeconds, platform: platform,
            system: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceModel: ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "iPhone",
            appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            networkPolicy: "local_only")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            export = Export(try encoder.encode(value))
            exportType = .json; exportName = audio ? "incarnate-edge-audio" : "incarnate-edge-session"; exporting = true
        } catch { notice = error.localizedDescription }
    }
}

private struct SpeakerTracks: View {
    let intervals: [SpeakerInterval]
    let duration: Int
    private let colors: [Color] = [.indigo, .teal, .orange, .purple, .blue]

    var body: some View {
        let speakers = Dictionary(grouping: intervals, by: \.speakerId)
        let labels = speakers.keys.sorted()
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(labels.enumerated()), id: \.element) { index, speaker in
                HStack(spacing: 8) {
                    Text(speaker).font(.caption.monospaced()).frame(width: 30, alignment: .leading)
                    GeometryReader { geometry in
                        let scale = geometry.size.width / CGFloat(max(1, duration))
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            ForEach(Array((speakers[speaker] ?? []).enumerated()), id: \.offset) { _, interval in
                                Capsule().fill(colors[index % colors.count])
                                    .frame(width: max(2, CGFloat(interval.endMs - interval.startMs) * scale))
                                    .offset(x: CGFloat(interval.startMs) * scale)
                            }
                        }.clipped()
                    }.frame(height: 10)
                }
                .accessibilityLabel("\(speaker), \(speakers[speaker]?.count ?? 0) intervals")
            }
            HStack {
                Text("0 s")
                Spacer()
                Text("\((Double(duration) / 1_000).formatted(.number.precision(.fractionLength(1)))) s")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

private extension FindingKind {
    var title: String {
        switch self {
        case .actionItem: "Action items"
        case .commitment: "Commitments"
        case .decision: "Decisions"
        case .objective: "Objectives"
        case .openQuestion: "Open questions"
        }
    }
}
