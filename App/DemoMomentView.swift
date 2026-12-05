import ConversationCore
import SwiftUI
import UIKit

/// One analysed conversation: who spoke, key points with their evidence, how it went, transcript.
struct MomentView: View {
    @ObservedObject var store: DemoStore
    let momentID: UUID
    @StateObject private var player = DemoPlayer()
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: String?
    @State private var newName = ""
    @State private var editingTitle = false
    @State private var showTranscript = false
    @State private var expanded: Set<String> = []
    @State private var confirmDelete = false
    @State private var exactWords = false
    @State private var phraseLength = 1
    @State private var wordSpeaker: String?

    private var moment: Moment? { store.moments.first { $0.id == momentID } }

    var body: some View {
        Group {
            if let moment {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header(moment)
                        people(moment)
                        keyPoints(moment)
                        howItWent(moment)
                        frequentWords(moment)
                        transcript(moment)
                        footer(moment)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 30)
                }
                .background(Color(.systemGroupedBackground))
                .toolbar { toolbar(moment) }
                .alert("Name this person", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                    TextField("Name", text: $newName)
                    Button("Save") { if let speaker = renaming { store.rename(speaker, to: newName, in: moment) }; renaming = nil }
                    Button("Cancel", role: .cancel) { renaming = nil }
                }
                .alert("Rename conversation", isPresented: $editingTitle) {
                    TextField("Title", text: $newName)
                    Button("Save") { store.retitle(moment, newName) }
                    Button("Cancel", role: .cancel) {}
                }
                .confirmationDialog("Delete this conversation and its recording?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { store.delete(moment); dismiss() }
                }
            } else {
                ContentUnavailableView("Conversation deleted", systemImage: "trash")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player.stop() }
    }

    // MARK: Sections

    private func header(_ moment: Moment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(moment.title).font(.title.bold())
                .onTapGesture { newName = moment.title; editingTitle = true }
            HStack(spacing: 6) {
                Image(systemName: moment.source == .recording ? "mic.fill" : moment.source == .file ? "waveform" : "text.bubble")
                Text(moment.createdAt.formatted(date: .abbreviated, time: .shortened))
                if let duration = moment.durationMs { Text("· \(DemoStyle.duration(duration))") }
            }
            .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func people(_ moment: Moment) -> some View {
        if !moment.speakers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Who spoke", detail: "Tap to name")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(moment.speakers, id: \.self) { speaker in
                            Button {
                                newName = moment.speakerNames[speaker] ?? ""
                                renaming = speaker
                            } label: {
                                HStack(spacing: 10) {
                                    Avatar(name: moment.name(speaker), color: DemoStyle.color(for: speaker, in: moment), size: 36)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(moment.name(speaker)).font(.subheadline.weight(.semibold))
                                        if let share = metric("Talk share", speaker, moment) {
                                            Text("\(Int(share.rounded()))% of the talking").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 10).padding(.horizontal, 12)
                                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                balanceBar(moment)
            }
        }
    }

    @ViewBuilder private func balanceBar(_ moment: Moment) -> some View {
        let shares = moment.speakers.compactMap { speaker in metric("Talk share", speaker, moment).map { (speaker, $0) } }
        if shares.count > 1 {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(Array(shares.enumerated()), id: \.offset) { _, entry in
                        DemoStyle.color(for: entry.0, in: moment)
                            .frame(width: max(4, geometry.size.width * entry.1 / 100 - 2))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)
        }
    }

    private func keyPoints(_ moment: Moment) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let outstanding = moment.findings.count - moment.closedFindings.count
            sectionTitle("Key points", detail: outstanding == 0 ? nil : "\(outstanding)")
            if outstanding == 0 {
                Text(moment.findings.isEmpty ? "No decisions, follow-ups or open questions were found in this conversation."
                                             : "Nothing was left open: everything raised was settled during the conversation.")
                    .foregroundStyle(.secondary).card()
            }
            group(moment, "Decisions", "checkmark.seal.fill", .green, [.decision])
            group(moment, "Follow-ups", "arrow.turn.down.right", .blue, [.actionItem, .commitment])
            group(moment, "Open questions", "questionmark.bubble.fill", .orange, [.openQuestion])
            group(moment, "Goals", "target", .purple, [.objective])
            if !moment.closedFindings.isEmpty {
                DisclosureGroup("Settled during the conversation (\(moment.closedFindings.count))") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(moment.closedFindings.enumerated()), id: \.offset) { index, finding in
                            if index > 0 { Divider().padding(.vertical, 8) }
                            item(finding, moment, followUp: false)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline)
                .card()
            }
        }
    }

    @ViewBuilder private func group(_ moment: Moment, _ title: String, _ icon: String, _ color: Color, _ kinds: Set<FindingKind>) -> some View {
        let items = moment.findings(kinds)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Label(title, systemImage: icon).font(.headline).foregroundStyle(color).padding(.bottom, 6)
                ForEach(Array(items.enumerated()), id: \.offset) { index, finding in
                    if index > 0 { Divider().padding(.vertical, 8) }
                    item(finding, moment, followUp: kinds.contains(.actionItem))
                }
            }
            .card()
        }
    }

    private func item(_ finding: Finding, _ moment: Moment, followUp: Bool) -> some View {
        let done = moment.completed.contains(finding.id)
        let open = expanded.contains(finding.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if followUp {
                    Button { withAnimation { store.toggle(finding, in: moment) } } label: {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundStyle(done ? Color.green : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(done ? "Mark as not done" : "Mark as done")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(finding.description).strikethrough(done).foregroundStyle(done ? .secondary : .primary)
                    HStack(spacing: 6) {
                        if finding.ownerSpeakerId != nil {
                            Avatar(name: moment.name(finding.ownerSpeakerId), color: DemoStyle.color(for: finding.ownerSpeakerId, in: moment), size: 20)
                            Text(moment.name(finding.ownerSpeakerId))
                        }
                        if finding.kind == .commitment { pill("Promise", .blue) }
                        if let due = finding.dueText { pill(due, .gray) }
                        if finding.status == .uncertain { pill("Conditional", .orange) }
                        if finding.status == .superseded { pill("Changed later", .gray) }
                        if finding.status == .resolved {
                            pill(finding.kind == .openQuestion ? "Answered" : "Done in the meeting", .green)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { withAnimation { if open { expanded.remove(finding.id) } else { expanded.insert(finding.id) } } } label: {
                    Image(systemName: "quote.bubble").foregroundStyle(open ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Hide what was said" : "Show what was said")
            }
            if open {
                ForEach(finding.evidence, id: \.self) { evidence in
                    quote(evidence, moment)
                }
            }
        }
    }

    private func quote(_ evidence: Evidence, _ moment: Moment) -> some View {
        let segment = moment.conversation.segments.first { $0.id == evidence.segmentId }
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(DemoStyle.color(for: segment?.speakerId, in: moment)).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text("“\(evidence.quote)”").italic()
                Text(moment.name(segment?.speakerId)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            playButton(segment, moment)
        }
        .padding(.leading, 4)
    }

    @ViewBuilder private func playButton(_ segment: Segment?, _ moment: Moment) -> some View {
        if let segment { playButton(id: segment.id, startMs: segment.startMs, endMs: segment.endMs, moment) }
    }

    @ViewBuilder private func playButton(id: String, startMs: Int?, endMs: Int?, _ moment: Moment) -> some View {
        if let start = startMs, let url = store.audioURL(for: moment) {
            Button { player.play(url, from: start, to: endMs, segment: id) } label: {
                Image(systemName: player.playingSegment == id ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title2).foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playingSegment == id ? "Stop" : "Play this moment")
        }
    }

    @ViewBuilder private func howItWent(_ moment: Moment) -> some View {
        if let behavior = moment.behavior, moment.source != .sample {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("How it went", detail: "Estimates")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    let pace = overallPace(moment)
                    tile("Pace", "speedometer", pace.map { "\(Int($0.rounded()))" } ?? "–", "words/min",
                         pace.map { $0 < 110 ? "Unhurried" : $0 <= 170 ? "Comfortable" : "Fast" } ?? "Not enough speech")
                    let pauses = behavior.events.filter { $0.type == "long_pause" && !$0.qualityFlags.contains("other_speaker_active") }.count
                    tile("Long pauses", "pause.circle", "\(pauses)", pauses == 1 ? "pause" : "pauses",
                         "Silences over \(behavior.longPauseMs / 1_000) s")
                    let interruptions = behavior.events.filter { $0.type == "interruption" }.count
                    tile("Interruptions", "arrow.left.arrow.right", "\(interruptions)", "",
                         interruptions == 0 ? "Everyone got to finish" : "Talking over each other")
                    let fillers = behavior.metrics.first { $0.name == "Filler candidates" }?.value
                    tile("Filler words", "ellipsis.bubble", fillers.map { String(format: "%.1f", $0) } ?? "–", "per 100 words",
                         "um, uh, like… (may be under-counted)")
                }
            }
        }
    }

    /// Readable speaker turns (rows of one person merged, punctuation tidied) by default; "Exact words"
    /// shows the raw rows, which are what disfluency and filler counts use.
    private func transcript(_ moment: Moment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation { showTranscript.toggle() } } label: {
                HStack {
                    Text("Transcript").font(.title3.bold())
                    Spacer()
                    Image(systemName: showTranscript ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if showTranscript {
                Picker("Transcript", selection: $exactWords) {
                    Text("Readable").tag(false)
                    Text("Exact words").tag(true)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 14) {
                    if exactWords {
                        ForEach(moment.conversation.segments) { segment in
                            transcriptRow(speaker: segment.speakerId, startMs: segment.startMs, text: segment.rawText, moment: moment) {
                                playButton(segment, moment)
                            }
                        }
                    } else {
                        ForEach(TranscriptFormatting.turns(moment.conversation)) { turn in
                            transcriptRow(speaker: turn.speakerId, startMs: turn.startMs, text: turn.text, moment: moment) {
                                playButton(id: turn.id, startMs: turn.startMs, endMs: turn.endMs, moment)
                            }
                        }
                    }
                }
                .card()
            }
        }
    }

    private func transcriptRow<Trailing: View>(speaker: String?, startMs: Int?, text: String, moment: Moment,
                                               @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Avatar(name: moment.name(speaker), color: DemoStyle.color(for: speaker, in: moment), size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(moment.name(speaker)).font(.caption.weight(.semibold))
                    if let startMs {
                        Text(String(format: "%d:%02d", startMs / 60_000, startMs / 1_000 % 60))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text(text).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            trailing()
        }
    }

    /// The person's most frequent words or phrases, punctuation removed and function words hidden.
    @ViewBuilder private func frequentWords(_ moment: Moment) -> some View {
        let entries = WordFrequency.counts(moment.conversation, length: phraseLength, speaker: wordSpeaker,
                                           hideCommon: true, minimumCount: 2, limit: 8)
        if !moment.conversation.segments.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Most used words", detail: nil)
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Length", selection: $phraseLength) {
                        Text("Words").tag(1)
                        Text("Phrases").tag(2)
                        Text("3 words").tag(3)
                    }
                    .pickerStyle(.segmented)
                    if moment.speakers.count > 1 {
                        Picker("Person", selection: $wordSpeaker) {
                            Text("Everyone").tag(nil as String?)
                            ForEach(moment.speakers, id: \.self) { Text(moment.name($0)).tag(Optional($0)) }
                        }
                    }
                    if entries.isEmpty {
                        Text("Nothing was said at least twice.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        HStack(spacing: 10) {
                            Text(entry.phrase).frame(width: 120, alignment: .leading).lineLimit(1)
                            ProgressView(value: Double(entry.count), total: Double(entries.first?.count ?? 1))
                                .tint(.accentColor)
                            Text("\(entry.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .card()
            }
        }
    }

    private func footer(_ moment: Moment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Analysed on this iPhone in \(Int(moment.processingSeconds.rounded())) s\(moment.model.map { " with \($0)" } ?? ""). Nothing was uploaded.",
                  systemImage: "lock.shield")
            Text("Build \(BuildInfo.summary)")
            if !moment.notes.isEmpty {
                DisclosureGroup("Processing notes") {
                    ForEach(moment.notes, id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
    }

    @ToolbarContentBuilder private func toolbar(_ moment: Moment) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            ShareLink(item: moment.summary) { Image(systemName: "square.and.arrow.up") }
            Menu {
                Button("Rename", systemImage: "pencil") { newName = moment.title; editingTitle = true }
                Button("Analyze again", systemImage: "arrow.clockwise") { store.reanalyze(moment) }
                    .disabled(store.isBusy)
                if let audio = store.audioURL(for: moment) {
                    ShareLink(item: audio) { Label("Export audio", systemImage: "waveform") }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
            } label: { Image(systemName: "ellipsis.circle") }
        }
    }

    // MARK: Helpers

    private func sectionTitle(_ title: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold())
            Spacer()
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private func pill(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func tile(_ title: String, _ icon: String, _ value: String, _ unit: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 34, weight: .bold, design: .rounded))
                Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func metric(_ name: String, _ speaker: String, _ moment: Moment) -> Double? {
        moment.behavior?.metrics.first { $0.name == name && $0.speakerId == speaker }?.value
    }

    /// Words per minute across speakers, weighted by each speaker's talk time.
    private func overallPace(_ moment: Moment) -> Double? {
        var words = 0.0, minutes = 0.0
        for speaker in moment.speakers {
            guard let pace = metric("Pace", speaker, moment), let talk = metric("Talk time", speaker, moment), talk > 0 else { continue }
            words += pace * talk / 60_000
            minutes += talk / 60_000
        }
        return minutes > 0.1 ? words / minutes : nil
    }
}
