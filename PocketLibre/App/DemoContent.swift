import Foundation

#if targetEnvironment(simulator)
/// Sample recordings for App Store screenshots. Only compiled for the iOS
/// Simulator, so it never runs on a real iPhone. Written once, into the app's
/// own folder, when that folder is empty.
enum DemoContent {
    private static let silentMP3 = "SUQzBAAAAAAAI1RTU0UAAAAPAAADTGF2ZjYwLjE2LjEwMAAAAAAAAAAAAAAA//NYwAAAAAAAAAAAAEluZm8AAAAPAAAAHgAABOwAKysrMzMzOjo6QUFBQUlJSVBQUFdXV1dfX19mZmZtbW1tdXV1fHx8g4ODg4qKipKSkpmZmZmgoKCoqKivr6+vtra2vr6+xcXFxczMzNTU1Nvb29vi4uLq6urx8fHx+Pj4////AAAAAExhdmM2MC4zMQAAAAAAAAAAAAAAACQCwAAAAAAAAATs6TB5hgAAAAAAAAAAAAAA//MYxAAAAANIAAAAAExBTUUzLjEwMFVVVVVVVVVVVVVVVUxB//MYxBcAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxC4AAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxEUAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxFwAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxHMAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxIoAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxKEAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxLgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxM8AAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOYAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVUxB//MYxOgAAANIAAAAAE1FMy4xMDBVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV//MYxOgAAANIAAAAAFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV"

    private struct Sample {
        let date: String
        let timestamp: String
        let title: String
        let lines: [(Double, String, String)]
        let summary: String
        let actions: [(String, String, String?)]
        let done: [String]
        let map: MindMap
    }

