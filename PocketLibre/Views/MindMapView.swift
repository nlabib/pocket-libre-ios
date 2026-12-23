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

/// How map text looks, and how much room it takes.
private enum MapStyle {
    static func font(_ part: MindMapLayout.Part) -> UIFont {
        switch part {
        case .topic: .systemFont(ofSize: 20, weight: .bold)
        case .branch: .systemFont(ofSize: 16, weight: .semibold)
        case .point: .systemFont(ofSize: 14, weight: .regular)
        }
    }
    static func textWidth(_ part: MindMapLayout.Part) -> CGFloat {
        switch part {
        case .topic: 170
        case .branch: 116
        case .point: 190
        }
    }
    static func padding(_ part: MindMapLayout.Part) -> CGSize {
        switch part {
        case .topic: CGSize(width: 18, height: 14)
        case .branch: CGSize(width: 12, height: 10)
        case .point: CGSize(width: 11, height: 7)
        }
    }
    static let iconWidth: CGFloat = 24
    static let countWidth: CGFloat = 22

    static func size(_ part: MindMapLayout.Part, in map: MindMap) -> CGSize {
        let text: String = switch part {
        case .topic: map.topic
        case .branch(let b): map.branches[b].label
        case .point(let b, let p): map.branches[b].points[p].text
        }
        let box = (text as NSString).boundingRect(
            with: CGSize(width: textWidth(part), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font(part)], context: nil)
        let pad = padding(part)
        var width = ceil(box.width) + 1 + pad.width * 2
        if case .branch = part { width += iconWidth + countWidth }
        return CGSize(width: width, height: ceil(box.height) + 1 + pad.height * 2)
    }
}

/// The map itself at full size: the topic in the middle, colored branches
/// either side, curved lines between. Used on screen and for the shared image.
private struct MindMapDrawing: View {
    let map: MindMap
    let layout: MindMapLayout
    let expanded: Set<Int>
    var selected: MindMapLayout.Part?
    var onTap: (MindMapLayout.Part) -> Void = { _ in }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.links) { link in
                BranchCurve(from: link.from, to: link.to)
                    .stroke(Palette.color(at: link.branch).opacity(link.isMain ? 0.9 : 0.55),
                            style: StrokeStyle(lineWidth: link.isMain ? 4 : 2, lineCap: .round))
                    .transition(.opacity)
            }
            ForEach(layout.nodes) { node in
                Button { onTap(node.part) } label: { label(node.part) }
                    .buttonStyle(.plain)
                    .frame(width: node.frame.width, height: node.frame.height)
                    .position(x: node.frame.midX, y: node.frame.midY)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }

    @ViewBuilder private func label(_ part: MindMapLayout.Part) -> some View {
        let pad = MapStyle.padding(part)
        switch part {
        case .topic:
            Text(map.topic)
                .font(Font(MapStyle.font(part)))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, pad.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        case .branch(let b):
            let branch = map.branches[b]
            let color = Palette.color(at: b)
            HStack(spacing: 0) {
                Image(systemName: (branch.kind ?? .topic).symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: MapStyle.iconWidth, alignment: .leading)
                Text(branch.label)
                    .font(Font(MapStyle.font(part)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(expanded.contains(b) ? "–" : "\(branch.points.count)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
                    .frame(width: MapStyle.countWidth, alignment: .trailing)
            }
            .padding(.horizontal, pad.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color, lineWidth: 1.5))
            .accessibilityLabel("\(branch.label), \(branch.points.count) points")
        case .point(let b, let p):
            let color = Palette.color(at: b)
            Text(map.branches[b].points[p].text)
                .font(Font(MapStyle.font(part)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, pad.width)
                .frame(maxHeight: .infinity)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color.opacity(selected == part ? 1 : 0.3), lineWidth: selected == part ? 2 : 1))
        }
    }
}

/// A smooth S-curve that leaves and arrives level.
private struct BranchCurve: Shape {
    var from: CGPoint
    var to: CGPoint

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { AnimatablePair(from.animatableData, to.animatableData) }
        set { from.animatableData = newValue.first; to.animatableData = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let middle = (from.x + to.x) / 2
        path.move(to: from)
        path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
        return path
    }
}

/// The map on a canvas you can drag and pinch. It opens with the branches
/// folded, so it's readable on a phone; tapping one opens it and moves in on it.
struct MindMapCanvas: View {
    let map: MindMap
    let onSelect: (MindMap.Point) -> Void

    @State private var expanded: Set<Int> = []
    @State private var selected: MindMapLayout.Part?
    @State private var scale: CGFloat = 1
    /// Where the middle of the drawing sits, relative to the middle of the screen.
    @State private var offset: CGSize = .zero
    @State private var viewport: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    private static let zoom: ClosedRange<CGFloat> = 0.25...2.5

    private func layout(_ open: Set<Int>) -> MindMapLayout {
        MindMapLayout(map: map, expanded: open) { MapStyle.size($0, in: map) }
    }

