import ConversationCore
import CryptoKit
import Foundation
import os
import FoundationModels
import LlamaRuntime

@Generable private struct AppleFindings {
    var findings: [AppleFinding]
}

@Generable private struct AppleFinding {
    var kind: AppleKind
    var description: String
    var ownerSpeakerId: String?
    var dueText: String?
    var status: AppleStatus
    var evidence: [AppleEvidence]
}

@Generable private enum AppleKind: String {
    case actionItem = "action_item", commitment, decision, objective, openQuestion = "open_question"
}

@Generable private enum AppleStatus: String { case open, resolved, superseded, uncertain }

@Generable private struct AppleEvidence {
    var segmentId: String
    var quote: String
}

struct AppleReasoning: ConversationReasoningProvider {
    let modelName = "Apple Foundation Models · system model"
    let inputBudget = 1_700

    static var availability: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "Device not eligible for Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): "Apple Intelligence is disabled."
        case .unavailable(.modelNotReady): "Apple system model is not ready."
        @unknown default: "Apple system model is unavailable."
        }
    }

    func readiness() async -> String? { Self.availability }

    /// What the system reports, read fresh on every call, with the usual cause of each state. Shown in
    /// Settings so "not ready" on an eligible iPhone can be diagnosed without Xcode.
    static func diagnostics() -> [(label: String, value: String)] {
        let model = SystemLanguageModel.default
        var rows: [(String, String)] = []
        rows.append(("Availability", String(describing: model.availability)))
        rows.append(("isAvailable", model.isAvailable ? "true" : "false"))
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        rows.append(("Device", machine))
        rows.append(("iOS", ProcessInfo.processInfo.operatingSystemVersionString))
        let language = Locale.current.language
        rows.append(("App language", Locale.preferredLanguages.first ?? language.maximalIdentifier))
        let supported = model.supportedLanguages
        let matches = supported.contains { $0.languageCode == language.languageCode }
        rows.append(("Model supports this language", supported.isEmpty ? "Unknown (list empty)" : (matches ? "Yes" : "No")))
        rows.append(("Free storage", freeStorage()))
        rows.append(("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off"))
        rows.append(("What to do", guidance(model.availability)))
        return rows
    }

    static func guidance(_ availability: SystemLanguageModel.Availability) -> String {
        switch availability {
        case .available:
            return "Ready."
        case .unavailable(.deviceNotEligible):
            return "This iPhone cannot run Apple Intelligence. Use Qwen3 (local) instead."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Settings > Apple Intelligence & Siri > Apple Intelligence."
        case .unavailable(.modelNotReady):
            return "Eligible and enabled, but the model is still downloading or being prepared. Keep the iPhone on Wi-Fi and power with 7 GB+ free, make the iPhone and Siri languages the same supported language, then reopen this screen. Settings > Apple Intelligence & Siri shows the download status."
        @unknown default:
            return "Unknown state reported by iOS; use Qwen3 (local) meanwhile."
        }
    }

    private static func freeStorage() -> String {
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values?.volumeAvailableCapacityForImportantUsage else { return "Unknown" }
        return "\(bytes / 1_000_000_000) GB"
    }

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        let model = SystemLanguageModel.default
        let instructions = Instructions(SemanticPrompt.instructions)
        let prompt = try chunk.encoded()
        if #available(iOS 26.4, *),
           let count = try? await model.tokenCount(for: Prompt(prompt)),
           let instructionCount = try? await model.tokenCount(for: instructions),
           let schemaCount = try? await model.tokenCount(for: AppleFindings.generationSchema) {
            guard count + instructionCount + schemaCount + options.maximumOutputTokens + 64 <= model.contextSize else {
                throw ConversationError.invalid("Chunk exceeds the system model context window.")
            }
        }
        let session = LanguageModelSession(model: model, instructions: instructions)
        let result: LanguageModelSession.Response<AppleFindings>
        do {
            result = try await session.respond(to: prompt, generating: AppleFindings.self,
                options: GenerationOptions(temperature: 0, maximumResponseTokens: options.maximumOutputTokens))
        } catch LanguageModelSession.GenerationError.assetsUnavailable {
            throw ConversationError.unavailable("The Apple system model assets are unavailable on this device.")
        } catch LanguageModelSession.GenerationError.refusal {
            throw ConversationError.invalid("The Apple system model refused this chunk.")
        }
        return ChunkFindings(findings: result.content.findings.compactMap { answer in
            guard let kind = FindingKind(rawValue: answer.kind.rawValue),
                  let status = FindingStatus(rawValue: answer.status.rawValue) else { return nil }
            return Finding(kind: kind, description: answer.description, ownerSpeakerId: answer.ownerSpeakerId,
                           dueText: answer.dueText, status: status,
                           evidence: answer.evidence.map { Evidence(segmentId: $0.segmentId, quote: $0.quote) })
        })
    }
}

