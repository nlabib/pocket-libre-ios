import SwiftUI

/// Colors for branches and speakers, picked by a stable hash of the name.
enum Palette {
    static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .mint]

    static func color(for name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return colors[sum % colors.count]
    }

    static func color(at index: Int) -> Color { colors[index % colors.count] }
}

/// A recording's mind map: the topic on top, each branch a colored card
/// hanging off a connector line, its leaves as chips. Tap a branch to fold it.
struct MindMapView: View {
    let map: MindMap
    var interactive = true
    @State private var folded: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(map.topic)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(colors: [.accentColor.opacity(0.35), .accentColor.opacity(0.15)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 18))

            ForEach(Array(map.branches.enumerated()), id: \.offset) { index, branch in
                let color = Palette.color(at: index)
                let isLast = index == map.branches.count - 1
                HStack(alignment: .top, spacing: 0) {
                    BranchConnector(isLast: isLast)
                        .stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            guard interactive else { return }
                            withAnimation(.snappy) {
                                if folded.contains(index) { folded.remove(index) } else { folded.insert(index) }
                            }
                        } label: {
                            HStack {
                                Text(branch.label).font(.headline)
                                Spacer(minLength: 4)
                                if interactive {
                                    Image(systemName: folded.contains(index) ? "chevron.down" : "chevron.up")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(color.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.5), lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        if !folded.contains(index) {
                            FlowLayout(spacing: 6) {
                                ForEach(branch.children, id: \.self) { leaf in
                                    Text(leaf)
                                        .font(.subheadline)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color(.secondarySystemBackground), in: Capsule())
                                        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
                                }
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(.top, 14)
                    .padding(.bottom, 4)
                }
            }
        }
    }
}

/// The line from the topic down the left side, with a tick out to each branch.
private struct BranchConnector: Shape {
    let isLast: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.midX
        let tickY: CGFloat = 32
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: isLast ? tickY : rect.maxY))
        path.move(to: CGPoint(x: x, y: tickY))
        path.addLine(to: CGPoint(x: rect.maxX, y: tickY))
        return path
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: width.isFinite ? width : widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// The mind map pane of a recording: the map, or a way to make one.
struct MindMapPane: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    @State private var map: MindMap?
    @State private var image: Image?

    var body: some View {
        Group {
            if let map {
                ScrollView {
                    MindMapView(map: map)
                        .padding()
                    HStack {
                        if let image {
                            ShareLink(item: image, preview: SharePreview(map.topic, image: image)) {
                                Label("Share as image", systemImage: "square.and.arrow.up")
                            }
                        }
                        Spacer()
                        Button {
                            Task { await remake() }
                        } label: {
                            Label("Redraw", systemImage: "arrow.clockwise")
                        }
                        .disabled(model.processor.mindMapping.contains(item.id))
                    }
                    .font(.subheadline)
                    .padding(.horizontal)
                    .padding(.bottom)
                }
            } else if model.processor.mindMapping.contains(item.id) || model.processor.isPending(item.id) {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Drawing the mind map on this iPhone…").foregroundStyle(.secondary)
                }
                .frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No mind map yet", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("Make one with \(model.engine.engineDescription), on this iPhone.")
                } actions: {
                    Button("Make a mind map") { Task { await remake() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!item.hasTranscript)
                }
            }
        }
        .task(id: item.hasMindMap) { load() }
        .onChange(of: model.processor.mindMapping) { _, _ in load() }
    }

    private func load() {
        map = model.library.mindMap(for: item)
        renderImage()
    }

    private func remake() async {
        await model.processor.makeMindMap(for: item)
        load()
    }

    private func renderImage() {
        guard let map else { image = nil; return }
        let renderer = ImageRenderer(content:
            MindMapView(map: map, interactive: false)
                .padding(24)
                .frame(width: 600)
                .background(Color(.systemBackground)))
        renderer.scale = 3
        if let uiImage = renderer.uiImage {
            image = Image(uiImage: uiImage)
        }
    }
}
