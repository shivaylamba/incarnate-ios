import ConversationCore
import Foundation

struct AudioGold: Decodable {
    let fixture: String
    let referenceText: String
    let speakerIntervals: [SpeakerInterval]
}

struct AudioOutput: Decodable {
    struct Audio: Decodable {
        let rawASR: String?
        let asrSeconds: Double?
        let diarizationSeconds: Double?
    }
    let conversation: Conversation
    let audio: Audio?
}

struct Score: Encodable {
    let fixture: String
    let verbatimWER: WordError?
    let normalizedWER: WordError?
    let diarization: DiarizationError?
}

@main
struct EdgeScore {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            print("Usage: swift run edge-score <audio.gold.json> <incarnate-edge-audio.json>")
            return
        }
        let decoder = JSONDecoder()
        let gold = try decoder.decode(AudioGold.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let output = try decoder.decode(AudioOutput.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let score = Score(fixture: gold.fixture,
            verbatimWER: output.audio?.rawASR.map { Evaluation.wordError(reference: gold.referenceText, prediction: $0) },
            normalizedWER: output.audio?.rawASR.map { Evaluation.wordError(reference: gold.referenceText, prediction: $0, fillerAware: false) },
            diarization: output.audio?.diarizationSeconds == nil ? nil
                : try Evaluation.diarizationError(reference: gold.speakerIntervals, prediction: output.conversation.speakerIntervals))
        print(String(decoding: try encoder.encode(score), as: UTF8.self))
    }
}
