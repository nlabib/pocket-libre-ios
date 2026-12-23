import Foundation
import FoundationModels

// MARK: - Summary styles (prompts ported from pocket-libre's summarize.py)

enum SummaryStyle: String, CaseIterable, Identifiable {
    case meeting, notes, call, raw
    var id: String { rawValue }

    var label: String {
        switch self {
        case .meeting: "Meeting"
        case .notes: "Voice notes"
        case .call: "Phone or video call"
        case .raw: "General"
        }
    }

    var prompt: String {
        switch self {
        case .meeting:
            """
            Summarize this meeting. Be concise and direct. Produce these sections:

            ## Summary
            2-3 sentences capturing the key discussion points and outcomes.

            ## Action Items
            Bulleted list. Format: "- [Owner]: [Task] by [Deadline if mentioned]". Only items clearly committed to.

            ## Key Decisions
            Bulleted list of decisions made. Skip this section if none.

            ## Open Questions
            Anything left unresolved. Skip this section if none.
            """
        case .notes:
            """
            These are voice notes. Extract the key ideas concisely.

            ## Key Ideas
            The main thoughts captured, in order. Use bullets.

            ## Action Items
            Any to-dos or follow-ups mentioned. Skip if none.
            """
        case .call:
            """
            Summarize this phone or video call. Be concise.

            ## Summary
            2-3 sentences on what was discussed.

            ## Action Items
            - [Owner]: [Task]

            ## Follow-ups Needed
            Anything that needs a follow-up. Skip if none.
            """
        case .raw:
            """
            Summarize this concisely. Pull out the most important information, any action items, \
            and any decisions made. Use Markdown headings (##) and bullets.
            """
        }
    }
}

// MARK: - Structured output

@Generable
struct ActionItem {
    var owner: String
    var task: String
    @Guide(description: "Deadline if one was mentioned, otherwise empty")
    var deadline: String
}

@Generable
struct RecordingInsights {
    @Guide(description: "A short, specific title for the recording, at most 8 words")
    var title: String
    @Guide(description: "Names or roles of the people involved or mentioned")
    var people: [String]
    @Guide(description: "Companies, teams or groups mentioned")
    var organizations: [String]
    @Guide(description: "Key topics, a few words each")
    var topics: [String]
    var actionItems: [ActionItem]
    var decisions: [String]
}

@Generable
struct MindMapPointDraft {
    @Guide(description: "The point itself in 2 to 7 words, specific to this conversation")
    var text: String
    @Guide(description: "One sentence saying who said or decided what, and why it matters")
    var detail: String
    @Guide(description: "The [MM:SS] time of the transcript line this comes from, or empty")
    var time: String
}

@Generable
struct MindMapBranchDraft {
    @Guide(description: "What this branch is about in 1 to 4 words. Name the actual subject, never 'Discussion', 'Overview' or 'Other'")
    var label: String
    @Guide(description: "What sort of branch it is", .anyOf(["topic", "decision", "task", "question", "feeling", "idea"]))
    var kind: String
    @Guide(description: "2 to 5 points that belong to this branch and no other; fewer only if there is nothing more to say", .count(1...5))
    var points: [MindMapPointDraft]
}

@Generable
struct MindMapDraft {
    @Guide(description: "What the recording is about, in 2 to 6 words")
    var topic: String
    @Guide(description: "One sentence that sums up the whole recording")
    var gist: String
    @Guide(description: "3 to 7 branches that don't overlap, most important first; fewer for a very short recording", .count(1...7))
    var branches: [MindMapBranchDraft]
}

@Generable
struct MindMapNotes {
    @Guide(description: "The points worth remembering from this part, in order", .count(1...12))
    var points: [MindMapPointDraft]
}

extension MindMap {
    init(_ draft: MindMapDraft) {
        self.init(topic: draft.topic, branches: draft.branches.map { branch in
            Branch(label: branch.label, kind: Kind(rawValue: branch.kind) ?? .topic,
                   points: branch.points.map { Point(text: $0.text, detail: $0.detail, time: MindMap.seconds(from: $0.time)) })
        }, gist: draft.gist)
    }
}

// MARK: - Helpers

