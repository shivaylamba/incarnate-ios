import ConversationCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Shared style

enum DemoStyle {
    static let speakerColors: [Color] = [.blue, .orange, .purple, .teal, .pink, .green, .indigo, .brown]
    static func color(for speaker: String?, in moment: Moment) -> Color {
        guard let speaker, let index = moment.speakers.firstIndex(of: speaker) else { return .gray }
        return speakerColors[index % speakerColors.count]
    }
    static func duration(_ ms: Int?) -> String {
        guard let ms else { return "" }
        let seconds = ms / 1_000
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60 > 0 ? "\(seconds % 60) s" : "")".trimmingCharacters(in: .whitespaces)
    }
    static func initials(_ name: String) -> String {
        let parts = name.split(separator: " ")
        if parts.count > 1, let a = parts.first?.first, let b = parts.last?.first { return "\(a)\(b)".uppercased() }
        if name.hasPrefix("Person "), let digit = name.last { return "P\(digit)" }
        return String(name.prefix(2)).uppercased()
    }
}

struct Avatar: View {
    let name: String
    let color: Color
    var size: CGFloat = 32
    var body: some View {
        Text(DemoStyle.initials(name))
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: Circle())
    }
}

struct CardBackground: ViewModifier {
    var dark = false
    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(dark ? AnyShapeStyle(LinearGradient(colors: [Color(white: 0.16), .black], startPoint: .topLeading, endPoint: .bottomTrailing))
                               : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
            }
    }
}

extension View {
    func card(dark: Bool = false) -> some View { modifier(CardBackground(dark: dark)) }
}

// MARK: - Root

/// The demo app: record or import a conversation, then see who spoke, the decisions and
/// follow-ups, and how the conversation went. All processing is on the device.
struct DemoRootView: View {
    enum Tab { case home, moments }

    @StateObject private var store = DemoStore()
    @State private var tab = Tab.home
    @State private var recording = false
    @State private var showingSettings = false
    @State private var importingAudio = false
    @State private var path = NavigationPath()

