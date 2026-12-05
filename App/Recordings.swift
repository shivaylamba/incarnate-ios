import AVFoundation
import Combine
import ConversationCore
import Foundation

/// Local recordings (microphone captures and copies of imported files) with their saved analyses, so a
/// conversation can be replayed, exported and re-analysed without recording it again. Everything stays in
/// Application Support (not backed up; protected until first unlock) until deleted in the app.
enum RecordingLibrary {
    struct Entry: Identifiable, Sendable {
        var id: URL { url }
        let url: URL
        let created: Date
        let seconds: Double?
        let bytes: Int
        let hasAnalysis: Bool
        var name: String { url.lastPathComponent }
    }

    /// What a finished run produced, saved as `<audio file>.analysis.json`.
    struct SavedAnalysis: Codable, Sendable {
        let savedAt: Date
        let name: String
        let audio: AudioReport
        let semantic: SemanticReport?
        let semanticError: String?
        let extractionProvider: String?
        let build: String
    }

    static let audioExtensions: Set<String> = ["wav", "m4a", "caf", "aiff", "aif", "mp3", "mp4"]

    static var directory: URL {
        let directory = URL.applicationSupportDirectory.appending(path: "Recordings", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try? folder.setResourceValues(values)
        }
        return directory
    }

    static func analysisURL(for audio: URL) -> URL { audio.appendingPathExtension("analysis.json") }

    static func list() -> [Entry] {
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return files.filter { audioExtensions.contains($0.pathExtension.lowercased()) }.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let seconds = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate }
            return Entry(url: url, created: values?.creationDate ?? .distantPast, seconds: seconds, bytes: values?.fileSize ?? 0,
                         hasAnalysis: FileManager.default.fileExists(atPath: analysisURL(for: url).path))
        }.sorted { $0.created > $1.created }
    }

    /// Copies an imported file into the library (once), so it can be re-analysed later.
    static func importCopy(_ source: URL) throws -> URL {
        if source.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL { return source }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var destination = directory.appending(path: source.lastPathComponent)
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            counter += 1
            destination = directory.appending(path: "\(source.deletingPathExtension().lastPathComponent)-\(counter).\(source.pathExtension)")
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    static func save(_ analysis: SavedAnalysis, for audio: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(analysis) {
            try? data.write(to: analysisURL(for: audio), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func load(for audio: URL) -> SavedAnalysis? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: analysisURL(for: audio))).flatMap { try? decoder.decode(SavedAnalysis.self, from: $0) }
    }

    static func delete(_ entry: Entry) {
        try? FileManager.default.removeItem(at: entry.url)
        try? FileManager.default.removeItem(at: analysisURL(for: entry.url))
    }
}

/// Plays one recording at a time.
@MainActor
final class RecordingPlayer: ObservableObject {
    @Published private(set) var playing: URL?
    private var player: AVAudioPlayer?

    func toggle(_ url: URL) {
        if playing == url { stop(); return }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.play()
            self.player = player
            playing = url
        } catch { stop() }
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }
}

/// Which build is running: shown in Settings and stored with every saved analysis and self-test, so a
/// tester can tell an old install from a new one. `scripts/build-iphone.sh` writes `BuildInfo.json`
/// (commit, branch, date, uncommitted changes) before building; builds made another way show "dev".
struct BuildInfo: Codable, Sendable {
    let commit: String
    let branch: String
    let date: String
    let dirty: Bool

    static let current: BuildInfo = {
        guard let url = Bundle.main.url(forResource: "BuildInfo", withExtension: "json"),
              let data = try? Data(contentsOf: url), let info = try? JSONDecoder().decode(BuildInfo.self, from: data) else {
            return BuildInfo(commit: "dev", branch: "unknown", date: "unknown", dirty: false)
        }
        return info
    }()

    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// One line: "0.1 (1) · full-app@1a2b3c4 · 2026-12-05" (+ "· uncommitted changes").
    static var summary: String {
        let info = current
        return "\(version) · \(info.branch)@\(info.commit.prefix(7)) · \(info.date)" + (info.dirty ? " · uncommitted changes" : "")
    }
}