enum TranscriptText {
    static func time(_ seconds: Double) -> String {
        let s = max(Int(seconds), 0)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// "[MM:SS] Speaker: text", one line per segment (pocket-libre's format).
    static func format(_ segments: [TranscriptSegment]) -> String {
        segments.map { "[\(time($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n")
    }

    /// The same, with Bangla in Bangla script where the model knows it: open
    /// models understand that far better than Bangla spelled in English letters.
    /// Apple's model doesn't list Bangla, so it gets the English letters.
    static func forModel(_ segments: [TranscriptSegment], _ kind: EngineKind) -> String {
        guard kind == .huggingFace else { return format(segments) }
        return segments.map { "[\(time($0.start))] \($0.speaker): \($0.original ?? $0.text)" }.joined(separator: "\n")
    }

    /// The start of every line, in seconds.
    static func lineTimes(_ transcript: String) -> [Double] {
        transcript.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return nil }
            return MindMap.seconds(from: String(line[..<end]))
        }
    }

    /// Split text on line boundaries into pieces of at most `limit` characters.
    static func chunks(_ text: String, limit: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !current.isEmpty && current.count + line.count + 1 > limit {
                out.append(current)
                current = ""
            }
            if line.count > limit {
                // A single enormous line: hard-split it.
                var rest = Substring(line)
                while rest.count > limit {
                    out.append(String(rest.prefix(limit)))
                    rest = rest.dropFirst(limit)
                }
                current = String(rest)
            } else {
                current += current.isEmpty ? String(line) : "\n" + line
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

// MARK: - Analysis steps

@MainActor
enum Analysis {
    static let summaryInstructions = """
        You turn transcripts of recorded conversations into clear, accurate notes. \
        Use only what is in the transcript. Never invent names, numbers or commitments. \
        \(languageNote) Use Markdown.
        """

    /// For conversations that switch between English and Bangla.
    static let languageNote = """
        Write in the main language of the transcript, but if any of it is Bangla, in Bangla script or \
        spelled in English letters ("ami bhalo achi"), write in English and translate the Bangla by its meaning.
        """

    /// Summarize a transcript in the chosen style. Long transcripts are
    /// summarized part by part, then the parts are combined.
    static func summarize(_ transcript: String, style: SummaryStyle, engine: AIEngine,
                          progress: (Double) -> Void) async throws -> String {
        try await summarize(transcript, style: style, engine: engine,
                            limit: engine.inputBudgetCharacters, progress: progress)
    }

    private static func summarize(_ transcript: String, style: SummaryStyle, engine: AIEngine, limit: Int,
                                  progress: (Double) -> Void) async throws -> String {
        if transcript.count <= limit {
            do {
                let answer = try await engine.respond(
                    instructions: summaryInstructions,
                    prompt: style.prompt + "\n\nTranscript:\n" + transcript)
                progress(1)
                return answer
            } catch AIError.generation(let why) where why.contains("too long") && limit > 4_000 {
                return try await summarize(transcript, style: style, engine: engine, limit: limit / 2,
                                           progress: progress)
            }
        }

        // Map: notes for each part, carrying the previous part's notes for continuity.
        let parts = TranscriptText.chunks(transcript, limit: limit)
        var notes: [String] = []
        for (index, part) in parts.enumerated() {
            var prompt = """
                This is part \(index + 1) of \(parts.count) of a recording's transcript. \
                Write compact bullet-point notes of what was said in this part: main points, \
                decisions, action items with owners, open questions. Keep timestamps for key moments.
                """
            if let previous = notes.last {
                prompt += "\n\nNotes from the previous part, for context only:\n" + previous.prefix(1_500)
            }
            prompt += "\n\nTranscript part:\n" + part
            notes.append(try await engine.respond(instructions: summaryInstructions, prompt: prompt))
            progress(Double(index + 1) / Double(parts.count + 1))
        }

        // Reduce: combine the notes, condensing again if they're still too long.
        var combined = notes.enumerated().map { "### Part \($0.offset + 1)\n\($0.element)" }.joined(separator: "\n\n")
        var rounds = 0
        while combined.count > limit && rounds < 3 {
            combined = try await summarize(combined, style: .raw, engine: engine, limit: limit, progress: { _ in })
            rounds += 1
        }
        if combined.count > limit { combined = String(combined.prefix(limit)) }
        let answer = try await engine.respond(
            instructions: summaryInstructions,
            prompt: style.prompt + "\n\nThe recording was long, so here are notes from each part, in order:\n" + combined)
        progress(1)
        return answer
    }

    /// Joins short lines in a row from one person, keeping each short enough
    /// to read at a glance and to jump to.
    static func mergeConsecutive(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var merged: [TranscriptSegment] = []
        for segment in segments {
            if var last = merged.last, last.speaker == segment.speaker, segment.start - last.end < 3, segment.end - last.start < 25 {
                last.end = segment.end
                if last.original != nil || segment.original != nil {
                    last.original = (last.original ?? last.text) + " " + (segment.original ?? segment.text)
                }
                last.text += " " + segment.text
                merged[merged.count - 1] = last
            } else {
                merged.append(segment)
            }
        }
        return merged
    }

    /// Title, people, topics, action items and decisions, from the summary.
    static func insights(summary: String, engine: AIEngine) async throws -> RecordingInsights {
        try await engine.respond(
            instructions: "You extract structured information from meeting notes. Only include what is actually there.",
            prompt: "Extract the details from these notes about a recording.\n\n" + summary,
            generating: RecordingInsights.self)
    }

    static let mindMapInstructions = """
        You turn recorded conversations into mind maps that someone can take in at a glance. \
        Use only what is in the material, and be fair to everyone in it. \(languageNote)
        """

    /// A mind map of the recording. A transcript too long for one request is
    /// read part by part for its key points first, so the end of a long
    /// recording counts as much as the beginning.
    static func mindMap(transcript: String, summary: String, engine: AIEngine) async throws -> MindMap {
        // Leave room for the map itself, which is longer than most answers.
        let limit = max(4_000, engine.inputBudgetCharacters * 3 / 4)
        var source = "Transcript:\n" + transcript
        if transcript.count > limit {
            let parts = TranscriptText.chunks(transcript, limit: limit)
            var notes: [String] = []
            for (index, part) in parts.enumerated() {
                try Task.checkCancellation()
                let found = try await engine.respond(
                    instructions: mindMapInstructions,
                    prompt: """
                        This is part \(index + 1) of \(parts.count) of a recording. List the points worth \
                        remembering: what was said, felt, decided, asked or promised.

                        Transcript part:
                        \(part)
                        """,
                    generating: MindMapNotes.self)
                notes += found.points.map { "[\($0.time.filter { $0.isNumber || $0 == ":" })] \($0.text): \($0.detail)" }
            }
            var joined = notes.joined(separator: "\n")
            if joined.count > limit { joined = notes.map { String($0.prefix(limit / notes.count - 1)) }.joined(separator: "\n") }
            source = "Summary:\n\(summary.prefix(1_500))\n\nKey points, in order:\n" + joined
        }
        let draft = try await engine.respond(
            instructions: mindMapInstructions,
            prompt: """
                Make a mind map of this recording. Group what belongs together even if it came up at \
                different times. Every point must say something specific: "Launch moved to 12 January", \
                not "Launch date". Say each thing once.

                \(source)
                """,
            generating: MindMapDraft.self)
        let map = MindMap(draft).cleaned(lineTimes: TranscriptText.lineTimes(transcript))
        guard !map.branches.isEmpty else { throw AIError.generation("The model didn't find enough to map.") }
        return map
    }

    /// The first sentence of real content in a summary, for list previews.
    static func snippet(from summary: String) -> String? {
        for raw in summary.split(separator: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            for prefix in ["- ", "* ", "• "] where line.hasPrefix(prefix) { line.removeFirst(prefix.count) }
            line = line.replacingOccurrences(of: "**", with: "")
            guard !line.isEmpty else { continue }
            return line.count > 160 ? String(line.prefix(157)) + "…" : line
        }
        return nil
    }

    /// pocket-libre's `<timestamp>_entities.json` format, so the desktop web UI can show it.
    static func entitiesJSON(_ insights: RecordingInsights) -> [String: Any] {
        [
            "people": insights.people,
            "organizations": insights.organizations,
            "topics": insights.topics,
            "action_items": insights.actionItems.map { item -> [String: Any] in
                ["owner": item.owner, "task": item.task,
                 "deadline": item.deadline.isEmpty ? (NSNull() as Any) : (item.deadline as Any)]
            },
            "decisions": insights.decisions,
            "dates": [String](),
            "key_quotes": [[String: String]](),
        ]
    }
}
