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
        // Evidence mechanics only; the definition rules are covered in DefinitionRuleTests.
        let report = try await SemanticPipeline.run(input, provider: TestProvider(), rules: .none)
        #expect(report.chunksProcessed == 1)
        #expect(report.rejectedFindings == 3)
        #expect(report.findings.count == 1)
        #expect(report.findings.first?.evidence.count == 2)
    }

    @Test func relabelledActionItemsDoNotDuplicateCommitmentsAndCopiesAreCounted() async throws {
        let input = Conversation(segments: [
            Segment(id: "s001", speakerId: "A", rawText: "I can review the budget if the numbers arrive today."),
            Segment(id: "s002", speakerId: "A", rawText: "I will send the pilot report on Friday."),
        ])
        let report = try await SemanticPipeline.run(input, provider: RelabelProvider())
        // s001: the commitment pass already has it, so the relabelled action item is dropped.
        // s002: only the action item exists, so it survives as a commitment. demo99 is an example copy.
        #expect(report.findings.map(\.kind) == [.commitment, .commitment])
        #expect(report.findings.map { $0.evidence[0].segmentId } == ["s001", "s002"])
        #expect(report.reclassified == 1)
        #expect(report.exampleCopies == 1)
        #expect(report.rejectedFindings == 2)
    }

    @Test func offersAndAcceptedRequestsAreNotCountedTwice() {
        let segments = [
            Segment(id: "s001", speakerId: "Nina", rawText: "Omar, can you book the room?"),
            Segment(id: "s002", speakerId: "Omar", rawText: "Yes, I'll book it this afternoon."),
            Segment(id: "s003", speakerId: "Omar", rawText: "I can tidy the slides if you send the numbers."),
            Segment(id: "s004", speakerId: "Nina", rawText: "Sure."),
        ]
        func f(_ kind: FindingKind, _ owner: String, _ rows: [String]) -> Finding {
            Finding(kind: kind, description: "\(kind.rawValue) \(rows)", ownerSpeakerId: owner,
                    evidence: rows.map { Evidence(segmentId: $0, quote: "x") })
        }
        let (kept, merged) = SemanticPipeline.reconcilingRequests([
            f(.actionItem, "Omar", ["s001"]), f(.commitment, "Omar", ["s002"]),          // accepted request
            f(.actionItem, "Omar", ["s003", "s004"]), f(.commitment, "Omar", ["s003"]),  // own offer
        ], segments: segments)
        #expect(merged == 2)
        #expect(kept.map(\.kind) == [.actionItem, .commitment])
        #expect(kept[0].evidence.map(\.segmentId) == ["s001", "s002"])
        #expect(kept[1].evidence.map(\.segmentId) == ["s003"])
        // A commitment far from the request, or by another owner, is left alone.
        let (untouched, none) = SemanticPipeline.reconcilingRequests([
            f(.actionItem, "Omar", ["s001"]), f(.commitment, "Nina", ["s004"]),
        ], segments: segments)
        #expect(none == 0 && untouched.count == 2)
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

private struct RelabelProvider: ConversationReasoningProvider {
    let modelName = "Relabel test double (tests only)"
    let inputBudget = 600
    func readiness() async -> String? { nil }
    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        ChunkFindings(findings: [
            Finding(kind: .commitment, description: "Review the budget if the numbers arrive", ownerSpeakerId: "A",
                    status: .uncertain, evidence: [Evidence(segmentId: "s001", quote: "I can review the budget")]),
            Finding(kind: .actionItem, description: "Review budget", ownerSpeakerId: "A",
                    evidence: [Evidence(segmentId: "s001", quote: "review the budget")]),
            Finding(kind: .actionItem, description: "Send the pilot report", ownerSpeakerId: "A", dueText: "Friday",
                    evidence: [Evidence(segmentId: "s002", quote: "I will send the pilot report on Friday.")]),
            Finding(kind: .actionItem, description: "Paint the sign green", ownerSpeakerId: "A",
                    evidence: [Evidence(segmentId: "demo99", quote: "Paint the sign green")]),
        ])
    }
}

struct ProgressiveResultTests {
    /// Long transcripts are analysed in chunks; findings from finished chunks are reported before the end.
    @Test func partialFindingsArriveBeforeTheFinalReport() async throws {
        let rows = (1...40).map { "A: I will send report number \($0) to the finance team on Friday morning." }.joined(separator: "\n")
        let conversation = try Conversation.imported(Data(rows.utf8), isJSON: false)
        let collector = Collector()
        let report = try await SemanticPipeline.run(conversation, provider: EchoCommitments(), partial: { await collector.add($0.count) })
        let counts = await collector.counts
        #expect(report.chunksProcessed > 1)
        #expect(counts.count == report.chunksProcessed - 1)
        #expect(counts == counts.sorted())
        #expect((counts.last ?? 0) < report.findings.count)
    }
}

private actor Collector {
    var counts: [Int] = []
    func add(_ count: Int) { counts.append(count) }
}

/// Reports every row as the speaker's own commitment, quoting it exactly.
private struct EchoCommitments: ConversationReasoningProvider {
    let modelName = "Echo test double"
    let inputBudget = 300
    func readiness() async -> String? { nil }
    func analyze(chunk: TranscriptChunk, options: ReasoningOptions) async throws -> ChunkFindings {
        ChunkFindings(findings: chunk.turns.map {
            Finding(kind: .commitment, description: $0.text, ownerSpeakerId: $0.speaker, evidence: [Evidence(segmentId: $0.id, quote: $0.text)])
        })
    }
}
