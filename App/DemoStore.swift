import ConversationCore
import Foundation
import os
import SwiftUI

/// One analysed conversation, as shown in the demo UI. Everything here was produced on the device.
struct Moment: Codable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable { case recording, file, sample }

    let id: UUID
    let createdAt: Date
    var title: String
    let source: Source
    /// File name of the audio in the recordings folder, if the moment came from audio.
    let audioFile: String?
    let conversation: Conversation
    let findings: [Finding]
    let behavior: BehaviorReport?
    var speakerNames: [String: String]
    var completed: Set<String>
    let model: String?
    let processingSeconds: Double
    let notes: [String]

    var durationMs: Int? { conversation.durationMs ?? conversation.segments.compactMap(\.endMs).max() }
    var speakers: [String] {
        var seen: [String] = []
        for id in conversation.segments.compactMap(\.speakerId) + conversation.speakerIntervals.map(\.speakerId)
            where !seen.contains(id) { seen.append(id) }
        return seen
    }

    func name(_ speaker: String?) -> String {
        guard let speaker else { return "Someone" }
        if let custom = speakerNames[speaker], !custom.isEmpty { return custom }
        // Imported transcripts already carry names ("Maya: ..."); diarized audio carries S1, S2...
        if let index = speakers.firstIndex(of: speaker), speaker.count <= 3 { return "Person \(index + 1)" }
        return speaker
    }

    /// Items still outstanding at the end of the conversation (open, or open under a condition).
    func findings(_ kinds: Set<FindingKind>) -> [Finding] { findings.filter { kinds.contains($0.kind) && $0.status.isSurfaced } }
    /// Items done, answered or replaced during the conversation itself.
    var closedFindings: [Finding] { findings.filter { !$0.status.isSurfaced } }

    static func title(for findings: [Finding], conversation: Conversation) -> String {
        for kind in [FindingKind.decision, .objective, .actionItem, .commitment, .openQuestion] {
            if let first = findings.first(where: { $0.kind == kind }) { return shorten(first.description) }
        }
        if let text = conversation.segments.first?.rawText, !text.isEmpty { return shorten(text) }
        return "Conversation"
    }

    private static func shorten(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard trimmed.count > 48 else { return trimmed.prefix(1).uppercased() + trimmed.dropFirst() }
        let cut = trimmed.prefix(48)
        let words = cut.split(separator: " ").dropLast()
        return (words.isEmpty ? String(cut) : words.joined(separator: " ")) + "…"
    }

    /// Plain-text summary for sharing.
    var summary: String {
        var lines = ["\(title)", createdAt.formatted(date: .abbreviated, time: .shortened)]
        func section(_ heading: String, _ kinds: Set<FindingKind>) {
            let items = findings(kinds)
            guard !items.isEmpty else { return }
            lines.append("")
            lines.append(heading)
            for item in items {
                var line = "• \(item.description)"
                if item.ownerSpeakerId != nil { line += " — \(name(item.ownerSpeakerId))" }
                if let due = item.dueText { line += " (\(due))" }
                if item.status == .uncertain { line += " [conditional]" }
                lines.append(line)
            }
        }
        section("Decisions", [.decision])
        section("Follow-ups", [.actionItem, .commitment])
        section("Open questions", [.openQuestion])
        section("Goals", [.objective])
        lines.append("")
        lines.append("Analysed on iPhone with Incarnate. Nothing left the device.")
        return lines.joined(separator: "\n")
    }
}

/// State and on-device processing for the demo UI. Wraps the same pipelines as the diagnostic
/// workbench: Parakeet + Community-1 diarization (`AudioPipeline.run`), then GGUF extraction
/// (`SemanticPipeline.run`) and delivery metrics (`BehaviorAnalysis`).
@MainActor
final class DemoStore: ObservableObject {
    enum Setup: Equatable {
        case checking
        case preparing(String)
        case ready
        case missing(language: Bool, speech: Bool)
    }

    struct Processing: Equatable {
        var step: Int            // 0 listen, 1 transcribe, 2 speakers, 3 insights
        var detail: String?
        let started: Date
        let hasAudio: Bool
    }

    enum ModelPreference: String, CaseIterable, Identifiable {
        case automatic, large, small
        var id: Self { self }
        var label: String {
            switch self {
            case .automatic: "Automatic"
            case .large: "Qwen3 4B (best)"
            case .small: "Qwen3 1.7B (low memory, less accurate)"
            }
        }
    }

    @Published private(set) var setup: Setup = .checking
    @Published private(set) var moments: [Moment] = []
    @Published private(set) var processing: Processing?
    @Published private(set) var installed: Set<GGUFVariant> = []
    @Published var message: String?
    @Published var openMoment: Moment.ID?
    @Published var preference: ModelPreference {
        didSet { UserDefaults.standard.set(preference.rawValue, forKey: "demoModelPreference") }
    }

