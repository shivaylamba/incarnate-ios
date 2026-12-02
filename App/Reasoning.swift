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
        let needed = UInt64(asset.variant.size) + 900_000_000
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

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        try load()
        guard let model, let vocab = llama_model_get_vocab(model) else {
            throw ConversationError.unavailable("The GGUF vocabulary could not be loaded.")
        }
        var config = llama_context_default_params()
        config.n_ctx = 4_096
        config.n_batch = 512
        config.n_threads = Int32(min(ProcessInfo.processInfo.activeProcessorCount, 4))
        config.n_threads_batch = config.n_threads
        guard let context = llama_init_from_model(model, config) else {
            throw ConversationError.unavailable("Could not allocate a 4096-token GGUF context.")
        }
        defer { llama_free(context) }
        var general: [Finding] = [], specialised: [Finding] = []
        var cachedPrefix: String?
        var prefixTokens: Int32 = 0
        for pass in try passes(for: chunk) {
            try Task.checkCancellation()
            if pass.prefix != cachedPrefix {
                llama_memory_seq_rm(llama_get_memory(context), -1, -1, -1)
                prefixTokens = try decode(pass.prefix, context: context, vocab: vocab, used: 0, options: options)
                cachedPrefix = pass.prefix
            } else {
                // Rewind to the shared prefix: drop the previous pass's tail and generated tokens.
                guard llama_memory_seq_rm(llama_get_memory(context), 0, prefixTokens, -1) else {
                    throw ConversationError.invalid("Could not rewind the GGUF context.")
                }
            }
            _ = try decode(pass.tail, context: context, vocab: vocab, used: prefixTokens, options: options)
            let candidates = try sample(kinds: pass.kinds, context: context, vocab: vocab, options: options).findings
            if pass.general { general += candidates } else { specialised += candidates }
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

    /// Tokenizes and decodes `text` after `used` tokens already in the context; returns its token count.
    private func decode(_ text: String, context: OpaquePointer, vocab: OpaquePointer, used: Int32,
                        options: ReasoningOptions) throws -> Int32 {
        guard !text.isEmpty else { return 0 }
        var tokens = [llama_token](repeating: 0, count: text.utf8.count + 8)
        let tokenCount = text.withCString { bytes in
            llama_tokenize(vocab, bytes, Int32(text.utf8.count), &tokens, Int32(tokens.count), false, true)
        }
        guard tokenCount > 0, Int(used + tokenCount) + options.maximumOutputTokens <= Int(llama_n_ctx(context)) else {
            throw ConversationError.invalid("Chunk exceeded the GGUF context window.")
        }
        let batch = Int(llama_n_batch(context))
        for start in stride(from: 0, to: Int(tokenCount), by: batch) {
            try Task.checkCancellation()
            let count = min(batch, Int(tokenCount) - start)
            let result = tokens.withUnsafeMutableBufferPointer {
                llama_decode(context, llama_batch_get_one($0.baseAddress! + start, Int32(count)))
            }
            guard result == 0 else { throw ConversationError.invalid("GGUF prompt evaluation failed (\(result)).") }
        }
        return tokenCount
    }

    private func sample(kinds: [FindingKind], context: OpaquePointer, vocab: OpaquePointer,
                        options: ReasoningOptions) throws -> ChunkFindings {
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw ConversationError.invalid("Could not allocate the GGUF sampler.")
        }
        defer { llama_sampler_free(sampler) }
        let kindRule = "kind ::= " + kinds.map { #""\""# + $0.rawValue + #"\"""# }.joined(separator: " | ")
        guard let grammar = llama_sampler_init_grammar(vocab, Self.schema + "\n" + kindRule, "root") else {
            throw ConversationError.invalid("Could not initialize constrained decoding.")
        }
        llama_sampler_chain_add(sampler, grammar)
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        var bytes = Data()
        for _ in 0..<options.maximumOutputTokens {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler, context, -1)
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
            if let result = try? JSONDecoder().decode(ChunkFindings.self, from: bytes) { return result }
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