enum GGUFVariant: CaseIterable, Sendable {
    case small, qwen3, large, qwen3Instruct4B

    var name: String {
        switch self {
        case .small: "Qwen2.5-1.5B-Instruct"
        case .qwen3: "Qwen3-1.7B"
        case .large: "Qwen2.5-3B-Instruct"
        case .qwen3Instruct4B: "Qwen3-4B-Instruct-2507"
        }
    }
    /// Qwen3 hybrid-thinking models need an empty think block; the 2507 Instruct model has no thinking mode.
    var thinkPrefill: Bool { self == .qwen3 }
    var filename: String { "\(name.lowercased())-q4_k_m.gguf" }
    var hash: String {
        switch self {
        case .small: "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e"
        case .qwen3: "72c5c3cb38fa32d5256e2fe30d03e7a64c6c79e668ad84057e3bd66e250b24fb"
        case .large: "626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d"
        // bartowski/Qwen_Qwen3-4B-Instruct-2507-GGUF@ae44f08, Q4_K_M, Apache-2.0 upstream weights.
        case .qwen3Instruct4B: "2fde00ce69dd4899c70d020845e2638353015bba0fdf161b3eb965f2bca4464e"
        }
    }
    var size: Int {
        switch self {
        case .small: 1_117_320_736
        case .qwen3: 1_282_439_584
        case .large: 2_104_932_768
        case .qwen3Instruct4B: 2_497_280_736
        }
    }
}

struct GGUFAsset: Sendable {
    let url: URL
    let variant: GGUFVariant

    static func verify(_ url: URL) throws -> GGUFVariant {
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attrs.isRegularFile == true, let variant = GGUFVariant.allCases.first(where: { $0.size == attrs.fileSize }) else {
            throw ConversationError.invalid("Choose a pinned Qwen Q4_K_M GGUF (Qwen2.5 1.5B, Qwen3 1.7B, Qwen2.5 3B or Qwen3 4B Instruct 2507).")
        }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        guard try reader.read(upToCount: 4) == Data("GGUF".utf8) else {
            throw ConversationError.invalid("The selected file is not a GGUF model.")
        }
        try reader.seek(toOffset: 0)
        var digest = SHA256()
        while let data = try reader.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == variant.hash else {
            throw ConversationError.invalid("Model checksum differs from the supported Qwen artifact.")
        }
        return variant
    }
}

