// Host-side extraction evaluation (development tool; not part of the app).
//
// Runs the app's real semantic path — SemanticPrompt messages, SemanticPipeline chunking, quote
// validation and de-duplication — on Fixtures/TranscriptGold.json, with generation delegated to a
// local llama-server using the same GBNF grammar and greedy decoding as GGUFReasoning. Quality is
// device-independent for identical weights and greedy decoding; timings here are host CPU only and
// say nothing about iPhone speed.
//
//   swift run extract-eval <variant> [--server http://127.0.0.1:8080] [--include-long] [--out file.json]
//   variants: qwen3-1.7b-default | 4b-default | 4b-focused | 4b-detect-fill
import ConversationCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Grammar (kept identical to App/Reasoning.swift GGUFReasoning.schema)

let schema = #"""
root ::= "{" ws "\"findings\"" ws ":" ws "[" ws (finding (ws "," ws finding)*)? ws "]" ws "}"
finding ::= "{" ws "\"kind\"" ws ":" ws kind ws "," ws "\"description\"" ws ":" ws string ws "," ws "\"ownerSpeakerId\"" ws ":" ws nullable ws "," ws "\"dueText\"" ws ":" ws nullable ws "," ws "\"status\"" ws ":" ws status ws "," ws "\"evidence\"" ws ":" ws "[" ws evidence (ws "," ws evidence)* ws "]" ws "}"
status ::= "\"open\"" | "\"resolved\"" | "\"superseded\"" | "\"uncertain\""
evidence ::= "{" ws "\"segmentId\"" ws ":" ws string ws "," ws "\"quote\"" ws ":" ws string ws "}"
nullable ::= string | "null"
string ::= "\"" ([^"\\\x00-\x1F] | "\\" ["\\/bfnrt])* "\""
ws ::= | " " | "\n" [ \t]{0,20}
"""#

func grammar(kinds: [FindingKind], compact: Bool = false) -> String {
    // Compact: whitespace limited to one space, so no newline-and-indent tokens before every key.
    let rules = compact ? schema.replacingOccurrences(of: #"ws ::= | " " | "\n" [ \t]{0,20}"#, with: #"ws ::= | " ""#) : schema
    return rules + "\nkind ::= " + kinds.map { #""\""# + $0.rawValue + #"\"""# }.joined(separator: " | ")
}

// MARK: - Variants

enum Pass: Sendable { case baseline, qwen3Commitment, focused(FindingKind), focusedV2(FindingKind), mergedV2([FindingKind]) }

struct Variant: Sendable {
    let name: String
    let passes: [Pass]
    let thinkPrefill: Bool
    /// Keep only findings of the pass's own kind(s).
    let filterByPass: Bool
    /// Merge with SemanticPipeline.preferSpecialised instead of the kind-only filter.
    var reconcile = false
    /// Grammar without newlines/indentation (fewer generated tokens).
    var compactJSON = false
}

let variants: [String: Variant] = [
    // The app's current default: Qwen3-1.7B, baseline pass + commitment pass, empty think block.
    "qwen3-1.7b-default": Variant(name: "qwen3-1.7b-default", passes: [.baseline, .qwen3Commitment], thinkPrefill: true, filterByPass: true),
    // Same prompts on Qwen3-4B-Instruct-2507 (a non-thinking model: no think prefill).
    "4b-default": Variant(name: "4b-default", passes: [.baseline, .qwen3Commitment], thinkPrefill: false, filterByPass: true),
    // The app's focused five-pass path (used for its 3B option) on Qwen3-4B-Instruct-2507.
    "4b-focused": Variant(name: "4b-focused", passes: FindingKind.allCases.map(Pass.focused), thinkPrefill: false, filterByPass: true),
    "1.7b-reconciled": Variant(name: "1.7b-reconciled", passes: [.baseline, .qwen3Commitment], thinkPrefill: true, filterByPass: true, reconcile: true),
    "4b-reconciled": Variant(name: "4b-reconciled", passes: [.baseline, .qwen3Commitment], thinkPrefill: false, filterByPass: true, reconcile: true),
    // Research-based v2: per-kind passes with shared rules, transcript-first layout (cacheable prefix).
    "4b-v2": Variant(name: "4b-v2", passes: FindingKind.allCases.map(Pass.focusedV2), thinkPrefill: false, filterByPass: true),
    "4b-v2-compact": Variant(name: "4b-v2-compact", passes: FindingKind.allCases.map(Pass.focusedV2), thinkPrefill: false, filterByPass: true, compactJSON: true),
    // Three passes per chunk instead of five: decisions, objectives and open questions share one pass.
    "4b-v2-3pass": Variant(name: "4b-v2-3pass", passes: [.focusedV2(.actionItem), .focusedV2(.commitment),
                                                         .mergedV2([.decision, .objective, .openQuestion])],
                           thinkPrefill: false, filterByPass: true),
    "1.7b-v2": Variant(name: "1.7b-v2", passes: FindingKind.allCases.map(Pass.focusedV2), thinkPrefill: true, filterByPass: true),
    "1.7b-focused": Variant(name: "1.7b-focused", passes: FindingKind.allCases.map(Pass.focused), thinkPrefill: true, filterByPass: true),
]

// MARK: - Server provider

/// An OpenAI-compatible chat-completions endpoint (`--openai-base URL --openai-model ID`), used to measure a
/// large commercial model as the reference baseline on the synthetic gold sets. JSON-schema structured output.
struct OpenAICompatible: Sendable {
    let base: URL
    let model: String

    static func schema(_ kinds: [FindingKind]) -> [String: Any] {
        let nullableString: [String: Any] = ["anyOf": [["type": "string"], ["type": "null"]]]
        let evidence: [String: Any] = ["type": "object", "additionalProperties": false, "required": ["segmentId", "quote"],
                                       "properties": ["segmentId": ["type": "string"], "quote": ["type": "string"]]]
        let finding: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["kind", "description", "ownerSpeakerId", "dueText", "status", "evidence"],
            "properties": ["kind": ["type": "string", "enum": kinds.map(\.rawValue)], "description": ["type": "string"],
                           "ownerSpeakerId": nullableString, "dueText": nullableString,
                           "status": ["type": "string", "enum": ["open", "resolved", "superseded", "uncertain"]],
                           "evidence": ["type": "array", "items": evidence, "minItems": 1]]]
        return ["type": "object", "additionalProperties": false, "required": ["findings"],
                "properties": ["findings": ["type": "array", "items": finding]]]
    }

    func complete(messages: (system: String, user: String), kinds: [FindingKind], maxTokens: Int, stats: Stats) async throws -> ChunkFindings {
        var request = URLRequest(url: base.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The environment's proxy injects the real credential for this host; this value is a placeholder.
        request.setValue("Bearer \(ProcessInfo.processInfo.environment["OPENAI_COMPATIBLE_API_KEY"] ?? "placeholder")",
                         forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 600
        let body: [String: Any] = [
            "model": model, "temperature": 0, "max_tokens": max(maxTokens, 16_384),
            "messages": [["role": "system", "content": messages.system], ["role": "user", "content": messages.user]],
            "response_format": ["type": "json_schema", "json_schema": ["name": "findings", "strict": true, "schema": Self.schema(kinds)]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let clock = ContinuousClock(), start = clock.now
        var lastError: Error = ConversationError.invalid("no response")
        for attempt in 0..<3 {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choice = (json["choices"] as? [[String: Any]])?.first,
                      let message = choice["message"] as? [String: Any],
                      let content = message["content"] as? String else {
                    throw ConversationError.invalid("bad response \(String(decoding: data.prefix(300), as: UTF8.self))")
                }
                if ProcessInfo.processInfo.environment["EXTRACT_EVAL_RAW"] != nil {
                    FileHandle.standardError.write(Data("RAW \(kinds.map(\.rawValue)) finish=\(choice["finish_reason"] ?? "-"): \(content)\n".utf8))
                }
                // Reasoning models can spend the whole output budget thinking; let the pipeline split the chunk.
                if choice["finish_reason"] as? String == "length" { throw ReasoningError.outputLimit }
                let usage = json["usage"] as? [String: Any]
                await stats.add(prompt: usage?["prompt_tokens"] as? Int ?? 0, predicted: usage?["completion_tokens"] as? Int ?? 0,
                                ms: seconds(start.duration(to: clock.now)) * 1_000)
                // Some models wrap JSON in prose or fences; take the outermost object.
                guard let open = content.firstIndex(of: "{"), let close = content.lastIndex(of: "}") else {
                    throw ConversationError.invalid("no JSON in response")
                }
                return try JSONDecoder().decode(ChunkFindings.self, from: Data(content[open...close].utf8))
            } catch ReasoningError.outputLimit {
                throw ReasoningError.outputLimit
            } catch {
                lastError = error
                try await Task.sleep(for: .seconds(Double(2 << attempt)))
            }
        }
        throw lastError
    }
}

struct ServerProvider: ConversationReasoningProvider {
    let modelName: String
    /// Chunk budget in estimated tokens (`--budget`, default the app's 1,700). About 250 is ~1 minute of speech.
    let inputBudget: Int
    let server: URL
    let variant: Variant
    let stats: Stats
    var openAI: OpenAICompatible? = nil

    func readiness() async -> String? { nil }

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        var findings: [Finding] = []
        var general: [Finding] = [], specialised: [Finding] = []
        for pass in variant.passes {
            let (messages, kinds): ((system: String, user: String), [FindingKind])
            switch pass {
            case .baseline: (messages, kinds) = (try SemanticPrompt.qwenBaselineMessages(for: chunk), FindingKind.allCases)
            case .qwen3Commitment: (messages, kinds) = (try SemanticPrompt.qwen3Messages(for: chunk), FindingKind.allCases)
            case .focused(let k): (messages, kinds) = (try SemanticPrompt.qwenMessages(for: chunk, kind: k), [k])
            case .focusedV2(let k): (messages, kinds) = (try SemanticPrompt.focusedV2Messages(for: chunk, kind: k), [k])
            case .mergedV2(let ks): (messages, kinds) = (try SemanticPrompt.focusedV2Messages(for: chunk, kinds: ks), ks)
            }
            if let openAI {
                findings += try await openAI.complete(messages: messages, kinds: kinds, maxTokens: options.maximumOutputTokens, stats: stats)
                    .findings.filter { kinds.contains($0.kind) }
                continue
            }
            let prefill = variant.thinkPrefill ? "<think>\n\n</think>\n\n" : ""
            let prompt = "<|im_start|>system\n\(messages.system)<|im_end|>\n<|im_start|>user\n\(messages.user)<|im_end|>\n<|im_start|>assistant\n\(prefill)"
            let candidates = try await complete(prompt: prompt, grammar: grammar(kinds: kinds, compact: variant.compactJSON), maxTokens: options.maximumOutputTokens).findings
            if variant.reconcile {
                if case .baseline = pass { general += candidates } else { specialised += candidates }
                continue
            }
            switch pass {
            case .baseline where variant.filterByPass: findings += candidates.filter { $0.kind != .commitment }
            case .qwen3Commitment where variant.filterByPass: findings += candidates.filter { $0.kind == .commitment }
            default: findings += candidates
            }
        }
        if variant.reconcile {
            findings = SemanticPipeline.preferSpecialised(general: general, specialised: specialised, specialisedKinds: [.commitment])
        }
        return ChunkFindings(findings: findings)
    }

    func complete(prompt: String, grammar: String, maxTokens: Int) async throws -> ChunkFindings {
        var request = URLRequest(url: server.appendingPathComponent("completion"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 1_800
        let body: [String: Any] = ["prompt": prompt, "grammar": grammar, "n_predict": maxTokens, "temperature": 0,
                                   "top_k": 1, "cache_prompt": true, "repeat_penalty": 1.0]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? String else { throw ConversationError.invalid("bad server response") }
        let timings = json["timings"] as? [String: Any]
        await stats.add(prompt: (timings?["prompt_n"] as? Int) ?? 0, predicted: (timings?["predicted_n"] as? Int) ?? 0,
                        ms: ((timings?["prompt_ms"] as? Double) ?? 0) + ((timings?["predicted_ms"] as? Double) ?? 0))
        if ProcessInfo.processInfo.environment["EXTRACT_EVAL_RAW"] != nil {
            let task = prompt.range(of: "Task: extract ONLY ").map { String(prompt[$0.upperBound...].prefix(14)) } ?? "pass"
            FileHandle.standardError.write(Data("RAW [\(task)] prompt_n=\(timings?["prompt_n"] ?? "?") predicted_n=\(timings?["predicted_n"] ?? "?") \(content)\n".utf8))
        }
        if let result = try? JSONDecoder().decode(ChunkFindings.self, from: Data(content.utf8)) { return result }
        if ProcessInfo.processInfo.environment["EXTRACT_EVAL_DEBUG"] != nil {
            FileHandle.standardError.write(Data("UNPARSED stop=\(json["stop_type"] ?? "?") limit=\(json["stopped_limit"] ?? "?") content=\(content)\n".utf8))
        }
        if (json["stopped_limit"] as? Bool) == true || (json["stop_type"] as? String) == "limit" { throw ReasoningError.outputLimit }
        throw ConversationError.invalid("GGUF ended before producing a complete extraction.")
    }
}

/// Serves each chunk's model response from a cache after the first call, so one model run can be
/// scored under several validation rule sets without the run-to-run variation of a second run.
actor ResponseCache {
    enum Entry { case ok(ChunkFindings), outputLimit, failure(String) }
    private var store: [String: Entry] = [:]
    func get(_ key: String) -> Entry? { store[key] }
    func put(_ key: String, _ entry: Entry) { store[key] = entry }
}

struct CachedProvider: ConversationReasoningProvider {
    let base: ServerProvider
    let cache: ResponseCache
    var modelName: String { base.modelName }
    var inputBudget: Int { base.inputBudget }
    func readiness() async -> String? { nil }
    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        let key = try chunk.encoded()
        let entry: ResponseCache.Entry
        if let cached = await cache.get(key) {
            entry = cached
        } else {
            do { entry = .ok(try await base.analyze(chunk: chunk, options: options)) }
            catch ReasoningError.outputLimit { entry = .outputLimit }
            catch { entry = .failure(error.localizedDescription) }
            await cache.put(key, entry)
        }
        switch entry {
        case .ok(let findings): return findings
        case .outputLimit: throw ReasoningError.outputLimit
        case .failure(let message): throw ConversationError.invalid(message)
        }
    }
}

actor Stats {
    var promptTokens = 0, predictedTokens = 0, calls = 0
    var ms = 0.0
    func add(prompt: Int, predicted: Int, ms: Double) { promptTokens += prompt; predictedTokens += predicted; calls += 1; self.ms += ms }
}

// MARK: - Gold and scoring

struct GoldCase: Decodable {
    struct Item: Decodable { let kind: String; let description: String; let owner: String?; let due: String?; let evidenceIds: [String]; let status: String; let optional: Bool? }
    let id: String
    let source: String
    let gold: [Item]
    let repeatBeforeSuffix: Int?
    let suffix: String?
    var text: String { repeatBeforeSuffix.map { String(repeating: source + "\n", count: $0) + (suffix ?? "").drop(while: \.isNewline) } ?? source }
}

struct CaseResult: Encodable {
    let id: String
    let tp: Int, fp: Int, fn: Int
    let ownerCorrect: Int, dueCorrect: Int, statusCorrect: Int
    let rejected: Int, chunksFailed: Int
    let exampleCopies: Int, reclassified: Int
    let seconds: Double
    let predictions: [String]
    let missed: [String]
    let failures: [String]
}

/// One-to-one match on kind plus at least one cited row from the gold evidence. Optional gold items
/// (borderline cases in HeldOutGold.json) are neither required nor penalised.
func score(_ c: GoldCase, _ found: [Finding]) -> (tp: Int, fp: Int, fn: Int, owner: Int, due: Int, status: Int, missed: [String]) {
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

/// The product view (team feedback, 4 Dec 2026): only items still open at the end are surfaced. Gold items
/// with status resolved or superseded must not be surfaced; predictions closed by the pipeline are ignored.
/// `closedSurfaced` counts false positives that are items the conversation already closed.
func scoreSurfaced(_ c: GoldCase, _ found: [Finding]) -> (tp: Int, fp: Int, fn: Int, closedSurfaced: Int, missed: [String]) {
    let predictions = found.filter { $0.status.isSurfaced }
    let open = c.gold.filter { $0.status == "open" || $0.status == "uncertain" }
    let closed = c.gold.filter { !($0.status == "open" || $0.status == "uncertain") }
    var used = Set<Int>(), tp = 0, fn = 0, missed: [String] = []
    for g in open.sorted(by: { ($0.optional ?? false ? 1 : 0) < ($1.optional ?? false ? 1 : 0) }) {
        let ids = Set(g.evidenceIds)
        if let i = predictions.indices.first(where: { !used.contains($0) && predictions[$0].kind.rawValue == g.kind
                && !ids.isDisjoint(with: predictions[$0].evidence.map(\.segmentId)) }) {
            used.insert(i)
            if g.optional != true { tp += 1 }
        } else if g.optional != true {
            fn += 1
            missed.append("\(g.kind): \(g.description)")
        }
    }
    let unmatched = predictions.indices.filter { !used.contains($0) }
    let closedSurfaced = unmatched.filter { i in
        closed.contains { $0.kind == predictions[i].kind.rawValue && !Set($0.evidenceIds).isDisjoint(with: predictions[i].evidence.map(\.segmentId)) }
    }.count
    return (tp, unmatched.count, fn, closedSurfaced, missed)
}

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())
guard let name = args.first, let variant = variants[name] else {
    print("usage: extract-eval <\(variants.keys.sorted().joined(separator: "|"))> [--server URL] [--include-long] [--only id,id] [--out file]")
    exit(2)
}
@MainActor func flag(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let server = URL(string: flag("--server") ?? "http://127.0.0.1:8080")!
let only = flag("--only").map { Set($0.split(separator: ",").map(String.init)) }
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let goldFile = flag("--gold").map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("Fixtures/TranscriptGold.json")
let cases = try JSONDecoder().decode([GoldCase].self, from: Data(contentsOf: goldFile))
    .filter { (args.contains("--include-long") || $0.id != "long_input") && (only?.contains($0.id) ?? true) }

let stats = Stats()
let budget = flag("--budget").flatMap(Int.init) ?? 1_700
let openAI = flag("--openai-base").flatMap(URL.init(string:)).map { OpenAICompatible(base: $0, model: flag("--openai-model") ?? "") }
let provider = CachedProvider(base: ServerProvider(modelName: openAI.map { $0.model } ?? variant.name, inputBudget: budget, server: server,
                                                    variant: variant, stats: stats, openAI: openAI), cache: ResponseCache())
// Rule sets scored from the same model responses: the v2.3 validator, then the current one (v2.4).
let ruleSets: [(String, SemanticRules)] = args.contains("--compare-rules") ? [("v2.3-rules", .v23), ("v2.4-rules", .standard)]
                                                                         : [("v2.4-rules", .standard)]
var allResults: [String: [CaseResult]] = [:]
for (ruleName, rules) in ruleSets {
var results: [CaseResult] = []
var surfacedTotals = [0, 0, 0, 0]
for c in cases {
    let clock = ContinuousClock(); let start = clock.now
    var found: [Finding] = []; var rejected = 0; var failed = 0; var failures: [String] = []
    var copies = 0, relabelled = 0
    do {
        let conversation = try Conversation.imported(Data(c.text.utf8), isJSON: c.id == "malformed_json")
        let report = try await SemanticPipeline.run(conversation, provider: provider, rules: rules)
        found = report.findings; rejected = report.rejectedFindings; failed = report.chunksFailed; failures = report.failures
        copies = report.exampleCopies; relabelled = report.reclassified
    } catch { failures = ["import/run: \(error.localizedDescription)"] }
    let s = score(c, found)
    let surfaced = scoreSurfaced(c, found)
    surfacedTotals[0] += surfaced.tp; surfacedTotals[1] += surfaced.fp; surfacedTotals[2] += surfaced.fn
    surfacedTotals[3] += surfaced.closedSurfaced
    let r = CaseResult(id: c.id, tp: s.tp, fp: s.fp, fn: s.fn, ownerCorrect: s.owner, dueCorrect: s.due, statusCorrect: s.status,
                       rejected: rejected, chunksFailed: failed, exampleCopies: copies, reclassified: relabelled, seconds: seconds(start.duration(to: clock.now)),
                       predictions: found.map { "\($0.kind.rawValue) | \($0.description) | owner=\($0.ownerSpeakerId ?? "-") due=\($0.dueText ?? "-") status=\($0.status.rawValue) | \($0.evidence.map(\.segmentId).joined(separator: ","))" },
                       missed: s.missed, failures: failures)
    results.append(r)
    print(String(format: "[%@] %-26@ tp=%d fp=%d fn=%d owner=%d due=%d status=%d rejected=%d copies=%d relabelled=%d failed=%d %.1fs", ruleName as NSString, c.id as NSString, r.tp, r.fp, r.fn, r.ownerCorrect, r.dueCorrect, r.statusCorrect, r.rejected, r.exampleCopies, r.reclassified, r.chunksFailed, r.seconds))
}
let tp = results.reduce(0) { $0 + $1.tp }, fp = results.reduce(0) { $0 + $1.fp }, fn = results.reduce(0) { $0 + $1.fn }
let p = tp + fp > 0 ? Double(tp) / Double(tp + fp) : .nan, r = tp + fn > 0 ? Double(tp) / Double(tp + fn) : .nan
let calls = await stats.calls, pt = await stats.promptTokens, gt = await stats.predictedTokens, ms = await stats.ms
print(String(format: "TOTAL[%@] %@ budget=%d tp=%d fp=%d fn=%d precision=%.3f recall=%.3f f1=%.3f | owner=%d due=%d status=%d of %d matched | rejected=%d example_copies=%d relabelled=%d | calls=%d prompt_tokens=%d gen_tokens=%d model_s=%.1f",
             ruleName as NSString, variant.name as NSString, budget, tp, fp, fn, p, r, 2 * p * r / (p + r), results.reduce(0) { $0 + $1.ownerCorrect },
             results.reduce(0) { $0 + $1.dueCorrect }, results.reduce(0) { $0 + $1.statusCorrect }, tp,
             results.reduce(0) { $0 + $1.rejected }, results.reduce(0) { $0 + $1.exampleCopies },
             results.reduce(0) { $0 + $1.reclassified }, calls, pt, gt, ms / 1000))
let (stp, sfp, sfn) = (surfacedTotals[0], surfacedTotals[1], surfacedTotals[2])
let sp = stp + sfp > 0 ? Double(stp) / Double(stp + sfp) : .nan, sr = stp + sfn > 0 ? Double(stp) / Double(stp + sfn) : .nan
print(String(format: "SURFACED[%@] %@ tp=%d fp=%d fn=%d precision=%.3f recall=%.3f f1=%.3f | closed items surfaced=%d",
             ruleName as NSString, (openAI?.model ?? variant.name) as NSString, stp, sfp, sfn, sp, sr, 2 * sp * sr / (sp + sr), surfacedTotals[3]))
allResults[ruleName] = results
}
if let out = flag("--out") {
    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
    if allResults.count == 1, let only = allResults.values.first { try e.encode(only).write(to: URL(fileURLWithPath: out)) }
    else { try e.encode(allResults).write(to: URL(fileURLWithPath: out)) }
}
