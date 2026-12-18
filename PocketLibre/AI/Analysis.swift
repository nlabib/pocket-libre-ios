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
struct SpeakerChange {
    @Guide(description: "Number of the line where this speaker starts talking")
    var line: Int
    @Guide(description: "Speaker label: a role like Host, Manager, Customer, or Speaker 1, Speaker 2 if unclear")
    var speaker: String
}

@Generable
struct SpeakerChanges {
    @Guide(description: "Every line where the speaker changes, in order. Always include the first line.")
    var changes: [SpeakerChange]
}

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
struct MindMapBranchDraft {
    @Guide(description: "Short branch label, 2-4 words")
    var label: String
    @Guide(description: "2 to 5 concise leaves, one short line each", .count(2...5))
    var children: [String]
}

@Generable
struct MindMapDraft {
    @Guide(description: "The main topic of the recording, as a short title")
    var topic: String
    @Guide(description: "3 to 6 main branches", .count(3...6))
    var branches: [MindMapBranchDraft]
}

/// A mind map in pocket-libre's `<timestamp>_mind_map.json` format.
struct MindMap: Codable, Hashable {
    struct Branch: Codable, Hashable {
        var label: String
        var children: [String]
    }
    var topic: String
    var branches: [Branch]

    init(topic: String, branches: [Branch]) {
        self.topic = topic
        self.branches = branches
    }

    init(_ draft: MindMapDraft) {
        topic = draft.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        branches = draft.branches.map {
            Branch(label: $0.label.trimmingCharacters(in: .whitespacesAndNewlines),
                   children: $0.children.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                       .filter { !$0.isEmpty })
        }.filter { !$0.label.isEmpty }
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
        Write in the language of the transcript. Use Markdown.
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

    /// Guess who is speaking from the text alone (no voice analysis on iOS).
    /// Labels are a best guess and the app marks them as such.
    static func labelSpeakers(_ segments: [TranscriptSegment], engine: AIEngine) async throws -> [TranscriptSegment] {
        guard segments.count > 1 else { return segments }
        let lines = segments.enumerated().map { "\($0.offset): [\(TranscriptText.time($0.element.start))] \($0.element.text)" }
        let groups = chunkLines(lines, limit: engine.inputBudgetCharacters / 2)

        var changes: [Int: String] = [:]
        var known: [String] = []
        for group in groups {
            var prompt = """
                Identify the speakers in this transcript of a recorded conversation. Each line is numbered. \
                Use speaking patterns, context and turn-taking to find where the speaker changes. \
                If there is only one speaker, return just the first line.
                """
            if !known.isEmpty {
                prompt += "\nSpeakers identified so far (reuse these labels): \(known.joined(separator: ", "))."
            }
            prompt += "\n\n" + group.joined(separator: "\n")
            let result = try await engine.respond(
                instructions: "You identify distinct speakers in transcripts. Reply only with the requested structure.",
                prompt: prompt, generating: SpeakerChanges.self)
            for change in result.changes where change.line >= 0 && change.line < segments.count {
                let label = change.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { continue }
                changes[change.line] = label
                if !known.contains(label) { known.append(label) }
            }
        }
        guard !changes.isEmpty else { return segments }

        var labeled = segments
        var current = changes[changes.keys.min() ?? 0] ?? "Speaker 1"
        for index in labeled.indices {
            if let label = changes[index] { current = label }
            labeled[index].speaker = current
        }
        return mergeConsecutive(labeled)
    }

    private static func chunkLines(_ lines: [String], limit: Int) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        var size = 0
        for line in lines {
            if size + line.count > limit, !current.isEmpty {
                groups.append(current)
                current = []
                size = 0
            }
            current.append(line)
            size += line.count + 1
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// Merge consecutive segments from the same speaker, unless that makes one too long.
    static func mergeConsecutive(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var merged: [TranscriptSegment] = []
        for segment in segments {
            if var last = merged.last, last.speaker == segment.speaker, segment.end - last.start < 60 {
                last.end = segment.end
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

    /// A mind map of the recording: from the transcript when it fits in one
    /// request, otherwise from the summary.
    static func mindMap(transcript: String, summary: String, engine: AIEngine) async throws -> MindMap {
        let source = transcript.count <= engine.inputBudgetCharacters
            ? "Transcript:\n" + transcript
            : "Notes from the recording:\n" + summary
        let draft = try await engine.respond(
            instructions: "You extract the structure of conversations as mind maps. Use only what is in the material.",
            prompt: """
                Create a mind map of this recording: its main topic, 3 to 6 branches for the main \
                themes, and 2 to 5 short leaves under each with the key points, decisions or facts.

                \(source)
                """,
            generating: MindMapDraft.self)
        return MindMap(draft)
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
