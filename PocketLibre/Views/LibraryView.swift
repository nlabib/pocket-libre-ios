import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var path: [LibraryRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if query.isEmpty {
                    ForEach(groupedByDay, id: \.day) { group in
                        Section(group.day) {
                            ForEach(group.items) { item in
                                NavigationLink(value: LibraryRoute(item: item, seek: nil)) {
                                    LibraryRow(item: item)
                                }
                                .swipeActions {
                                    Button {
                                        model.processor.enqueue(item)
                                    } label: {
                                        Label("Process again", systemImage: "arrow.clockwise")
                                    }
                                    .tint(.blue)
                                }
                            }
                        }
                    }
                } else {
                    if hits.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                    ForEach(hits) { hit in
                        NavigationLink(value: LibraryRoute(item: hit.item, seek: hit.seconds)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hit.item.displayTitle).font(.subheadline.bold())
                                Text(hit.line).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                    }
                }
            }
            .overlay {
                if model.library.items.isEmpty && query.isEmpty {
                    ContentUnavailableView("No recordings yet",
                                           systemImage: "waveform",
                                           description: Text("Download recordings from the Pocket tab. They're saved to \(model.library.folderDescription)."))
                }
            }
            .navigationTitle("Library")
            .searchable(text: $query, prompt: "Search transcripts")
            .onChange(of: query) { _, newValue in
                hits = model.library.search(newValue)
            }
            .refreshable { model.library.refresh() }
            .navigationDestination(for: LibraryRoute.self) { route in
                RecordingDetailView(item: route.item, initialSeek: route.seek)
            }
        }
    }

    private var groupedByDay: [(day: String, items: [LibraryItem])] {
        let groups = Dictionary(grouping: model.library.items) { item -> String in
            if let date = item.startDate {
                return date.formatted(date: .complete, time: .omitted)
            }
            return item.date
        }
        return groups
            .map { (day: $0.key, items: $0.value.sorted { $0.timestamp > $1.timestamp }) }
            .sorted { ($0.items.first?.timestamp ?? "") > ($1.items.first?.timestamp ?? "") }
    }
}

struct LibraryRoute: Hashable {
    let item: LibraryItem
    let seek: Double?
}

private struct LibraryRow: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Palette.color(for: item.timestamp).opacity(0.18))
                Image(systemName: icon)
                    .foregroundStyle(Palette.color(for: item.timestamp))
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayTitle)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if let snippet = item.snippet {
                    Text(snippet)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    if let start = item.startDate {
                        Text(start.formatted(date: .omitted, time: .shortened))
                    }
                    if let seconds = item.durationSeconds {
                        Text(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                    }
                    if item.hasMindMap {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if model.processor.current == item.id, let status = model.processor.status {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(status.stage)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                } else if let error = model.processor.errors[item.id] {
                    Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if !item.hasTranscript && !model.processor.isPending(item.id) {
                Button {
                    model.processor.enqueue(item)
                } label: {
                    Image(systemName: "sparkles")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Transcribe and summarize")
            } else if model.processor.isPending(item.id) && model.processor.current != item.id {
                Image(systemName: "hourglass").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        if item.hasSummary { return "text.badge.checkmark" }
        if item.hasTranscript { return "text.alignleft" }
        return "waveform"
    }
}
