import Foundation

public enum ConversationError: LocalizedError {
    case empty, invalid(String), unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .empty: "No conversation text was found. Choose a nonempty UTF-8 TXT or canonical JSON file."
        case .invalid(let message), .unavailable(let message): message
        }
    }
}

public struct Word: Codable, Sendable {
    public let text: String
    public let startMs: Int?
    public let endMs: Int?
    public let confidence: Float?

    public init(text: String, startMs: Int? = nil, endMs: Int? = nil, confidence: Float? = nil) {
        self.text = text; self.startMs = startMs; self.endMs = endMs; self.confidence = confidence
    }
}

public struct Segment: Codable, Identifiable, Sendable {
    public let id: String
    public var speakerId: String?
    public var speakerRole: String
    public let startMs: Int?
    public let endMs: Int?
    public let rawText: String
    public let displayText: String?
    public let status: String
    public let words: [Word]
    public var qualityFlags: [String]?
    public let timestampProvenance: String?

    public init(id: String, speakerId: String? = nil, startMs: Int? = nil, endMs: Int? = nil,
                rawText: String, words: [Word] = [], timestampProvenance: String? = nil) {
        self.id = id; self.speakerId = speakerId; self.startMs = startMs; self.endMs = endMs
        self.rawText = rawText; self.words = words; self.timestampProvenance = timestampProvenance
        speakerRole = "unknown"; displayText = nil; status = "final"; qualityFlags = nil
    }
}

public struct SpeakerInterval: Codable, Sendable {
    public let speakerId: String
    public let startMs: Int
    public let endMs: Int
    public let timestampProvenance: String?

    public init(speakerId: String, startMs: Int, endMs: Int, timestampProvenance: String? = nil) {
        self.speakerId = speakerId; self.startMs = startMs; self.endMs = endMs
        self.timestampProvenance = timestampProvenance
    }
}

public struct Capabilities: Codable, Sendable {
    public let timing: Bool
    public let audio: Bool
    public let wearerIdentity: Bool
    public let overlap: Bool
}

public struct Conversation: Codable, Sendable {
    public let schemaVersion: Int
    public let sessionId: String
    public var source: String
    public let segments: [Segment]
    public let speakerIntervals: [SpeakerInterval]
    public let capabilities: Capabilities
    public let originalText: String?
    public let durationMs: Int?

    public init(sessionId: String = UUID().uuidString, source: String = "transcript_import",
                segments: [Segment], speakerIntervals: [SpeakerInterval] = [],
                originalText: String? = nil, durationMs: Int? = nil, hasAudio: Bool = false,
                hasOverlapCoverage: Bool = false) {
        schemaVersion = 1; self.sessionId = sessionId; self.source = source; self.segments = segments
        self.speakerIntervals = speakerIntervals; self.originalText = originalText; self.durationMs = durationMs
        capabilities = Capabilities(timing: segments.contains { $0.startMs != nil && $0.endMs != nil },
                                    audio: hasAudio, wearerIdentity: false, overlap: hasOverlapCoverage)
    }

    public static func imported(_ data: Data, isJSON: Bool) throws -> Self {
        guard !data.isEmpty else { throw ConversationError.empty }
        if isJSON {
            struct SessionEnvelope: Decodable { let conversation: Conversation }
            let value: Self
            let decoder = JSONDecoder()
            do { value = try decoder.decode(Self.self, from: data) }
            catch {
                guard let envelope = try? decoder.decode(SessionEnvelope.self, from: data) else {
                    throw ConversationError.invalid("Invalid canonical JSON: \(error.localizedDescription)")
                }
                value = envelope.conversation
            }
            try value.validate()
            return value
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConversationError.invalid("TXT must use UTF-8 encoding.")
        }
        let segments = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .enumerated().compactMap { index, line -> Segment? in
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let label = parts.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                let explicit = parts.count == 2
                    && label.range(of: #"^(?:[A-Z]|Speaker [\p{L}\d_-]+|[A-Z][a-z]+(?: [A-Z][a-z]+)?)$"#,
                                   options: .regularExpression) != nil
                    && !["Note", "Notes", "Summary", "Subject", "Date", "Time", "Agenda", "Transcript"].contains(label)
                    && !parts[1].trimmingCharacters(in: .whitespaces).isEmpty
                return Segment(id: String(format: "s%03d", index + 1), speakerId: explicit ? label : nil,
                               rawText: explicit ? String(parts[1]) : String(line))
            }
        guard !segments.isEmpty else { throw ConversationError.empty }
        return Self(segments: segments, originalText: text)
    }

    public func validate() throws {
        guard schemaVersion == 1 else { throw ConversationError.invalid("Only conversation schemaVersion 1 is supported.") }
        guard !segments.isEmpty else { throw ConversationError.empty }
        func valid(_ start: Int?, _ end: Int?) -> Bool {
            switch (start, end) {
            case (nil, nil): true
            case let (start?, end?): start >= 0 && start < end && (durationMs.map { end <= $0 } ?? true)
            default: false
            }
        }
        guard durationMs.map({ $0 >= 0 }) ?? true,
              Set(segments.map(\.id)).count == segments.count,
              segments.allSatisfy({ segment in
                  !segment.id.isEmpty && valid(segment.startMs, segment.endMs)
                      && segment.words.allSatisfy { valid($0.startMs, $0.endMs) && ($0.confidence?.isFinite ?? true) }
              }),
              speakerIntervals.allSatisfy({ !$0.speakerId.isEmpty && valid($0.startMs, $0.endMs) })
        else { throw ConversationError.invalid("Check for duplicate segment IDs or invalid timestamps/confidence.") }
    }
}
