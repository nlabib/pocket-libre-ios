import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var path: [LibraryRoute] = []
    @State private var person: String?
    @State private var deleting: LibraryItem?
    @State private var renaming: LibraryItem?
    @State private var title = ""

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if query.isEmpty {
                    if !people.isEmpty { filters }
                    ForEach(groupedByDay, id: \.day) { group in
                        Section(group.day) {
                            ForEach(group.items) { row($0) }
                        }
                    }
                } else {
                    if hits.isEmpty { ContentUnavailableView.search(text: query) }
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
            .listStyle(.insetGrouped)
            .overlay {
                if model.library.items.isEmpty && query.isEmpty {
                    ContentUnavailableView("No recordings yet", systemImage: "waveform",
                                           description: Text("Download recordings from the Pocket tab. They're saved to \(model.library.folderDescription)."))
                }
            }
            .navigationTitle("Library")
            .searchable(text: $query, prompt: "Search titles and transcripts")
            .task(id: query) {
                // Wait for a pause in typing; this reads every transcript.
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { hits = model.library.search(query) }
            }
            .refreshable { model.library.refresh() }
            .navigationDestination(for: LibraryRoute.self) { route in
                RecordingDetailView(item: route.item, initialSeek: route.seek)
            }
            .confirmationDialog("Delete this recording and its transcript from this iPhone?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { item in
                Button("Delete from iPhone", role: .destructive) { model.delete(item) }
            } message: { _ in
                Text("The copy on the Pocket, if it's still there, isn't touched.")
            }
            .alert("Rename recording", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { item in
                TextField("Title", text: $title)
                Button("Rename") {
                    let new = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !new.isEmpty { try? model.library.rename(item, to: new) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func row(_ item: LibraryItem) -> some View {
        let pending = model.processor.isPending(item.id)
        return NavigationLink(value: LibraryRoute(item: item, seek: nil)) { LibraryRow(item: item) }
            .swipeActions(edge: .trailing) {
                // Not a destructive role: the row would vanish before the question is answered.
                Button("Delete", systemImage: "trash") { deleting = item }.tint(.red).disabled(pending)
            }
            .swipeActions(edge: .leading) {
                Button("Process", systemImage: "sparkles") { model.processor.enqueue(item) }.tint(.blue).disabled(pending)
            }
            .contextMenu {
                Button("Rename", systemImage: "pencil") {
                    title = item.displayTitle
                    renaming = item
                }
                Button(item.hasTranscript ? "Process again" : "Transcribe and summarize", systemImage: "sparkles") {
                    model.processor.enqueue(item)
                }
                .disabled(pending)
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = item }.disabled(pending)
            }
    }

    /// People with names, to show only their recordings.
    private var people: [String] {
        var time: [String: Double] = [:]
        for speaker in model.library.items.flatMap(\.speakers) where !SpeakerName.isUnnamed(speaker.name) {
            time[speaker.name, default: 0] += speaker.seconds
        }
        return time.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(people, id: \.self) { name in
                    let on = person == name
                    Button { withAnimation { person = on ? nil : name } } label: {
                        HStack(spacing: 6) {
                            Avatar(name: name, size: 24)
                            Text(name).font(.subheadline)
                        }
                        .padding(.leading, 5)
                        .padding(.trailing, 12)
                        .padding(.vertical, 5)
                        .background(on ? Color.accentColor.opacity(0.22) : Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private var groupedByDay: [(day: String, items: [LibraryItem])] {
        let shown = model.library.items.filter { item in
            guard let person, people.contains(person) else { return true }
            return item.speakers.contains { $0.name == person }
        }
        let groups = Dictionary(grouping: shown) { item -> String in
            guard let date = item.startDate else { return item.date }
            if Calendar.current.isDateInToday(date) { return "Today" }
            if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
            return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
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

struct LibraryRow: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.displayTitle)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let start = item.startDate {
                    Text(start.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let snippet = item.snippet {
                Text(snippet)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 10) {
                let names = item.speakers.map(\.name).filter { $0 != "Speaker" }
                if !names.isEmpty { AvatarStack(names: names) }
                if let seconds = item.durationSeconds {
                    Label(Double(seconds).spokenLength, systemImage: "waveform")
                }
                if item.hasMindMap {
                    Image(systemName: "point.3.connected.trianglepath.dotted").accessibilityLabel("Has a mind map")
                }
                Spacer(minLength: 0)
                if model.processor.isPending(item.id) && model.processor.current != item.id {
                    Image(systemName: "hourglass").accessibilityLabel("Waiting")
                } else if !item.hasTranscript && !model.processor.isPending(item.id) {
                    Button("Transcribe", systemImage: "sparkles") { model.processor.enqueue(item) }
                        .font(.caption.bold())
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if model.processor.current == item.id, let status = model.processor.status {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(status.stage)
                }
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            } else if let error = model.processor.errors[item.id] {
                Text(error).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
        }
        .padding(.vertical, 4)
    }
}