    var body: some View {
        Group {
            switch store.setup {
            case .ready: main
            case .checking: SetupProgress(text: "Getting things ready")
            case .preparing(let text): SetupProgress(text: text)
            case .missing(let language, let speech): SetupMissing(store: store, language: language, speech: speech)
            }
        }
        .task { await store.start() }
        .alert("Incarnate", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }

    private var main: some View {
        NavigationStack(path: $path) {
            Group {
                switch tab {
                case .home: HomeView(store: store, record: startRecording, importAudio: { importingAudio = true })
                case .moments: MomentsList(store: store)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let moment = store.moments.first(where: { $0.id == id }) {
                    MomentView(store: store, momentID: moment.id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: {
                        Image(systemName: "person.crop.circle").font(.title2)
                    }.accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Record a conversation", systemImage: "mic") { startRecording() }
                        Button("Analyse an audio file", systemImage: "waveform") { importingAudio = true }
                        Button("Try a sample conversation", systemImage: "text.bubble") { store.analyzeSample() }
                    } label: { Image(systemName: "sparkles").font(.title3) }
                        .disabled(store.isBusy)
                }
            }
            .safeAreaInset(edge: .bottom) { if path.isEmpty { bottomBar } }
        }
        .sheet(isPresented: $recording) { RecordSheet(store: store) }
        .sheet(isPresented: $showingSettings) { DemoSettings(store: store) }
        // An overlay, not a modal: it can appear while the record sheet is still dismissing.
        .overlay { if store.processing != nil { ProcessingView(store: store).transition(.opacity) } }
        .animation(.easeInOut(duration: 0.25), value: store.processing != nil)
        .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { store.importAudio(url, expectedSpeakers: nil) }
        }
        .onChange(of: store.openMoment) { _, id in
            guard let id else { return }
            store.openMoment = nil
            path = NavigationPath()
            path.append(id)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                tabButton(.home, "Home", "house.fill")
                tabButton(.moments, "Moments", "bubble.left.and.text.bubble.right.fill")
            }
            .padding(6)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
            Spacer()
            Button(action: startRecording) {
                Image(systemName: "record.circle")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(width: 64, height: 64)
                    .background(.regularMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
            }
            .accessibilityLabel("Record a conversation")
            .disabled(store.isBusy)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }

    private func startRecording() {
        if store.speechReady { recording = true }
        else { store.message = "Recording needs the speech models, which aren't on this iPhone yet. You can still try the sample conversation." }
    }

    private func tabButton(_ value: Tab, _ title: String, _ icon: String) -> some View {
        Button { tab = value } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 19))
                Text(title).font(.caption2.weight(.semibold))
            }
            .frame(width: 84, height: 48)
            .foregroundStyle(tab == value ? Color.accentColor : .primary)
            .background(tab == value ? Color.accentColor.opacity(0.12) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Home

struct HomeView: View {
    @ObservedObject var store: DemoStore
    let record: () -> Void
    let importAudio: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Today").font(.largeTitle.bold())
                    Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if !store.speechReady {
                    Label("Speech models aren't installed, so recording is off. Settings shows how to add them.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                hero
                followUps
                recent
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder private var hero: some View {
        if let latest = store.moments.first {
            NavigationLink(value: latest.id) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        avatars(latest)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(latest.title).font(.headline).lineLimit(2)
                            Text("\(latest.createdAt.formatted(.relative(presentation: .named))) · \(DemoStyle.duration(latest.durationMs))")
                                .font(.subheadline).foregroundStyle(.white.opacity(0.6))
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Suggested move").font(.subheadline).foregroundStyle(.white.opacity(0.6))
                            Text(suggestion(for: latest)).font(.headline).lineLimit(3)
                        }
                        Spacer(minLength: 0)
                        Text("Open").font(.headline)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Color.accentColor, in: Capsule())
                    }
                    .padding(14)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .foregroundStyle(.white)
                .card(dark: true)
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "waveform.badge.mic").font(.largeTitle)
                Text("Capture a conversation").font(.title2.bold())
                Text("Record a meeting or a chat. Incarnate works out who spoke, what was decided and who promised what — entirely on this iPhone.")
                    .foregroundStyle(.white.opacity(0.7))
                HStack {
                    Button(action: record) { Label("Record", systemImage: "mic.fill") }
                        .buttonStyle(.borderedProminent)
                    Button("Try a sample") { store.analyzeSample() }
                        .buttonStyle(.bordered).tint(.white)
                    Button(action: importAudio) { Image(systemName: "folder") }
                        .buttonStyle(.bordered).tint(.white)
                        .accessibilityLabel("Analyse an audio file")
                }
            }
            .foregroundStyle(.white)
            .card(dark: true)
        }
    }

    private func avatars(_ moment: Moment) -> some View {
        HStack(spacing: -10) {
            ForEach(moment.speakers.prefix(3), id: \.self) { speaker in
                Avatar(name: moment.name(speaker), color: DemoStyle.color(for: speaker, in: moment), size: 40)
                    .overlay(Circle().stroke(.black, lineWidth: 2))
            }
            if moment.speakers.isEmpty { Avatar(name: "?", color: .gray, size: 40) }
        }
    }

    private func suggestion(for moment: Moment) -> String {
        let open = moment.findings([.actionItem, .commitment]).filter { !moment.completed.contains($0.id) }
        if let question = moment.findings([.openQuestion]).first { return "Get an answer: \(question.description)" }
        if let item = open.first { return "Follow up: \(item.description)" }
        if let decision = moment.findings([.decision]).first { return "Share the decision: \(decision.description)" }
        return "Review what was said"
    }

    @ViewBuilder private var followUps: some View {
        let items = store.followUps.sorted { !$0.moment.completed.contains($0.finding.id) && $1.moment.completed.contains($1.finding.id) }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Your follow-ups").font(.title3.bold())
                    Spacer()
                    let open = items.filter { !$0.moment.completed.contains($0.finding.id) }.count
                    if open > 0 { Text("\(open) open").font(.subheadline).foregroundStyle(.secondary) }
                }
                ForEach(Array(items.prefix(6).enumerated()), id: \.offset) { _, entry in
                    FollowUpRow(store: store, moment: entry.moment, finding: entry.finding)
                }
            }
        }
    }

    @ViewBuilder private var recent: some View {
        if store.moments.count > 1 {
            VStack(alignment: .leading, spacing: 10) {
                Text("Earlier").font(.title3.bold())
                ForEach(store.moments.dropFirst().prefix(5)) { moment in
                    MomentRow(moment: moment)
                }
            }
        }
    }
}

struct FollowUpRow: View {
    @ObservedObject var store: DemoStore
    let moment: Moment
    let finding: Finding