    private var work: Task<Void, Never>?

    nonisolated static let supported: [GGUFVariant] = [.qwen3Instruct4B, .qwen3]
    nonisolated static var modelDirectory: URL { URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory) }
    nonisolated static var audioAssets: AudioAssets { AudioAssets(directory: modelDirectory.appending(path: "AudioModels")) }
    nonisolated static var momentsDirectory: URL { URL.applicationSupportDirectory.appending(path: "Moments", directoryHint: .isDirectory) }
    nonisolated static var recordingsDirectory: URL { URL.applicationSupportDirectory.appending(path: "Recordings", directoryHint: .isDirectory) }

    init() {
        preference = ModelPreference(rawValue: UserDefaults.standard.string(forKey: "demoModelPreference") ?? "") ?? .automatic
    }

    var speechReady: Bool { Self.audioAssets.asrReady && Self.audioAssets.diarizerReady }
    var languageReady: Bool { !installed.isEmpty }

    // MARK: Setup

    func start() async {
        loadMoments()
        await prepareModels()
    }

    /// Installs models that `scripts/build-iphone.sh` copied into Documents (moving the GGUF, verifying
    /// checksums), so a tester never has to use the Files importer.
    func prepareModels() async {
        setup = .checking
        let report: (installed: Set<GGUFVariant>, problems: [String]) = await Task.detached(priority: .userInitiated) {
            await Self.installFromDocuments { status in await MainActor.run { self.setup = .preparing(status) } }
        }.value
        installed = report.installed
        if let problem = report.problems.first { message = problem }
        setup = languageReady ? .ready : .missing(language: true, speech: !speechReady)
    }

    nonisolated private static func installFromDocuments(status: @Sendable (String) async -> Void) async -> (Set<GGUFVariant>, [String]) {
        let files = FileManager.default
        let documents = URL.documentsDirectory
        var problems: [String] = []
        try? files.createDirectory(at: modelDirectory, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var directory = modelDirectory
        try? directory.setResourceValues(excluded)

        var ready = Set<GGUFVariant>()
        for variant in supported {
            let destination = modelDirectory.appending(path: variant.filename)
            let source = documents.appending(path: variant.filename)
            if !files.fileExists(atPath: destination.path), files.fileExists(atPath: source.path) {
                await status("Checking the \(variant == .qwen3Instruct4B ? "main" : "backup") language model")
                do {
                    guard try GGUFAsset.verify(source) == variant else { throw ConversationError.invalid("Unexpected model file.") }
                    try files.moveItem(at: source, to: destination)   // same container: no second 2.5 GB copy
                } catch { problems.append("\(variant.name) could not be installed: \(error.localizedDescription)") }
            }
            // Files in the private models folder were verified when they were installed; a size check is enough here.
            if let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == variant.size {
                ready.insert(variant)
            }
        }

        let assets = audioAssets
        let source = documents.appending(path: "AudioModels", directoryHint: .isDirectory)
        if !(assets.asrReady && assets.diarizerReady), files.fileExists(atPath: source.path),
           let manifest = Bundle.main.url(forResource: "AudioModels", withExtension: "sha256") {
            await status("Installing the speech models")
            do {
                try assets.install(from: source, manifest: manifest)
                try? files.removeItem(at: source)   // installed copy is checksum-verified; free the space
            } catch { problems.append("Speech models could not be installed: \(error.localizedDescription)") }
        }
        return (ready, problems)
    }

    func importLanguageModel(_ url: URL) {
        setup = .preparing("Checking the language model")
        Task {
            do {
                let variant = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let variant = try GGUFAsset.verify(url)
                    guard Self.supported.contains(variant) else {
                        throw ConversationError.invalid("Use the Qwen3 4B Instruct or Qwen3 1.7B file from the build script.")
                    }
                    let destination = Self.modelDirectory.appending(path: variant.filename)
                    try FileManager.default.createDirectory(at: Self.modelDirectory, withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                    try FileManager.default.copyItem(at: url, to: destination)
                    return variant
                }.value
                installed.insert(variant)
            } catch { message = error.localizedDescription }
            setup = languageReady ? .ready : .missing(language: true, speech: !speechReady)
        }
    }

    func importSpeechModels(_ url: URL) {
        guard let manifest = Bundle.main.url(forResource: "AudioModels", withExtension: "sha256") else { return }
        setup = .preparing("Installing the speech models")
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try Self.audioAssets.install(from: url, manifest: manifest) }.value
            } catch { message = error.localizedDescription }
            setup = languageReady ? .ready : .missing(language: true, speech: !speechReady)
        }
    }

    /// The model to use: the user's choice if installed, else Qwen3-4B when memory allows, else 1.7B.
    var chosenVariant: GGUFVariant? {
        switch preference {
        case .large where installed.contains(.qwen3Instruct4B): return .qwen3Instruct4B
        case .small where installed.contains(.qwen3): return .qwen3
        default:
            guard installed.contains(.qwen3Instruct4B) else { return installed.contains(.qwen3) ? .qwen3 : nil }
            guard installed.contains(.qwen3) else { return .qwen3Instruct4B }
            #if targetEnvironment(simulator)
            return .qwen3Instruct4B
            #else
            let fits = ModelSizing.defaultChoice(availableBytes: UInt64(os_proc_available_memory()),
                                                 largeModelBytes: UInt64(GGUFVariant.qwen3Instruct4B.size),
                                                 largeName: "", fallbackName: "").large
            return fits ? .qwen3Instruct4B : .qwen3
            #endif
        }
    }

    // MARK: Processing

    var isBusy: Bool { processing != nil }

    func analyzeAudio(at url: URL, source: Moment.Source, expectedSpeakers: Int?) {
        guard processing == nil else { return }
        guard speechReady else {
            message = "The speech models aren't installed yet, so audio can't be analysed. See Settings."
            return
        }
        processing = Processing(step: 0, detail: nil, started: Date(), hasAudio: true)
        work = Task { await runAudio(url: url, source: source, expectedSpeakers: expectedSpeakers) }
    }

    func analyzeSample() {
        guard processing == nil, let url = Bundle.main.url(forResource: "Meeting", withExtension: "txt"),
              let data = try? Data(contentsOf: url) else { return }
        processing = Processing(step: 3, detail: nil, started: Date(), hasAudio: false)
        work = Task {
            do {
                let conversation = try Conversation.imported(data, isJSON: false)
                await finish(conversation: conversation, behavior: BehaviorAnalysis.analyze(conversation),
                             source: .sample, audioFile: nil, notes: [])
            } catch { fail(error) }
        }
    }

    func cancel() {
        work?.cancel()
    }

    /// Copies a picked audio file into the private recordings folder, then analyses it.
    func importAudio(_ url: URL, expectedSpeakers: Int?) {
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try Self.makeRecordingsDirectory()
            let destination = Self.recordingsDirectory.appending(path: "\(UUID().uuidString).\(url.pathExtension.isEmpty ? "m4a" : url.pathExtension)")
            try FileManager.default.copyItem(at: url, to: destination)
            analyzeAudio(at: destination, source: .file, expectedSpeakers: expectedSpeakers)
        } catch { message = "Could not open that file: \(error.localizedDescription)" }
    }

    nonisolated static func makeRecordingsDirectory() throws {
        try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var directory = recordingsDirectory
        try? directory.setResourceValues(excluded)
    }

    /// Runs the whole analysis again on a saved conversation: from its audio when it has some, else from
    /// its transcript. The conversation keeps its place, title and speaker names.
    func reanalyze(_ moment: Moment) {
        guard processing == nil else { return }
        if let url = audioURL(for: moment) {
            guard speechReady else {
                message = "The speech models aren't installed yet, so audio can't be analysed. See Settings."
                return
            }
            processing = Processing(step: 0, detail: nil, started: Date(), hasAudio: true)
            work = Task { await runAudio(url: url, source: moment.source, expectedSpeakers: nil, replacing: moment) }
        } else {
            processing = Processing(step: 3, detail: nil, started: Date(), hasAudio: false)
            work = Task {
                await finish(conversation: moment.conversation, behavior: moment.behavior, source: moment.source,
                             audioFile: moment.audioFile, notes: [], replacing: moment)
            }
        }
    }

    private func runAudio(url: URL, source: Moment.Source, expectedSpeakers: Int?, replacing: Moment? = nil) async {
        do {
            let report = try await AudioPipeline.run(url: url, assets: Self.audioAssets, synthetic: false,
                                                     clusteringThreshold: 0.6, expectedSpeakerCount: expectedSpeakers,
                                                     wearerTemplate: nil, speechProvider: .parakeet) { stage in
                await MainActor.run {
                    let lower = stage.lowercased()
                    let step = lower.contains("speaker") ? 2 : (lower.contains("transcrib") || lower.contains("parakeet") ? 1 : 0)
                    if let current = self.processing, step >= current.step { self.processing?.step = step }
                }
            }
            try Task.checkCancellation()
            guard !report.conversation.segments.isEmpty else {
                throw ConversationError.invalid("No speech was recognised. Try again closer to the speakers.")
            }
            let quiet = (report.recoveredSpeakers ?? []).isEmpty ? []
                : ["Found \(report.recoveredSpeakers!.count) quiet speaker(s) who spoke only briefly; check the speaker labels."]
            await finish(conversation: report.conversation, behavior: report.behavior, source: source,
                         audioFile: url.lastPathComponent, notes: report.stageErrors + quiet, replacing: replacing)
        } catch is CancellationError {
            processing = nil
            // A cancelled first analysis leaves nothing behind; a cancelled re-analysis keeps the recording.
            if replacing == nil { try? FileManager.default.removeItem(at: url) }
        } catch { fail(error) }
    }

    private func finish(conversation: Conversation, behavior: BehaviorReport?, source: Moment.Source,
                        audioFile: String?, notes: [String], replacing: Moment? = nil) async {
        processing?.step = 3
        guard let variant = chosenVariant else {
            fail(ConversationError.unavailable("No language model is installed. Open Settings to add one."))
            return
        }
        let gguf = GGUFReasoning(asset: GGUFAsset(url: Self.modelDirectory.appending(path: variant.filename), variant: variant))
        await gguf.observePasses { kinds, pass, of in
            let name = kinds.count == 1 ? Self.passName(kinds[0]) : "Key points"
            Task { @MainActor in self.processing?.detail = "\(name) · \(pass) of \(of)" }
        }
        do {
            try await gguf.load()
            let semantic = try await SemanticPipeline.run(conversation, provider: gguf)
            await gguf.unload()
            let started = processing?.started ?? Date()
            let moment = Moment(id: replacing?.id ?? UUID(), createdAt: replacing?.createdAt ?? Date(),
                                title: replacing?.title ?? Moment.title(for: semantic.findings, conversation: conversation),
                                source: source, audioFile: audioFile, conversation: conversation, findings: semantic.findings,
                                behavior: behavior, speakerNames: replacing?.speakerNames ?? [:], completed: [], model: variant.name,
                                processingSeconds: Date().timeIntervalSince(started),
                                notes: notes + semantic.failures)
            if let index = moments.firstIndex(where: { $0.id == moment.id }) {
                moments[index] = moment
            } else {
                moments.insert(moment, at: 0)
                openMoment = moment.id
            }
            save(moment)
            processing = nil
        } catch is CancellationError {
            await gguf.unload()
            processing = nil
        } catch {
            await gguf.unload()
            fail(error)
        }
    }

    nonisolated static func passName(_ kind: FindingKind) -> String {
        switch kind {
        case .actionItem: "Action items"
        case .commitment: "Promises"
        case .decision: "Decisions"
        case .objective: "Goals"
        case .openQuestion: "Open questions"
        }
    }

    private func fail(_ error: Error) {
        processing = nil
        message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Moments

    var followUps: [(moment: Moment, finding: Finding)] {
        moments.flatMap { moment in
            moment.findings(Set([.actionItem, .commitment])).map { (moment, $0) }
        }
    }

    func toggle(_ finding: Finding, in moment: Moment) {
        update(moment.id) { value in
            if value.completed.contains(finding.id) { value.completed.remove(finding.id) } else { value.completed.insert(finding.id) }
        }
    }

    func rename(_ speaker: String, to name: String, in moment: Moment) {
        update(moment.id) { $0.speakerNames[speaker] = name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func retitle(_ moment: Moment, _ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(moment.id) { $0.title = trimmed }
    }

    func delete(_ moment: Moment) {
        moments.removeAll { $0.id == moment.id }
        try? FileManager.default.removeItem(at: Self.momentsDirectory.appending(path: "\(moment.id.uuidString).json"))
        if let audio = moment.audioFile { try? FileManager.default.removeItem(at: Self.recordingsDirectory.appending(path: audio)) }
    }

    func deleteAll() {
        for moment in moments { delete(moment) }
    }

    func audioURL(for moment: Moment) -> URL? {
        guard let file = moment.audioFile else { return nil }
        let url = Self.recordingsDirectory.appending(path: file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func update(_ id: Moment.ID, _ change: (inout Moment) -> Void) {
        guard let index = moments.firstIndex(where: { $0.id == id }) else { return }
        change(&moments[index])
        save(moments[index])
    }

    private func loadMoments() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: Self.momentsDirectory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        moments = urls.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Moment.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func save(_ moment: Moment) {
        do {
            try FileManager.default.createDirectory(at: Self.momentsDirectory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(moment).write(to: Self.momentsDirectory.appending(path: "\(moment.id.uuidString).json"),
                                             options: [.atomic, .completeFileProtection])
        } catch { message = "Could not save this conversation: \(error.localizedDescription)" }
    }
}