actor GGUFReasoning: ConversationReasoningProvider {
    nonisolated let modelName: String
    nonisolated let inputBudget = 1_700
    private let asset: GGUFAsset
    private var model: OpaquePointer?

    init(asset: GGUFAsset) {
        self.asset = asset
        #if targetEnvironment(simulator)
        modelName = "\(asset.variant.name) · Q4_K_M · llama.cpp b8500 CPU"
        #else
        modelName = "\(asset.variant.name) · Q4_K_M · llama.cpp b8500 Metal"
        #endif
    }

    func readiness() async -> String? {
        FileManager.default.fileExists(atPath: asset.url.path) ? nil : "Import the verified local GGUF in Settings."
    }

    func load() throws {
        try Task.checkCancellation()
        guard model == nil else { return }
        #if !targetEnvironment(simulator)
        // Refuse to load rather than be killed by jetsam: weights plus a 4k KV cache and headroom.
        let needed = ModelSizing.neededBytes(modelBytes: UInt64(asset.variant.size))
        let available = UInt64(os_proc_available_memory())
        guard available >= needed else {
            throw ConversationError.unavailable("Not enough free memory for \(asset.variant.name) (\(available / 1_000_000) MB available, about \(needed / 1_000_000) MB needed). Close other apps or choose a smaller model.")
        }
        #endif
        llama_backend_init()
        var parameters = llama_model_default_params()
        // Offload all layers to Metal on device (the iphoneos slice is built with GGML_METAL=ON);
        // the simulator slice is CPU-only.
        #if targetEnvironment(simulator)
        parameters.n_gpu_layers = 0
        #else
        parameters.n_gpu_layers = 99
        #endif
        model = asset.url.path.withCString { llama_model_load_from_file($0, parameters) }
        guard model != nil else { throw ConversationError.unavailable("llama.cpp could not load the GGUF.") }
    }

    func unload() {
        if let model { llama_model_free(model) }
        model = nil
    }

    /// One extraction pass: the prompt is `prefix + tail`. Consecutive passes with the same prefix
    /// decode it once and rewind the KV cache to it, so only each pass's tail is prefilled.
    private struct Pass {
        let prefix: String
        let tail: String
        let kinds: [FindingKind]
        let general: Bool
    }

    private func chat(_ messages: (system: String, user: String), splitAt marker: String?) -> (prefix: String, tail: String) {
        let prefill = asset.variant.thinkPrefill ? "<think>\n\n</think>\n\n" : ""
        let full = "<|im_start|>system\n\(messages.system)<|im_end|>\n<|im_start|>user\n\(messages.user)<|im_end|>\n<|im_start|>assistant\n\(prefill)"
        guard let marker, let range = full.range(of: marker) else { return ("", full) }
        return (String(full[..<range.lowerBound]), String(full[range.lowerBound...]))
    }

    private func passes(for chunk: TranscriptChunk) throws -> [Pass] {
        switch asset.variant {
        case .small:
            let m = chat(try SemanticPrompt.qwenBaselineMessages(for: chunk), splitAt: nil)
            return [Pass(prefix: m.prefix, tail: m.tail, kinds: FindingKind.allCases, general: true)]
        case .qwen3:
            let general = chat(try SemanticPrompt.qwenBaselineMessages(for: chunk), splitAt: nil)
            let commitment = chat(try SemanticPrompt.qwen3Messages(for: chunk), splitAt: nil)
            return [Pass(prefix: general.prefix, tail: general.tail, kinds: FindingKind.allCases, general: true),
                    Pass(prefix: commitment.prefix, tail: commitment.tail, kinds: FindingKind.allCases, general: false)]
        case .large:
            return try FindingKind.allCases.map { kind in
                let m = chat(try SemanticPrompt.qwenMessages(for: chunk, kind: kind), splitAt: nil)
                return Pass(prefix: m.prefix, tail: m.tail, kinds: [kind], general: false)
            }
        case .qwen3Instruct4B:
            // Focused v2 passes share system prompt and transcript; only the task differs.
            return try FindingKind.allCases.map { kind in
                let m = chat(try SemanticPrompt.focusedV2Messages(for: chunk, kind: kind), splitAt: "Task: extract ONLY")
                return Pass(prefix: m.prefix, tail: m.tail, kinds: [kind], general: false)
            }
        }
    }

    /// Timing of one extraction pass, recorded for the self-test (R-2).
    struct PassTiming: Codable, Sendable {
        let kinds: [String]
        let contextTokens: Int
        let prefixTokens: Int      // decoded for this pass (0 when the shared prefix was reused)
        let tailTokens: Int
        let prefillSeconds: Double
        let generatedTokens: Int
        let decodeSeconds: Double
        let fullVocabularyGrammarSteps: Int
    }
    private(set) var passTimings: [PassTiming] = []
    private var passObserver: (@Sendable (_ kinds: [FindingKind], _ pass: Int, _ of: Int) -> Void)?

    func clearPassTimings() { passTimings = [] }
    /// Called before each pass, for "Decisions 2/5" style progress.
    func observePasses(_ observer: (@Sendable (_ kinds: [FindingKind], _ pass: Int, _ of: Int) -> Void)?) {
        passObserver = observer
    }

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        try load()
        guard let model, let vocab = llama_model_get_vocab(model) else {
            throw ConversationError.unavailable("The GGUF vocabulary could not be loaded.")
        }
        let plan = try passes(for: chunk)
        var tokenized: [(prefix: [llama_token], tail: [llama_token])] = []
        for pass in plan {
            tokenized.append((try tokenize(pass.prefix, vocab: vocab), try tokenize(pass.tail, vocab: vocab)))
        }
        // Size the context to this chunk (longest prefix + tail + output), not a fixed 4,096: the KV
        // cache and attention cost scale with n_ctx. Rounded up to 256 and capped at 4,096.
        let longest = tokenized.map { $0.prefix.count + $0.tail.count }.max() ?? 0
        let needed = longest + options.maximumOutputTokens + 16
        guard needed <= 4_096 else { throw ConversationError.invalid("Chunk exceeded the GGUF context window.") }
        var config = llama_context_default_params()
        config.n_ctx = UInt32(min(4_096, (needed + 255) / 256 * 256))
        config.n_batch = 512
        config.n_threads = Int32(min(ProcessInfo.processInfo.activeProcessorCount, 4))
        config.n_threads_batch = config.n_threads
        guard let context = llama_init_from_model(model, config) else {
            throw ConversationError.unavailable("Could not allocate a \(config.n_ctx)-token GGUF context.")
        }
        defer { llama_free(context) }
        let clock = ContinuousClock()
        var general: [Finding] = [], specialised: [Finding] = []
        var cachedPrefix: String?
        var prefixTokens: Int32 = 0
        for (index, pass) in plan.enumerated() {
            try Task.checkCancellation()
            passObserver?(pass.kinds, index + 1, plan.count)
            let prefillStart = clock.now
            var decodedPrefix = 0
            if pass.prefix != cachedPrefix {
                llama_memory_seq_rm(llama_get_memory(context), -1, -1, -1)
                prefixTokens = try decode(tokenized[index].prefix, context: context, used: 0)
                decodedPrefix = Int(prefixTokens)
                cachedPrefix = pass.prefix
            } else {
                // Rewind to the shared prefix: drop the previous pass's tail and generated tokens.
                guard llama_memory_seq_rm(llama_get_memory(context), 0, prefixTokens, -1) else {
                    throw ConversationError.invalid("Could not rewind the GGUF context.")
                }
            }
            let tail = try decode(tokenized[index].tail, context: context, used: prefixTokens)
            let prefillSeconds = seconds(prefillStart.duration(to: clock.now))
            let decodeStart = clock.now
            let result = try sample(kinds: pass.kinds, context: context, vocab: vocab, options: options)
            passTimings.append(PassTiming(kinds: pass.kinds.map(\.rawValue), contextTokens: Int(config.n_ctx),
                                          prefixTokens: decodedPrefix, tailTokens: Int(tail),
                                          prefillSeconds: prefillSeconds, generatedTokens: result.tokens,
                                          decodeSeconds: seconds(decodeStart.duration(to: clock.now)),
                                          fullVocabularyGrammarSteps: result.fullVocabularySteps))
            if pass.general { general += result.findings.findings } else { specialised += result.findings.findings }
        }
        switch asset.variant {
        case .qwen3:
            // The commitment pass wins over a general-pass finding of another kind on the same rows
            // (measured: the general pass labelled first-person promises as decisions).
            return ChunkFindings(findings: SemanticPipeline.preferSpecialised(general: general, specialised: specialised,
                                                                              specialisedKinds: [.commitment]))
        default:
            return ChunkFindings(findings: general + specialised)
        }
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func tokenize(_ text: String, vocab: OpaquePointer) throws -> [llama_token] {
        guard !text.isEmpty else { return [] }
        var tokens = [llama_token](repeating: 0, count: text.utf8.count + 8)
        let count = text.withCString { bytes in
            llama_tokenize(vocab, bytes, Int32(text.utf8.count), &tokens, Int32(tokens.count), false, true)
        }
        guard count > 0 else { throw ConversationError.invalid("Could not tokenize the GGUF prompt.") }
        return Array(tokens.prefix(Int(count)))
    }

    /// Decodes `tokens` after `used` tokens already in the context; returns the token count.
    private func decode(_ tokens: [llama_token], context: OpaquePointer, used: Int32) throws -> Int32 {
        var tokens = tokens
        let batch = Int(llama_n_batch(context))
        for start in stride(from: 0, to: tokens.count, by: batch) {
            try Task.checkCancellation()
            let count = min(batch, tokens.count - start)
            let result = tokens.withUnsafeMutableBufferPointer {
                llama_decode(context, llama_batch_get_one($0.baseAddress! + start, Int32(count)))
            }
            guard result == 0 else { throw ConversationError.invalid("GGUF prompt evaluation failed (\(result)).") }
        }
        return Int32(tokens.count)
    }

    /// Greedy constrained decoding. As in llama.cpp `common_sampler_sample` (grammar_first = false), the
    /// unconstrained argmax is checked against the grammar alone, and the grammar is applied to the
    /// whole ~151k-token vocabulary only when that token is rejected. With greedy decoding the output
    /// is identical to applying the grammar first; the old chain applied it to every token every step.
    private func sample(kinds: [FindingKind], context: OpaquePointer, vocab: OpaquePointer,
                        options: ReasoningOptions) throws -> (findings: ChunkFindings, tokens: Int, fullVocabularySteps: Int) {
        let kindRule = "kind ::= " + kinds.map { #""\""# + $0.rawValue + #"\"""# }.joined(separator: " | ")
        guard let grammar = llama_sampler_init_grammar(vocab, Self.schema + "\n" + kindRule, "root") else {
            throw ConversationError.invalid("Could not initialize constrained decoding.")
        }
        defer { llama_sampler_free(grammar) }
        let vocabularySize = Int(llama_vocab_n_tokens(vocab))
        var candidates = [llama_token_data](repeating: llama_token_data(id: 0, logit: 0, p: 0), count: vocabularySize)
        var bytes = Data()
        var fullSteps = 0
        for step in 0..<options.maximumOutputTokens {
            try Task.checkCancellation()
            guard let logits = llama_get_logits_ith(context, -1) else {
                throw ConversationError.invalid("GGUF returned no logits.")
            }
            var best = 0
            for index in 1..<vocabularySize where logits[index] > logits[best] { best = index }
            var token = llama_token(best)
            var single = llama_token_data(id: token, logit: 1, p: 0)
            let allowed = withUnsafeMutablePointer(to: &single) { pointer -> Bool in
                var array = llama_token_data_array(data: pointer, size: 1, selected: -1, sorted: false)
                llama_sampler_apply(grammar, &array)
                return array.data[0].logit != -Float.infinity
            }
            if !allowed {
                fullSteps += 1
                token = candidates.withUnsafeMutableBufferPointer { buffer -> llama_token in
                    for index in 0..<vocabularySize {
                        buffer[index] = llama_token_data(id: llama_token(index), logit: logits[index], p: 0)
                    }
                    var array = llama_token_data_array(data: buffer.baseAddress, size: vocabularySize, selected: -1, sorted: false)
                    llama_sampler_apply(grammar, &array)
                    var choice = -1
                    for index in 0..<array.size where array.data[index].logit != -Float.infinity
                        && (choice < 0 || array.data[index].logit > array.data[choice].logit) { choice = index }
                    return choice < 0 ? -1 : array.data[choice].id
                }
                guard token >= 0 else { throw ConversationError.invalid("The grammar allowed no next token.") }
            }
            llama_sampler_accept(grammar, token)
            if llama_vocab_is_eog(vocab, token) {
                throw ConversationError.invalid("GGUF ended before producing a complete extraction.")
            }
            var piece = [CChar](repeating: 0, count: 256)
            var length = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if length < 0 {
                piece = [CChar](repeating: 0, count: Int(-length))
                length = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            }
            guard length >= 0 else { throw ConversationError.invalid("GGUF returned an invalid token.") }
            bytes.append(contentsOf: piece.prefix(Int(length)).map(UInt8.init(bitPattern:)))
            // Only a closing brace can complete the JSON object; skip the decode attempt otherwise.
            if bytes.last == UInt8(ascii: "}"), let result = try? JSONDecoder().decode(ChunkFindings.self, from: bytes) {
                return (result, step + 1, fullSteps)
            }
            let result = withUnsafeMutablePointer(to: &token) { llama_decode(context, llama_batch_get_one($0, 1)) }
            guard result == 0 else { throw ConversationError.invalid("GGUF generation failed (\(result)).") }
        }
        throw ReasoningError.outputLimit
    }

    // `ws` is bounded as in llama.cpp grammars/json.gbnf. The previous unbounded `[ \n\r\t]*` let the
    // model emit whitespace until the output limit (measured with extract-eval: "{" then 767 tokens).
    private static let schema = #"""
    root ::= "{" ws "\"findings\"" ws ":" ws "[" ws (finding (ws "," ws finding)*)? ws "]" ws "}"
    finding ::= "{" ws "\"kind\"" ws ":" ws kind ws "," ws "\"description\"" ws ":" ws string ws "," ws "\"ownerSpeakerId\"" ws ":" ws nullable ws "," ws "\"dueText\"" ws ":" ws nullable ws "," ws "\"status\"" ws ":" ws status ws "," ws "\"evidence\"" ws ":" ws "[" ws evidence (ws "," ws evidence)* ws "]" ws "}"
    status ::= "\"open\"" | "\"resolved\"" | "\"superseded\"" | "\"uncertain\""
    evidence ::= "{" ws "\"segmentId\"" ws ":" ws string ws "," ws "\"quote\"" ws ":" ws string ws "}"
    nullable ::= string | "null"
    string ::= "\"" ([^"\\\x00-\x1F] | "\\" ["\\/bfnrt])* "\""
    ws ::= | " " | "\n" [ \t]{0,20}
    """#
}
