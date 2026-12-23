import Foundation

/// Where everything in a mind map goes: the topic in the middle, branches to
/// the right and then the left in reading order, each one's points beyond it.
/// Plain geometry, with text measuring passed in.
struct MindMapLayout: Equatable {
    enum Part: Hashable {
        case topic
        case branch(Int)
        case point(Int, Int)
    }

    struct Node: Equatable, Identifiable {
        let part: Part
        let frame: CGRect
        var id: Part { part }
    }

    struct Link: Equatable, Identifiable {
        let id: Part
        let branch: Int
        let from: CGPoint
        let to: CGPoint
        let isMain: Bool
    }

    private(set) var nodes: [Node] = []
    private(set) var links: [Link] = []
    private(set) var size: CGSize = .zero

    static let margin: CGFloat = 28
    static let branchGap: CGFloat = 46          // topic to branch
    static let pointGap: CGFloat = 34           // branch to points
    static let pointSpacing: CGFloat = 9
    static let branchSpacing: CGFloat = 24

    func frame(of part: Part) -> CGRect? { nodes.first { $0.part == part }?.frame }

    /// The area covering a branch and its points.
    func area(ofBranch index: Int) -> CGRect? {
        let frames = nodes.compactMap { node -> CGRect? in
            switch node.part {
            case .branch(index), .point(index, _): node.frame
            default: nil
            }
        }
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    init(map: MindMap, expanded: Set<Int>, measure: (Part) -> CGSize) {
        let topic = measure(.topic)
        let branchSizes = map.branches.indices.map { measure(.branch($0)) }
        let pointSizes = map.branches.indices.map { b in map.branches[b].points.indices.map { measure(.point(b, $0)) } }

        func height(_ b: Int, open: Bool) -> CGFloat {
            guard open, !pointSizes[b].isEmpty else { return branchSizes[b].height }
            let points = pointSizes[b].reduce(0) { $0 + $1.height } + Self.pointSpacing * CGFloat(pointSizes[b].count - 1)
            return max(branchSizes[b].height, points)
        }

        // Split so both sides are about as tall when everything is open. Using
        // the open height keeps a branch on its side when it's folded.
        let full = map.branches.indices.map { height($0, open: true) }
        var split = full.count
        if full.count > 1 {
            split = (1..<full.count).min { a, b in
                abs(full[..<a].reduce(0, +) - full[a...].reduce(0, +)) < abs(full[..<b].reduce(0, +) - full[b...].reduce(0, +))
            } ?? full.count
        }

        for (side, members) in [(CGFloat(1), Array(0..<split)), (CGFloat(-1), Array(split..<full.count))] where !members.isEmpty {
            let heights = members.map { height($0, open: expanded.contains($0)) }
            var y = -(heights.reduce(0, +) + Self.branchSpacing * CGFloat(members.count - 1)) / 2
            for (b, h) in zip(members, heights) {
                let size = branchSizes[b]
                let inner = side * (topic.width / 2 + Self.branchGap)
                let frame = CGRect(x: side > 0 ? inner : inner - size.width, y: y + (h - size.height) / 2,
                                   width: size.width, height: size.height)
                nodes.append(Node(part: .branch(b), frame: frame))
                links.append(Link(id: .branch(b), branch: b, from: CGPoint(x: side * topic.width * 0.3, y: 0),
                                  to: CGPoint(x: inner, y: frame.midY), isMain: true))
                if expanded.contains(b), !pointSizes[b].isEmpty {
                    let total = pointSizes[b].reduce(0) { $0 + $1.height } + Self.pointSpacing * CGFloat(pointSizes[b].count - 1)
                    var py = y + (h - total) / 2
                    let outer = side > 0 ? frame.maxX : frame.minX
                    for (p, size) in pointSizes[b].enumerated() {
                        let x = outer + side * Self.pointGap
                        let pointFrame = CGRect(x: side > 0 ? x : x - size.width, y: py, width: size.width, height: size.height)
                        nodes.append(Node(part: .point(b, p), frame: pointFrame))
                        links.append(Link(id: .point(b, p), branch: b, from: CGPoint(x: outer, y: frame.midY),
                                          to: CGPoint(x: x, y: pointFrame.midY), isMain: false))
                        py += size.height + Self.pointSpacing
                    }
                }
                y += h + Self.branchSpacing
            }
        }
        nodes.insert(Node(part: .topic, frame: CGRect(x: -topic.width / 2, y: -topic.height / 2,
                                                      width: topic.width, height: topic.height)), at: 0)

        // Shift so everything is at positive coordinates.
        let bounds = nodes.dropFirst().reduce(nodes[0].frame) { $0.union($1.frame) }.insetBy(dx: -Self.margin, dy: -Self.margin)
        let dx = -bounds.minX, dy = -bounds.minY
        nodes = nodes.map { Node(part: $0.part, frame: $0.frame.offsetBy(dx: dx, dy: dy)) }
        links = links.map {
            Link(id: $0.id, branch: $0.branch, from: CGPoint(x: $0.from.x + dx, y: $0.from.y + dy),
                 to: CGPoint(x: $0.to.x + dx, y: $0.to.y + dy), isMain: $0.isMain)
        }
        size = bounds.size
    }
}
