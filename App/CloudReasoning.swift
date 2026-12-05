import ConversationCore
import Foundation
import Security

/// Commercial inference providers for the extraction step, as an explicit, opt-in alternative to the local
/// models (team feedback, 4 Dec 2026: establish a high-quality reference, then see how close offline gets).
///
/// - Off unless the user turns off **Strict offline mode** in Settings and selects a cloud provider.
/// - Never used as a fallback: if the selected provider is unavailable, extraction fails with the reason.
/// - Sends only the transcript rows of the chunk being analysed (no audio), over HTTPS, with the user's key.
/// - Same prompts (focused v2, one pass per kind), same JSON shape and the same on-device validation as
///   the local models, so results are directly comparable.
enum CloudSettings {
    static let strictOfflineKey = "strictOfflineMode"
    static var strictOffline: Bool {
        UserDefaults.standard.object(forKey: strictOfflineKey) as? Bool ?? true
    }
    static let anthropicModelKey = "anthropicModel"
    static let openAIBaseKey = "openAICompatibleBaseURL"
    static let openAIModelKey = "openAICompatibleModel"
    /// Synchronous readiness for the UI (same checks as the providers' `readiness()`).
    static var claudeNotice: String? {
        if strictOffline { return "Strict offline mode is on. Turn it off in Settings to use a cloud provider." }
        return CloudKeychain.read(CloudKeychain.anthropic)?.isEmpty ?? true ? "Add an Anthropic API key in Settings." : nil
    }
    static var openAINotice: String? {
        if strictOffline { return "Strict offline mode is on. Turn it off in Settings to use a cloud provider." }
        guard URL(string: openAIBase)?.scheme == "https" else { return "Set an https base URL in Settings." }
        if openAIModel.isEmpty { return "Set the model name in Settings." }
        return CloudKeychain.read(CloudKeychain.openAI)?.isEmpty ?? true ? "Add the endpoint's API key in Settings." : nil
    }
    static var anthropicModel: String { UserDefaults.standard.string(forKey: anthropicModelKey) ?? "claude-opus-5-5" }
    static var openAIBase: String { UserDefaults.standard.string(forKey: openAIBaseKey) ?? "" }
    static var openAIModel: String { UserDefaults.standard.string(forKey: openAIModelKey) ?? "" }
}

/// API keys in the iOS Keychain (this device only, available after first unlock).
enum CloudKeychain {
    static let anthropic = "anthropic-api-key"
    static let openAI = "openai-compatible-api-key"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "IncarnateEdge",
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ value: String, for account: String) -> Bool {
        delete(account)
        guard !value.isEmpty else { return true }
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "IncarnateEdge",
                                         kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "IncarnateEdge",
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

/// JSON schema matching `ChunkFindings` (structured outputs: every object closed, every field required).
enum FindingsSchema {
    static func object(kinds: [FindingKind]) -> [String: Any] {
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

    /// The outermost JSON object in a reply.
    static func decode(_ text: String) throws -> ChunkFindings {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}") else {
            throw ConversationError.invalid("The provider returned no JSON.")
        }
        return try JSONDecoder().decode(ChunkFindings.self, from: Data(text[open...close].utf8))
    }
}

/// Claude via the Messages API (raw HTTPS; there is no official Swift SDK).
struct ClaudeReasoning: ConversationReasoningProvider {
    var modelName: String { "\(CloudSettings.anthropicModel) · Anthropic (cloud)" }
    let inputBudget = 1_700

    func readiness() async -> String? {
        if CloudSettings.strictOffline { return "Strict offline mode is on. Turn it off in Settings to use a cloud provider." }
        if CloudKeychain.read(CloudKeychain.anthropic)?.isEmpty ?? true { return "Add an Anthropic API key in Settings." }
        return nil
    }

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        if let reason = await readiness() { throw ConversationError.unavailable(reason) }
        guard let key = CloudKeychain.read(CloudKeychain.anthropic) else { throw ConversationError.unavailable("No Anthropic API key.") }
        var findings: [Finding] = []
        for kind in FindingKind.allCases {
            try Task.checkCancellation()
            let messages = try SemanticPrompt.focusedV2Messages(for: chunk, kind: kind)
            let body: [String: Any] = [
                "model": CloudSettings.anthropicModel,
                "max_tokens": 16_000,
                "thinking": ["type": "adaptive"],
                "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": FindingsSchema.object(kinds: [kind])]],
                "fallbacks": "default",
                "system": messages.system,
                "messages": [["role": "user", "content": messages.user]],
            ]
            var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 300
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ConversationError.invalid("Anthropic returned HTTP \(status) without JSON.")
            }
            guard status == 200 else {
                let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
                throw ConversationError.unavailable("Anthropic: \(message)")
            }
            switch json["stop_reason"] as? String {
            case "max_tokens": throw ReasoningError.outputLimit
            case "refusal": throw ConversationError.invalid("Anthropic declined this chunk (refusal).")
            default: break
            }
            let text = ((json["content"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined()
            findings += try FindingsSchema.decode(text).findings.filter { $0.kind == kind }
        }
        return ChunkFindings(findings: findings)
    }
}

/// Any OpenAI-compatible chat-completions endpoint (base URL, model and key set in Settings).
struct OpenAICompatibleReasoning: ConversationReasoningProvider {
    var modelName: String { "\(CloudSettings.openAIModel) · \(URL(string: CloudSettings.openAIBase)?.host() ?? "endpoint") (cloud)" }
    let inputBudget = 1_700

    func readiness() async -> String? {
        if CloudSettings.strictOffline { return "Strict offline mode is on. Turn it off in Settings to use a cloud provider." }
        guard URL(string: CloudSettings.openAIBase)?.scheme == "https" else { return "Set an https base URL in Settings." }
        if CloudSettings.openAIModel.isEmpty { return "Set the model name in Settings." }
        if CloudKeychain.read(CloudKeychain.openAI)?.isEmpty ?? true { return "Add the endpoint's API key in Settings." }
        return nil
    }

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        if let reason = await readiness() { throw ConversationError.unavailable(reason) }
        guard let base = URL(string: CloudSettings.openAIBase), let key = CloudKeychain.read(CloudKeychain.openAI) else {
            throw ConversationError.unavailable("The cloud endpoint is not configured.")
        }
        var findings: [Finding] = []
        for kind in FindingKind.allCases {
            try Task.checkCancellation()
            let messages = try SemanticPrompt.focusedV2Messages(for: chunk, kind: kind)
            let body: [String: Any] = [
                "model": CloudSettings.openAIModel, "temperature": 0, "max_tokens": 16_384,
                "messages": [["role": "system", "content": messages.system], ["role": "user", "content": messages.user]],
                "response_format": ["type": "json_schema",
                                    "json_schema": ["name": "findings", "strict": true, "schema": FindingsSchema.object(kinds: [kind])]],
            ]
            var request = URLRequest(url: base.appendingPathComponent("chat/completions"))
            request.httpMethod = "POST"
            request.timeoutInterval = 300
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choice = (json["choices"] as? [[String: Any]])?.first,
                  let message = choice["message"] as? [String: Any], let content = message["content"] as? String else {
                throw ConversationError.unavailable("Cloud endpoint returned HTTP \(status).")
            }
            if choice["finish_reason"] as? String == "length" { throw ReasoningError.outputLimit }
            findings += try FindingsSchema.decode(content).findings.filter { $0.kind == kind }
        }
        return ChunkFindings(findings: findings)
    }
}
