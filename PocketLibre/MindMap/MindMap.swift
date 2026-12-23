import Foundation

/// A recording's mind map, saved as `<timestamp>_mind_map.json`.
///
/// `topic`, `branches`, `label` and `children` are pocket-libre's format, so the
/// desktop tool still reads it. The rest is this app's and optional, so maps
/// made by older versions or on the desktop open too.
struct MindMap: Codable, Hashable {
    struct Point: Codable, Hashable {
        var text: String
        /// A sentence of context, shown when the point is tapped.
        var detail: String?
        /// Where it's said, in seconds.
        var time: Double?
    }

    enum Kind: String, Codable, Hashable, CaseIterable {
        case topic, decision, task, question, feeling, idea

        var symbol: String {
            switch self {
            case .topic: "bubble.left.and.bubble.right.fill"
            case .decision: "checkmark.seal.fill"
            case .task: "checklist"
            case .question: "questionmark.circle.fill"
            case .feeling: "heart.fill"
            case .idea: "lightbulb.fill"
            }
        }
    }

    struct Branch: Codable, Hashable {
        var label: String
        var children: [String]
        var kind: Kind?
        var details: [Point]?

        init(label: String, children: [String]) {
            self.label = label
            self.children = children
        }

        init(label: String, kind: Kind, points: [Point]) {
            self.label = label
            self.kind = kind
            children = points.map(\.text)
            details = points
        }

        var points: [Point] {
            // If another tool edited the children, they win.
            if let details, details.map(\.text) == children { return details }
            return children.map { Point(text: $0) }
        }
    }

    var topic: String
    var branches: [Branch]
    /// One sentence that sums up the recording.
    var gist: String?

    init(topic: String, branches: [Branch], gist: String? = nil) {
        self.topic = topic
        self.branches = branches
        self.gist = gist
    }
}

extension MindMap {
    /// Tidies what the model wrote: trims, drops repeats and empty branches,
    /// and keeps a time only if something is said there.
    func cleaned(lineTimes: [Double]) -> MindMap {
        var seen = Set<String>()
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        func tidy(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            for mark in ["- ", "• ", "* "] where t.hasPrefix(mark) { t.removeFirst(mark.count) }
            t = t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n", with: " ")
            if t.hasSuffix("."), !t.hasSuffix("..") { t.removeLast() }
            return t.trimmingCharacters(in: .whitespaces)
        }
        seen.insert(key(topic))

        var merged: [Branch] = []
        for branch in branches {
            let label = tidy(branch.label)
            guard !label.isEmpty else { continue }
            let points = branch.points.compactMap { point -> Point? in
                let text = tidy(point.text)
                let id = key(text)
                guard !id.isEmpty, id != key(label), seen.insert(id).inserted else { return nil }
                let detail = point.detail.map(tidy).flatMap { $0.isEmpty || key($0) == id ? nil : $0 }
                return Point(text: text, detail: detail, time: point.time.flatMap { Self.snap($0, to: lineTimes) })
            }
            guard !points.isEmpty else { continue }
            if let same = merged.firstIndex(where: { key($0.label) == key(label) }) {
                merged[same] = Branch(label: merged[same].label, kind: merged[same].kind ?? .topic,
                                      points: merged[same].points + points)
            } else {
                merged.append(Branch(label: label, kind: branch.kind ?? .topic, points: points))
            }
        }
        return MindMap(topic: tidy(topic), branches: merged, gist: gist.map(tidy).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The start of the transcript line nearest to `time`, if there's one within 15 seconds.
    private static func snap(_ time: Double, to lines: [Double]) -> Double? {
        guard let near = lines.min(by: { abs($0 - time) < abs($1 - time) }), abs(near - time) <= 15 else { return nil }
        return near
    }

    /// "12:34" or "[1:02:03]" in seconds.
    static func seconds(from text: String) -> Double? {
        let parts = text.filter { $0.isNumber || $0 == ":" }.split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    /// Nested bullets, for sharing as text.
    var outline: String {
        var lines = ["# \(topic)"]
        if let gist { lines += ["", gist] }
        for branch in branches {
            lines += ["", "## \(branch.label)"]
            lines += branch.points.map { "- \($0.text)" + ($0.detail.map { ": \($0)" } ?? "") }
        }
        return lines.joined(separator: "\n")
    }
}
