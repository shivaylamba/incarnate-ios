import Foundation

/// Closes loops that the conversation itself closed (team feedback, 4 Dec 2026): a promise or request
/// done later in the same meeting is not outstanding, and a question answered later is not open.
///
/// The model is asked to set `resolved` itself; these checks catch the cases it misses, conservatively:
/// - **Done:** a later row (by the owner, or anyone when there is no owner) that says "done"/"finished"
///   within three rows of the commitment, or that uses the action's own verb in the past tense together
///   with one of its object words ("I just sent the deck" for "Send the deck to Priya").
/// - **Answered:** a later statement by another speaker that shares a content word with the question and
///   has the shape of an answer for its type (a time for "when", a yes/no for yes-no questions, a person
///   for "who", a number for "how many"), or shares two or more content words.
/// Closed items keep their evidence and gain the closing row, so the UI can show what closed them.
///
/// The reverse check also runs: a promise or request the model marked `resolved` stays open unless some
/// later row reports it done. Small models close "Sure, I'll add them tonight" or "Will do" as if the
/// work were finished (measured on LoopsRegressionGold, d01 and d04).
public enum LoopReconciliation {
    public static let closedMarker = "closed in conversation"
    public static let reopenedMarker = "kept open: nothing later reports it done"

    public static func reconcile(_ findings: [Finding], segments: [Segment]) -> [Finding] {
        let index = Dictionary(segments.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let reconciled: [Finding] = findings.map { finding in
            var finding = finding
            if finding.status == .resolved, finding.kind == .commitment || finding.kind == .actionItem,
               finding.validation != closedMarker, isPromiseOrRequest(finding, segments: segments, index: index),
               !completionReported(finding, segments: segments, index: index) {
                finding = Finding(kind: finding.kind, description: finding.description, ownerSpeakerId: finding.ownerSpeakerId,
                                  dueText: finding.dueText, status: .open, evidence: finding.evidence)
                finding.validation = reopenedMarker
            }
            guard finding.status == .open || finding.status == .uncertain else { return finding }
            let rows = finding.evidence.compactMap { index[$0.segmentId] }
            guard let last = rows.max(), last + 1 < segments.count else { return finding }
            let later = segments[(last + 1)...]
            switch finding.kind {
            case .commitment, .actionItem:
                if let row = completion(of: finding, in: later, firstRow: last + 1) { return closed(finding, by: row) }
                // A request the owner turns down in their next reply ("I'd rather not take that on") is not pending.
                if finding.kind == .actionItem, let owner = finding.ownerSpeakerId,
                   let reply = later.first(where: { $0.speakerId == owner }), SemanticPipeline.isRefusal(reply.rawText) {
                    return closed(finding, by: reply, status: .superseded)
                }
            case .openQuestion:
                let askers = Set(rows.map { segments[$0].speakerId })
                let question = finding.evidence.map(\.quote).joined(separator: " ") + " " + finding.description
                if let row = later.first(where: { answers(question, $0, askers: askers) }) { return closed(finding, by: row) }
            case .decision, .objective:
                break
            }
            return finding
        }
        return supersedingDecisions(reconciled, index: index, segments: segments)
    }

    static let changeMarkers = ["instead", "change of plan", "rather than", "not going with", "switch to", "switching to",
                                "changed our mind", "scrap that", "no longer"]

    /// An open decision replaced by a later one about the same thing ("Launch the pilot in Berlin first" ...
    /// "change of plan, we'll launch the pilot in Lisbon instead"). Within one chunk the model marks this
    /// itself; across chunks it cannot see the earlier decision, so it is done here.
    static func supersedingDecisions(_ findings: [Finding], index: [String: Int], segments: [Segment]) -> [Finding] {
        func rows(_ f: Finding) -> [Int] { f.evidence.compactMap { index[$0.segmentId] } }
        func content(_ text: String) -> Set<String> {
            Set(WordFrequency.words(text).filter { !WordFrequency.commonWords.contains($0) && $0.count > 2 })
        }
        return findings.map { earlier in
            guard earlier.kind == .decision, earlier.status.isSurfaced, let end = rows(earlier).max() else { return earlier }
            let earlierWords = content(earlier.description + " " + earlier.evidence.map(\.quote).joined(separator: " "))
            let replacement = findings.first { later in
                guard later.kind == .decision, later.status.isSurfaced, let start = rows(later).min(), start > end else { return false }
                let text = (later.description + " " + later.evidence.map(\.quote).joined(separator: " ")).lowercased()
                return changeMarkers.contains { text.contains($0) } && earlierWords.intersection(content(text)).count >= 2
            }
            guard let replacement, let first = rows(replacement).min() else { return earlier }
            return closed(earlier, by: segments[first], status: .superseded)
        }
    }

    static func closed(_ finding: Finding, by row: Segment, status: FindingStatus = .resolved) -> Finding {
        var evidence = finding.evidence
        let quote = row.rawText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !evidence.contains(where: { $0.segmentId == row.id }) { evidence.append(Evidence(segmentId: row.id, quote: quote)) }
        var copy = Finding(kind: finding.kind, description: finding.description, ownerSpeakerId: finding.ownerSpeakerId,
                           dueText: finding.dueText, status: status, evidence: evidence)
        copy.validation = closedMarker
        return copy
    }

    // MARK: Done

    static let promiseMarkers: Set<String> = ["will", "i'll", "we'll", "she'll", "he'll", "they'll", "you'll", "gonna",
                                              "please", "let", "can", "could", "would", "going", "shall", "tomorrow", "tonight", "later"]

    /// Only an owned promise or request can be "kept open": a cited row must say "I'll", "will", "please", ….
    /// A handover ("Marketing will own it", no owner) or an agreement ("Fine by me, Contoso it is") is left as
    /// the model labelled it (measured on HeldOutGold t00 and t07).
    static func isPromiseOrRequest(_ finding: Finding, segments: [Segment], index: [String: Int]) -> Bool {
        guard finding.ownerSpeakerId != nil else { return false }
        return finding.evidence.contains { evidence in
            let text = index[evidence.segmentId].map { segments[$0].rawText } ?? evidence.quote
            return !promiseMarkers.isDisjoint(with: WordFrequency.words(text))
        }
    }

    /// Whether a row after the first cited one says the work happened: the done check used for open items,
    /// or any statement (not a question, not another promise or request) about the same object.
    static func completionReported(_ finding: Finding, segments: [Segment], index: [String: Int]) -> Bool {
        guard let first = finding.evidence.compactMap({ index[$0.segmentId] }).min(), first + 1 < segments.count else { return false }
        let later = segments[(first + 1)...]
        if completion(of: finding, in: later, firstRow: first + 1) != nil { return true }
        let owner = finding.ownerSpeakerId?.lowercased()
        let content = Set(WordFrequency.words(finding.description).filter {
            $0 != owner && !WordFrequency.commonWords.contains($0) && $0.count > 2 && !promiseMarkers.contains($0)
                && !["committed", "commit", "promised", "offered", "agreed", "asked"].contains($0)
        })
        return later.contains { row in
            let words = WordFrequency.words(row.rawText)
            return !SemanticPipeline.isQuestion(row.rawText) && promiseMarkers.isDisjoint(with: words)
                && !content.isDisjoint(with: words)
        }
    }

    static let doneCues: [String] = ["done", "all done", "finished", "completed", "taken care of", "sorted", "it's in",
                                     "that's in", "already did", "just did", "shared", "sent"]
    /// Past tense of common action verbs (regular verbs add "ed").
    static let irregularPast: [String: [String]] = [
        "send": ["sent"], "make": ["made"], "write": ["wrote", "written"], "buy": ["bought"], "pay": ["paid"],
        "do": ["did", "done"], "find": ["found"], "get": ["got", "gotten"], "give": ["gave", "given"],
        "take": ["took", "taken"], "tell": ["told"], "bring": ["brought"], "put": ["put"], "read": ["read"],
        "run": ["ran"], "set": ["set"], "put together": ["put together"], "draw": ["drew", "drawn"],
        "build": ["built"], "send over": ["sent"], "forward": ["forwarded"], "share": ["shared"], "book": ["booked"],
    ]

    static func pastForms(_ verb: String) -> [String] {
        if let forms = irregularPast[verb] { return forms }
        if verb.hasSuffix("e") { return [verb + "d"] }
        if verb.hasSuffix("y"), let last = verb.dropLast().last, !"aeiou".contains(last) { return [verb.dropLast() + "ied"] }
        return [verb + "ed"]
    }

    static func completion(of finding: Finding, in later: ArraySlice<Segment>, firstRow: Int) -> Segment? {
        // Descriptions come as "Send the deck" or "Asha will send the deck": skip the owner and modal verbs.
        let owner = finding.ownerSpeakerId?.lowercased()
        let skip: Set<String> = ["will", "to", "should", "must", "need", "needs", "can", "would", "is", "going", "promised", "promises"]
        let descriptionWords = WordFrequency.words(finding.description).drop { $0 == owner || skip.contains($0) }
        guard let verb = descriptionWords.first else { return nil }
        let objectWords = Set(descriptionWords.dropFirst().filter { !WordFrequency.commonWords.contains($0) && $0.count > 2 })
        let cueWords: Set<String> = ["done", "finished", "completed", "sorted", "shared", "sent", "already", "just", "now",
                                     "chat", "taken", "care", "it's", "that's", "all"]
        // A bare "done" says nothing about which task it closes, so it counts only as the owner's next
        // utterance (or the one after a short acknowledgement such as "Sure, one second").
        var ownerUtterances = 0
        var cueStillApplies = true
        for row in later {
            if let owner = finding.ownerSpeakerId, let speaker = row.speakerId, speaker != owner { continue }
            ownerUtterances += 1
            let text = row.rawText.lowercased()
            let words = WordFrequency.words(text)
            if SemanticPipeline.isQuestion(row.rawText) || SemanticPipeline.isRefusal(row.rawText) {
                cueStillApplies = false
                continue
            }
            let pastVerb = pastForms(verb).contains { form in words.contains(form) }
            if pastVerb && !objectWords.isDisjoint(with: words) { return row }
            let cue = doneCues.contains { cue in cue.contains(" ") ? text.contains(cue) : words.contains(cue) }
            // A "done" that names some other object ("Done, I just sent the deck") is about another task.
            let otherObjects = words.filter { !WordFrequency.commonWords.contains($0) && $0.count > 2 && !cueWords.contains($0)
                && !objectWords.contains($0) && !pastForms(verb).contains($0) }
            let aboutThis = otherObjects.isEmpty || !objectWords.isDisjoint(with: words)
            if cueStillApplies && ownerUtterances <= 2 && cue && aboutThis && words.count <= 12
                && !words.contains("will") && !words.contains("i'll") { return row }
            // Only a short acknowledgement keeps the next utterance eligible.
            if words.count > 4 || ownerUtterances >= 2 { cueStillApplies = false }
        }
        return nil
    }

    // MARK: Answered

    static let questionWords: Set<String> = ["who", "what", "when", "where", "why", "how", "which", "whose", "do", "does",
                                             "did", "is", "are", "was", "were", "can", "could", "should", "would", "will", "have", "has"]
    static let timeWords: Set<String> = ["today", "tomorrow", "tonight", "yesterday", "monday", "tuesday", "wednesday", "thursday",
                                         "friday", "saturday", "sunday", "week", "month", "morning", "afternoon", "evening",
                                         "noon", "am", "pm", "o'clock", "january", "february", "march", "april", "may", "june",
                                         "july", "august", "september", "october", "november", "december"]

    static func answers(_ question: String, _ row: Segment, askers: Set<String?>) -> Bool {
        guard !askers.contains(row.speakerId), !SemanticPipeline.isQuestion(row.rawText) else { return false }
        let q = WordFrequency.words(question)
        let a = WordFrequency.words(row.rawText)
        let content = Set(q.filter { !questionWords.contains($0) && !WordFrequency.commonWords.contains($0) && $0.count > 2 })
        let shared = content.intersection(a)
        guard !shared.isEmpty else { return false }
        if shared.count >= 2 { return true }
        let first = q.first ?? ""
        switch first {
        case "when": return a.contains(where: { timeWords.contains($0) || Int($0) != nil })
        case "how": return a.contains(where: { Int($0) != nil }) || ["yes", "no"].contains(a.first ?? "")
        case "who": return a.contains(where: { ["i", "i'll", "i'm", "me", "she", "he", "they", "we"].contains($0) })
                        || row.rawText.split(separator: " ").dropFirst().contains { $0.first?.isUppercase == true }
        case "where": return a.contains(where: { ["in", "at", "on", "room", "office", "online"].contains($0) })
        default:
            // Yes/no questions: an explicit yes/no or confirmation.
            return ["yes", "yeah", "yep", "no", "nope", "confirmed", "approved", "correct"].contains { a.contains($0) }
        }
    }
}

extension FindingStatus {
    /// Open loops shown as outstanding: still open, or open under a condition.
    public var isSurfaced: Bool { self == .open || self == .uncertain }
}

extension SemanticReport {
    /// Items still outstanding at the end of the conversation.
    public var surfaced: [Finding] { findings.filter { $0.status.isSurfaced } }
    /// Items done, answered or replaced during the conversation.
    public var closed: [Finding] { findings.filter { !$0.status.isSurfaced } }
}