    var body: some View {
        let done = moment.completed.contains(finding.id)
        HStack(spacing: 14) {
            Button { withAnimation { store.toggle(finding, in: moment) } } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(done ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "Mark as not done" : "Mark as done")
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.description).strikethrough(done).foregroundStyle(done ? .secondary : .primary)
                HStack(spacing: 6) {
                    Text(finding.kind == .commitment ? "Promise" : "Action")
                    if let due = finding.dueText { Text("· \(due)") }
                    if finding.status == .uncertain { Text("· if conditions are met") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if finding.ownerSpeakerId != nil {
                Avatar(name: moment.name(finding.ownerSpeakerId), color: DemoStyle.color(for: finding.ownerSpeakerId, in: moment), size: 30)
            }
        }
        .padding(.vertical, 8)
    }
}

struct MomentRow: View {
    let moment: Moment
    var body: some View {
        NavigationLink(value: moment.id) {
            HStack(spacing: 12) {
                Avatar(name: moment.speakers.first.map { moment.name($0) } ?? "?", color: DemoStyle.color(for: moment.speakers.first, in: moment), size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(moment.title).font(.body.weight(.medium)).lineLimit(1)
                    Text("\(moment.speakers.count) \(moment.speakers.count == 1 ? "person" : "people") · \(moment.findings.count) key points")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(moment.createdAt.formatted(date: .omitted, time: .shortened)).font(.subheadline)
                    Text(DemoStyle.duration(moment.durationMs)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Moments list

struct MomentsList: View {
    @ObservedObject var store: DemoStore

    var body: some View {
        List {
            if store.moments.isEmpty {
                ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Tap the record button to capture one."))
                    .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.day) { group in
                Section(group.day.formatted(.dateTime.weekday(.wide).day().month())) {
                    ForEach(group.moments) { moment in
                        NavigationLink(value: moment.id) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(moment.title).font(.body.weight(.medium))
                                Text("\(moment.createdAt.formatted(date: .omitted, time: .shortened)) · \(DemoStyle.duration(moment.durationMs)) · \(moment.findings.count) key points")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { store.delete(moment) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Moments")
    }

    private var groups: [(day: Date, moments: [Moment])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: store.moments) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
    }
}

// MARK: - Recording

struct RecordSheet: View {
    @ObservedObject var store: DemoStore
    @StateObject private var recorder = DemoRecorder()
    @Environment(\.dismiss) private var dismiss
    @State private var people = 0   // 0 = work it out

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                Text(timeText(recorder.elapsed))
                    .font(.system(size: 64, weight: .light, design: .rounded).monospacedDigit())
                levelBars
                    .frame(height: 70)
                    .padding(.horizontal)
                Text(recorder.isRecording
                     ? "Listening… Put the phone between the speakers."
                     : "Records up to 60 minutes, even with the screen locked. Everything stays on this iPhone.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                VStack(spacing: 8) {
                    Text("How many people are talking?").font(.footnote).foregroundStyle(.secondary)
                    Picker("People", selection: $people) {
                        Text("Not sure").tag(0)
                        Text("2").tag(2)
                        Text("3").tag(3)
                        Text("4").tag(4)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, 32)
                Spacer()
                Button {
                    if recorder.isRecording { finish() } else { Task { await recorder.start() } }
                } label: {
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.4), lineWidth: 5).frame(width: 84, height: 84)
                        RoundedRectangle(cornerRadius: recorder.isRecording ? 8 : 34, style: .continuous)
                            .fill(.red)
                            .frame(width: recorder.isRecording ? 34 : 68, height: recorder.isRecording ? 34 : 68)
                            .animation(.spring(duration: 0.3), value: recorder.isRecording)
                    }
                }
                .accessibilityLabel(recorder.isRecording ? "Stop and analyse" : "Start recording")
                Text(recorder.isRecording ? "Tap to stop and analyse" : "Tap to start")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.bottom, 12)
            }
            .navigationTitle("New conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { recorder.discard(); dismiss() }
                }
            }
            .alert("Recording", isPresented: Binding(get: { recorder.error != nil }, set: { if !$0 { recorder.error = nil } })) {
                Button("OK") { recorder.error = nil }
            } message: { Text(recorder.error ?? "") }
            .onChange(of: recorder.autoStopped) { _, url in
                if let url { analyse(url) }
            }
            .interactiveDismissDisabled(recorder.isRecording)
        }
    }

    private var levelBars: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(recorder.levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(recorder.isRecording ? Color.red : Color.secondary.opacity(0.4))
                    .frame(width: 4, height: max(4, CGFloat(level) * 70))
            }
        }
        .animation(.linear(duration: 0.08), value: recorder.levels)
    }

    private func finish() {
        guard let url = recorder.stop() else {
            recorder.error = "That was too short to analyse."
            return
        }
        analyse(url)
    }

    private func analyse(_ url: URL) {
        dismiss()
        store.analyzeAudio(at: url, source: .recording, expectedSpeakers: people == 0 ? nil : people)
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Processing

struct ProcessingView: View {
    @ObservedObject var store: DemoStore

    private var steps: [(String, String)] {
        [("Listening back", "ear"), ("Writing the transcript", "text.quote"),
         ("Working out who spoke", "person.2.wave.2"), ("Finding decisions and follow-ups", "sparkles")]
    }

    var body: some View {
        VStack(spacing: 30) {
            Spacer()
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 130, height: 130)
                Image(systemName: "sparkles").font(.system(size: 46)).foregroundStyle(Color.accentColor)
                    .symbolEffect(.pulse)
            }
            VStack(spacing: 6) {
                Text("Analysing on your iPhone").font(.title2.bold())
                if let started = store.processing?.started {
                    Text(started, style: .timer).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    if store.processing?.hasAudio == true || index == 3 {
                        row(index: index, title: step.0, icon: step.1)
                    }
                }
            }
            .padding(22)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 24)
            Text("Nothing is uploaded. A short conversation takes one to two minutes; a long meeting can take much longer. Keep the app open.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40)
            Spacer()
            Button("Cancel", role: .cancel) { store.cancel() }.padding(.bottom)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func row(index: Int, title: String, icon: String) -> some View {
        let current = store.processing?.step ?? 0
        return HStack(spacing: 14) {
            Group {
                if index < current { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                else if index == current { ProgressView() }
                else { Image(systemName: icon).foregroundStyle(.secondary) }
            }
            .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(index > current ? .secondary : .primary)
                if index == current, index == 3, let detail = store.processing?.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Setup

struct SetupProgress: View {
    let text: String
    var body: some View {
        VStack(spacing: 18) {
            ProgressView().controlSize(.large)
            Text(text).font(.headline)
            Text("One-time setup of the on-device AI. This can take a minute.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(40)
    }
}

struct SetupMissing: View {
    @ObservedObject var store: DemoStore
    let language: Bool
    let speech: Bool
    @State private var picking: Picking?
    @State private var developerTools = false
    enum Picking: Identifiable { case language, speech; var id: Self { self } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "lock.iphone").font(.largeTitle).foregroundStyle(Color.accentColor)
                        Text("Almost ready").font(.title.bold())
                        Text("Incarnate runs its AI models on this iPhone, so they need to be on the phone first. The install script copies them automatically; if you see this, add the missing ones from Files.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
                Section("On-device models") {
                    status("Language model (Qwen3)", ready: !language, action: "Add…") { picking = .language }
                    status("Speech and speaker models", ready: !speech, action: "Add folder…") { picking = .speech }
                }
                if !language {
                    Section {
                        Text("Files › On My iPhone › Incarnate: choose qwen3-4b-instruct-2507-q4_k_m.gguf (or the 1.7B file).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("Check again") { Task { await store.prepareModels() } }
                    Button("Developer tools") { developerTools = true }
                }
            }
            .navigationTitle("Setup")
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                          allowedContentTypes: picking == .speech ? [.folder] : [.item]) { result in
                guard case .success(let url) = result else { return }
                if picking == .speech { store.importSpeechModels(url) } else { store.importLanguageModel(url) }
                picking = nil
            }
            .fullScreenCover(isPresented: $developerTools) { DeveloperTools() }
            .overlay { if store.processing != nil { ProcessingView(store: store) } }
        }
    }

    private func status(_ title: String, ready: Bool, action: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(ready ? .green : .orange)
            Text(title)
            Spacer()
            if !ready { Button(action, action: perform) }
        }
    }
}

// MARK: - Settings

struct DemoSettings: View {
    @ObservedObject var store: DemoStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var developerTools = false
    @State private var addingSpeech = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Model", selection: $store.preference) {
                        ForEach(DemoStore.ModelPreference.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("In use", value: store.chosenVariant?.name ?? "None installed")
                } header: { Text("Language model") } footer: {
                    Text("Automatic uses Qwen3 4B when the phone has enough free memory, otherwise the smaller model.")
                }
                Section("On this iPhone") {
                    LabeledContent("Speech models", value: store.speechReady ? "Ready" : "Missing")
                    if !store.speechReady {
                        Button("Add the AudioModels folder from Files…") { addingSpeech = true }
                        Text("The install script copies it to Files › On My iPhone › Incarnate › AudioModels; it is picked up automatically on the next launch.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent("Language models", value: store.installed.map(\.name).sorted().joined(separator: ", ").nilIfEmpty ?? "Missing")
                    Label("Conversations are analysed and stored only on this iPhone. Nothing is uploaded.", systemImage: "lock.shield")
                        .font(.footnote)
                }
                Section {
                    Button("Delete all conversations", role: .destructive) { confirmDelete = true }
                        .disabled(store.moments.isEmpty)
                }
                Section {
                    Button("Developer tools") { developerTools = true }
                } footer: { Text("The diagnostic workbench and self-test used by the engineering team.") }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Delete all conversations and recordings?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { store.deleteAll() }
            }
            .fullScreenCover(isPresented: $developerTools) { DeveloperTools() }
            .fileImporter(isPresented: $addingSpeech, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { store.importSpeechModels(url); dismiss() }
            }
        }
    }
}

/// The original diagnostic workbench, kept reachable for the engineering team.
struct DeveloperTools: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Workbench()
            .safeAreaInset(edge: .top) {
                HStack {
                    Text("Developer tools").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Close") { dismiss() }.font(.footnote.weight(.semibold))
                }
                .padding(.horizontal).padding(.vertical, 6)
                .background(.bar)
            }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
