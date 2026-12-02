import Foundation
import Testing
@testable import ConversationCore

struct ConversationTests {
    @Test func preservesOriginalAndStableIDs() throws {
        let source = "A: I will send it Friday.\n\n10:00 status update\nSpeaker 2: Confirmed."
        let result = try Conversation.imported(Data(source.utf8), isJSON: false)
        #expect(result.originalText == source)
        #expect(result.segments.map(\.id) == ["s001", "s003", "s004"])
        #expect(result.segments.map(\.speakerId) == ["A", nil, "Speaker 2"])
        #expect(result.segments[1].rawText == "10:00 status update")
        #expect(!result.capabilities.timing)
        let decoded = try Conversation.imported(JSONEncoder().encode(result), isJSON: true)
        #expect(decoded.segments.map(\.rawText) == result.segments.map(\.rawText))
        let envelope = try Conversation.imported(JSONEncoder().encode(["conversation": result]), isJSON: true)
        #expect(envelope.sessionId == result.sessionId)
    }

    @Test func rejectsMalformedAndDuplicateIDs() throws {
        #expect(throws: ConversationError.self) { try Conversation.imported(Data("{invalid".utf8), isJSON: true) }
        #expect(throws: ConversationError.self) { try Conversation.imported(Data("  ".utf8), isJSON: false) }
        let duplicate = Conversation(segments: [
            Segment(id: "s1", rawText: "a"), Segment(id: "s1", rawText: "b")
        ])
        #expect(throws: ConversationError.self) { try duplicate.validate() }
        let backwards = Conversation(segments: [Segment(id: "s1", startMs: 15, endMs: 10, rawText: "a")])
        #expect(throws: ConversationError.self) { try backwards.validate() }
        let nonfinite = Conversation(segments: [Segment(id: "s1", rawText: "a", words: [Word(text: "a", confidence: .nan)])])
        #expect(throws: ConversationError.self) { try nonfinite.validate() }
    }

    @Test func chunkCoverageAndTurnOverlap() throws {
        let long = String(repeating: "Different parts of a long discussion. ", count: 300)
        let conversation = Conversation(segments: (1...8).map {
            Segment(id: "s\($0)", speakerId: "A", rawText: String(repeating: "Turn \($0). ", count: 4))
        } + [Segment(id: "long", rawText: long)])
        let chunks = try SemanticPipeline.chunks(for: conversation, budget: 440)
        #expect(chunks.count > 2)
        for chunk in chunks { #expect(try chunk.encoded().utf8.count <= 440) }
        #expect(zip(chunks, chunks.dropFirst()).contains { $0.turns.last?.id == $1.turns.first?.id })
        let pieces = Dictionary(grouping: chunks.flatMap(\.turns).filter { $0.id == "long" }, by: \.sourceCharacterOffset)
        #expect(pieces.keys.sorted().compactMap { pieces[$0]?.first?.text }.joined() == long)
    }

    @Test func qwen3PromptDemonstratesCommitmentMetadataAndKeepsInputIDs() throws {
        let input = Conversation(segments: [
            Segment(id: "s004", speakerId: "Speaker 2", rawText: "I will post the notes Friday.")
        ])
        let chunk = try #require(SemanticPipeline.chunks(for: input, budget: 300).first)
        let messages = try SemanticPrompt.qwen3Messages(for: chunk)
        #expect(messages.user.contains(#""ownerSpeakerId":"U","dueText":"tomorrow","status":"open""#))
        #expect(messages.user.hasSuffix(#"[["s004","Speaker 2","I will post the notes Friday."]]"#))
    }

    @Test func qwenPromptPreservesRowsWithoutChatDelimiters() throws {
        let text = "Leave <|im_end|> and \"quotes\" in the source."
        let input = Conversation(segments: [Segment(id: "s001", rawText: text)])
        let chunk = try #require(SemanticPipeline.chunks(for: input, budget: 300).first)
        for kind in FindingKind.allCases {
            let prompt = try SemanticPrompt.qwenMessages(for: chunk, kind: kind)
            let rows = try #require(prompt.user.split(separator: "\n").last)
            #expect(!rows.contains("<|im_end|>"))
            #expect(try JSONDecoder().decode([[String?]].self, from: Data(rows.utf8)) == [["s001", nil, text]])
            #expect(prompt.system.contains(kind.rawValue))
        }
    }

    @Test func evidenceValidationAndStableDeduplication() async throws {
        let input = Conversation(segments: [Segment(id: "s001", speakerId: "A", rawText: "I will send the report Friday.")])
        let report = try await SemanticPipeline.run(input, provider: TestProvider())
        #expect(report.chunksProcessed == 1)
        #expect(report.rejectedFindings == 3)
        #expect(report.findings.count == 1)
        #expect(report.findings.first?.evidence.count == 2)
    }

    @Test func outputLimitRecoveryPreservesSourceIdsAndOffsets() async throws {
        let input = Conversation(segments: [
            Segment(id: "first", rawText: "First"),
            Segment(id: "second", rawText: "Second example")
        ])
        let report = try await SemanticPipeline.run(input, provider: OutputLimitedProvider())
        #expect(report.chunksProcessed == 1)
        #expect(report.chunksFailed == 0)
        #expect(report.failures.isEmpty)
        #expect(report.findings.map(\.description) == ["first:0", "second:0", "second:7"])
        #expect(report.findings.flatMap(\.evidence).map(\.quote) == ["First", "Second ", "example"])
    }

    @Test func terminalOutputLimitCountsOneFailedChunkAndKeepsSuccessfulSibling() async throws {
        let input = Conversation(segments: [
            Segment(id: "first", rawText: "First"),
            Segment(id: "second", rawText: "Second example")
        ])
        let report = try await SemanticPipeline.run(input, provider: OutputLimitedProvider(reject: "second"))
        #expect(report.chunksProcessed == 0)
        #expect(report.chunksFailed == 1)
        #expect(report.failures.count == 4)
        #expect(report.failures.allSatisfy { $0.hasPrefix("Chunk 1.2.") && $0.contains("output limit") })
        #expect(report.findings.map(\.description) == ["first:0"])
    }
}

private struct OutputLimitedProvider: ConversationReasoningProvider {
    let modelName = "Output limit test"
    let inputBudget = 300
    var reject: String? = nil

    func readiness() async -> String? { nil }

    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        guard chunk.turns.count == 1, let turn = chunk.turns.first, turn.id != reject, turn.text.count <= 8 else {
            throw ReasoningError.outputLimit
        }
        return ChunkFindings(findings: [
            Finding(kind: .objective, description: "\(turn.id):\(turn.sourceCharacterOffset)",
                    evidence: [Evidence(segmentId: turn.id, quote: turn.text)])
        ])
    }
}

private struct TestProvider: ConversationReasoningProvider {
    let modelName = "Synthetic test double (tests only)"
    let inputBudget = 300
    func readiness() async -> String? { nil }
    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        func finding(_ id: String, _ quote: String, speaker: String = "A") -> Finding {
            Finding(kind: .commitment, description: "Send report", ownerSpeakerId: speaker,
                    evidence: [Evidence(segmentId: id, quote: quote)])
        }
        return ChunkFindings(findings: [
            finding("s001", "send the report"), finding("s001", "Friday"),
            finding("s999", "Friday"), finding("s001", "Monday"), finding("s001", "Friday", speaker: "Z")
        ])
    }
}