    @MainActor static func seedIfNeeded() {
        let root = Library.appFolder()
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        guard existing.filter({ !$0.hasPrefix(".") }).isEmpty,
              let audio = Data(base64Encoded: silentMP3) else { return }
        for sample in samples {
            let dir = root.appendingPathComponent(sample.date, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let ts = sample.timestamp
            try? audio.write(to: dir.appendingPathComponent("\(ts).mp3"))

            let segments = zip(sample.lines, sample.lines.dropFirst().map(\.0) + [sample.lines.last!.0 + 9])
                .map { line, next in TranscriptSegment(start: line.0, end: next, speaker: line.1, text: line.2) }
            let transcript = TranscriptText.format(segments)
            try? transcript.write(to: dir.appendingPathComponent("\(ts)_transcript.txt"), atomically: true, encoding: .utf8)

            let document = "# \(ts) (\(Processor.stamp()))\n\n\(sample.summary)\n\n---\n\n## Full Transcript\n\n\(transcript)"
            try? document.write(to: dir.appendingPathComponent("\(ts)_summary.md"), atomically: true, encoding: .utf8)

            let entities: [String: Any] = [
                "people": [String](), "organizations": [String](), "topics": [String](),
                "action_items": sample.actions.map { ["owner": $0.0, "task": $0.1, "deadline": ($0.2 ?? "") as Any] },
                "decisions": [String](), "dates": [String](), "key_quotes": [[String: String]](),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: entities, options: [.prettyPrinted]) {
                try? data.write(to: dir.appendingPathComponent("\(ts)_entities.json"))
            }
            if let data = try? JSONEncoder().encode(sample.map) {
                try? data.write(to: dir.appendingPathComponent("\(ts)_mind_map.json"))
            }

            var details = RecordingDetails()
            details.title = sample.title
            details.segments = segments
            details.transcriptionLocale = "en-US"
            details.engine = "Apple Intelligence (on device)"
            details.speakersGuessed = true
            details.processedAt = Date()
            details.snippet = Analysis.snippet(from: sample.summary)
            details.completedActions = sample.done
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(details) {
                try? data.write(to: dir.appendingPathComponent("\(ts).pocket.json"))
            }
        }
    }

    private static let samples: [Sample] = [
        Sample(
            date: "2026-12-18", timestamp: "20261218151500",
            title: "Weekly product sync",
            lines: [
                (0, "Maya", "Okay, let's start with the launch date. Are we still good for January 12th?"),
                (7, "Jordan", "Mostly. The onboarding redesign is done, but the export feature still has two open bugs."),
                (16, "Maya", "How long do you need for those?"),
                (19, "Jordan", "Two or three days. I'd rather fix them than ship with a known crash."),
                (27, "Maya", "Agreed. Then let's lock the date and move the beta invite to Monday."),
                (35, "Priya", "I can send the beta invite Monday morning if someone gives me the final tester list."),
                (43, "Maya", "I'll get you that list by Friday. Jordan, can you write up the release notes too?"),
                (51, "Jordan", "Sure, I'll draft them once the bugs are closed."),
                (57, "Priya", "One more thing: support wants a short FAQ about the new pricing."),
                (64, "Maya", "Good call. Let's add that to next week's agenda and keep pricing unchanged for launch."),
            ],
            summary: """
            ## Summary
            The team confirmed the **January 12 launch**. Onboarding is finished; the export feature has two open bugs that Jordan will fix first (2–3 days). The beta invite moves to Monday, and pricing stays the same for launch.

            ## Key decisions
            - Launch date locked for January 12
            - Fix the export bugs before shipping
            - Pricing unchanged at launch

            ## Next steps
            - Pricing FAQ for support goes on next week's agenda
            """,
            actions: [
                ("Jordan", "Fix the two open export bugs", "Wednesday"),
                ("Maya", "Send Priya the final beta tester list", "Friday"),
                ("Priya", "Send the beta invite", "Monday"),
                ("Jordan", "Draft the release notes", nil),
            ],
            done: ["Send Priya the final beta tester list"],
            map: MindMap(topic: "Weekly product sync", branches: [
                .init(label: "Launch", children: ["January 12 locked", "Beta invite Monday"]),
                .init(label: "Engineering", children: ["Onboarding done", "2 export bugs", "Release notes"]),
                .init(label: "Pricing", children: ["Unchanged at launch", "FAQ for support"]),
                .init(label: "Owners", children: ["Maya: tester list", "Priya: invites", "Jordan: bugs"]),
            ])
        ),
        Sample(
            date: "2026-12-17", timestamp: "20261217140000",
            title: "Lecture: How neural networks learn",
            lines: [
                (0, "Professor", "Today we're looking at how a neural network actually learns from data."),
                (6, "Professor", "Every network starts with random weights, so its first guesses are basically noise."),
                (14, "Professor", "We measure how wrong it is with a loss function, then nudge each weight to reduce that loss."),
                (23, "Professor", "That nudging is gradient descent, and backpropagation is how we compute the direction."),
                (32, "Student", "How do you know how big each nudge should be?"),
                (36, "Professor", "That's the learning rate. Too big and you overshoot; too small and training takes forever."),
                (45, "Professor", "For Thursday, read chapter six and try the exercise on learning rates."),
            ],
            summary: """
            ## Summary
            Networks start with random weights. A **loss function** measures error, and **gradient descent** adjusts weights to reduce it, with **backpropagation** computing the direction. The **learning rate** sets the step size: too large overshoots, too small is slow.

            ## Key points
            - Loss function = how wrong the model is
            - Backpropagation computes gradients for every weight
            - Learning rate is a trade-off between speed and stability
            """,
            actions: [
                ("You", "Read chapter six", "Thursday"),
                ("You", "Do the learning-rate exercise", "Thursday"),
            ],
            done: [],
            map: MindMap(topic: "How neural networks learn", branches: [
                .init(label: "Starting point", children: ["Random weights", "Noisy first guesses"]),
                .init(label: "Measuring error", children: ["Loss function"]),
                .init(label: "Improving", children: ["Gradient descent", "Backpropagation"]),
                .init(label: "Learning rate", children: ["Too big: overshoots", "Too small: slow"]),
            ])
        ),
        Sample(
            date: "2026-12-16", timestamp: "20261216173000",
            title: "Kitchen renovation quote",
            lines: [
                (0, "Sam", "So for the cabinets and countertop, you're looking at about eleven thousand."),
                (8, "You", "Does that include taking out the old cabinets?"),
                (12, "Sam", "Yes, demolition and haul-away are included. Plumbing changes would be extra."),
                (20, "You", "We're keeping the sink where it is, so no plumbing changes."),
                (26, "Sam", "Great. I can start the second week of January if you sign by the end of the month."),
                (34, "You", "Send me the written quote and I'll look it over this weekend."),
            ],
            summary: """
            ## Summary
            Sam quoted about **$11,000** for cabinets and countertop, including demolition and haul-away. No plumbing changes are needed since the sink stays put. Work can start the second week of January if the contract is signed by the end of December.
            """,
            actions: [
                ("Sam", "Email the written quote", nil),
                ("You", "Review the quote over the weekend", "Sunday"),
                ("You", "Decide and sign", "December 31"),
            ],
            done: [],
            map: MindMap(topic: "Kitchen renovation quote", branches: [
                .init(label: "Cost", children: ["About $11,000", "Demolition included"]),
                .init(label: "Scope", children: ["Cabinets", "Countertop", "No plumbing changes"]),
                .init(label: "Timeline", children: ["Sign by Dec 31", "Start 2nd week of Jan"]),
            ])
        ),
    ]
}
#endif