    var body: some View {
        let current = layout(expanded)
        GeometryReader { geometry in
            MindMapDrawing(map: map, layout: current, expanded: expanded, selected: selected, onTap: tap)
                .scaleEffect(scale * pinch)
                .offset(x: offset.width * pinch + drag.width, y: offset.height * pinch + drag.height)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { offset.width += $0.translation.width; offset.height += $0.translation.height }
                        .simultaneously(with: MagnifyGesture()
                            .updating($pinch) { value, state, _ in state = value.magnification }
                            .onEnded { value in
                                let new = min(max(scale * value.magnification, Self.zoom.lowerBound), Self.zoom.upperBound)
                                offset.width *= new / scale
                                offset.height *= new / scale
                                scale = new
                            }))
                .onAppear {
                    viewport = geometry.size
                    show(nil, in: current)
                }
                .onChange(of: geometry.size) { _, size in
                    viewport = size
                    show(nil, in: layout(expanded))
                }
        }
        .clipped()
        .overlay(alignment: .bottomTrailing) { controls }
        .sensoryFeedback(.selection, trigger: expanded)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Button {
                let open = expanded.count == map.branches.count ? [] : Set(map.branches.indices)
                withAnimation(.snappy) {
                    expanded = open
                    show(nil, in: layout(open))
                }
            } label: {
                Image(systemName: expanded.count == map.branches.count
                      ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel(expanded.count == map.branches.count ? "Fold all branches" : "Open all branches")
            Button {
                withAnimation(.snappy) { show(nil, in: layout(expanded)) }
            } label: {
                Image(systemName: "scope")
            }
            .accessibilityLabel("Show the whole map")
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .background(.regularMaterial, in: Capsule())
        .padding(12)
    }

    private func tap(_ part: MindMapLayout.Part) {
        switch part {
        case .topic:
            withAnimation(.snappy) {
                expanded = []
                show(nil, in: layout([]))
            }
        case .branch(let b):
            var open = expanded
            if open.contains(b) { open.remove(b) } else { open.insert(b) }
            let next = layout(open)
            withAnimation(.snappy) {
                expanded = open
                show(open.contains(b) ? next.area(ofBranch: b) : nil, in: next)
            }
        case .point(let b, let p):
            selected = part
            onSelect(map.branches[b].points[p])
        }
    }

    /// Move the camera so an area (or the whole map) fills the screen.
    private func show(_ area: CGRect?, in layout: MindMapLayout) {
        guard viewport.width > 0, layout.size.width > 0 else { return }
        let target = area?.insetBy(dx: -18, dy: -18) ?? CGRect(origin: .zero, size: layout.size)
        let fit = min(viewport.width / target.width, viewport.height / target.height)
        let new = min(max(fit, Self.zoom.lowerBound), 1.15)
        scale = new
        offset = CGSize(width: (layout.size.width / 2 - target.midX) * new,
                        height: (layout.size.height / 2 - target.midY) * new)
    }
}

/// The same map as a plain list, for reading top to bottom and for VoiceOver.
private struct MindMapOutline: View {
    let map: MindMap
    let onSelect: (MindMap.Point) -> Void

    var body: some View {
        List {
            ForEach(Array(map.branches.enumerated()), id: \.offset) { index, branch in
                Section {
                    ForEach(Array(branch.points.enumerated()), id: \.offset) { _, point in
                        Button { onSelect(point) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(point.text).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    if let time = point.time {
                                        Text(TranscriptText.time(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                if let detail = point.detail {
                                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Label(branch.label, systemImage: (branch.kind ?? .topic).symbol)
                        .foregroundStyle(Palette.color(at: index))
                        .font(.subheadline.bold())
                        .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// The mind map pane of a recording: the map, or a way to make one.
struct MindMapPane: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    /// Plays the recording from a moment, in seconds.
    let onPlay: (Double) -> Void

    @State private var map: MindMap?
    @State private var image: Image?
    @State private var point: MindMap.Point?
    @AppStorage("mindMapAsList") private var asList = false

    var body: some View {
        Group {
            if let map {
                VStack(spacing: 0) {
                    toolbar(map)
                    if asList {
                        MindMapOutline(map: map) { point = $0 }
                    } else {
                        // A new map starts with a fresh camera.
                        MindMapCanvas(map: map) { point = $0 }.id(map)
                    }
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
                    Text(model.processor.errors[item.id] ?? "Make one with \(model.engine.engineDescription), on this iPhone.")
                } actions: {
                    Button("Make a mind map") { Task { await remake() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!item.hasTranscript)
                }
            }
        }
        .task(id: item.hasMindMap) { load() }
        .onChange(of: model.processor.mindMapping) { _, _ in load() }
        .sheet(isPresented: Binding(get: { point != nil }, set: { if !$0 { point = nil } })) {
            if let point { details(point) }
        }
    }

    private func toolbar(_ map: MindMap) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(map.gist ?? "").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            Button { asList.toggle() } label: {
                Image(systemName: asList ? "point.3.connected.trianglepath.dotted" : "list.bullet")
            }
            .accessibilityLabel(asList ? "Show as a map" : "Show as a list")
            Menu {
                if let image {
                    ShareLink(item: image, preview: SharePreview(map.topic, image: image)) {
                        Label("Share as image", systemImage: "photo")
                    }
                }
                ShareLink(item: map.outline) { Label("Share as text", systemImage: "text.alignleft") }
                Button { Task { await remake() } } label: { Label("Redraw", systemImage: "arrow.clockwise") }
            } label: {
                if model.processor.mindMapping.contains(item.id) { ProgressView() } else { Image(systemName: "square.and.arrow.up") }
            }
            .disabled(model.processor.mindMapping.contains(item.id))
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func details(_ point: MindMap.Point) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(point.text).font(.title3.bold())
            if let detail = point.detail { Text(detail) }
            if let time = point.time {
                Button {
                    onPlay(time)
                    self.point = nil
                } label: {
                    Label("Play from \(TranscriptText.time(time))", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .presentationDetents([.height(240), .medium])
        .presentationDragIndicator(.visible)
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
        let open = Set(map.branches.indices)
        let layout = MindMapLayout(map: map, expanded: open) { MapStyle.size($0, in: map) }
        let renderer = ImageRenderer(content: MindMapDrawing(map: map, layout: layout, expanded: open)
            .background(Color(.systemBackground)))
        renderer.scale = 2
        image = renderer.uiImage.map { Image(uiImage: $0) }
    }
}
