import SwiftUI

struct DeviceView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false

    private var device: PocketDevice { model.device }

    var body: some View {
        NavigationStack {
            List {
                if !model.hasSessionKey {
                    Section {
                        SetupCard()
                    }
                }

                Section {
                    ConnectionCard()
                }

                if model.syncing || model.processor.current != nil {
                    Section("Working") {
                        if let text = model.syncText {
                            Label(text, systemImage: "arrow.down.circle")
                        }
                        if let status = model.processor.status {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(status.stage, systemImage: "sparkles")
                                if let p = status.progress {
                                    ProgressView(value: p)
                                } else {
                                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            if !model.processor.queue.isEmpty {
                                Text("\(model.processor.queue.count) more waiting")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if device.isConnected {
                    Section {
                        if device.recordings.isEmpty {
                            Text("No recordings on the Pocket.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(device.recordings.reversed()) { recording in
                            DeviceRecordingRow(recording: recording)
                        }
                    } header: {
                        HStack {
                            Text("On the Pocket")
                            Spacer()
                            let count = model.newRecordings.count
                            if count > 0 { Text("\(count) new") }
                        }
                    }
                }
            }
            .navigationTitle(device.deviceName ?? "Pocket")
            .refreshable { await model.refreshDevice() }
            .toolbar {
                if device.isConnected {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button {
                                Task { await model.syncNew() }
                            } label: {
                                Label("Download new", systemImage: "arrow.down.circle")
                            }
                            .disabled(model.syncing)
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("Free up space on the Pocket…", systemImage: "trash")
                            }
                            .disabled(model.deletableRecordings.isEmpty || model.syncing)
                            Button {
                                device.disconnect()
                            } label: {
                                Label("Disconnect", systemImage: "xmark.circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete \(model.deletableRecordings.count) from the Pocket", role: .destructive) {
                    let targets = model.deletableRecordings
                    Task { await model.deleteFromDevice(targets) }
                }
            } message: {
                Text("Only recordings with a complete, verified copy on this iPhone are deleted. This can't be undone on the Pocket.")
            }
            .task {
                if model.hasSessionKey && !device.isConnected && device.phase == .disconnected {
                    await model.connect()
                }
            }
        }
    }

    private var deleteTitle: String {
        "Delete recordings that are safely on this iPhone?"
    }
}

private struct SetupCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Set up your Pocket", systemImage: "key.fill")
                .font(.headline)
            Text("Add the Pocket's session key, or pair a freshly reset Pocket, in Settings.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

private struct ConnectionCard: View {
    @Environment(AppModel.self) private var model
    private var device: PocketDevice { model.device }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(device.isConnected ? .green : .secondary)
                VStack(alignment: .leading) {
                    Text(title).font(.headline)
                    if let recording = device.recordingInProgress {
                        Text("Recording now (\(recording))").font(.caption).foregroundStyle(.red)
                    } else if let error = device.lastError, !device.isConnected {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if device.phase == .connecting { ProgressView() }
            }

            if device.isConnected {
                HStack(spacing: 16) {
                    StatusPill(icon: batteryIcon, text: device.status.battery.map { "\($0)%" } ?? "–")
                    StatusPill(icon: "cpu", text: device.status.firmware ?? "–")
                    if let free = device.status.freeMB, let total = device.status.totalMB {
                        StatusPill(icon: "internaldrive", text: "\(free / 1024 > 0 ? "\(free / 1024) GB" : "\(free) MB") free of \(total / 1024) GB")
                    }
                }
                if let used = device.status.usedFraction {
                    ProgressView(value: used).tint(used > 0.9 ? .orange : .accentColor)
                }
                Button {
                    Task { await model.syncNew() }
                } label: {
                    Label(model.newRecordings.isEmpty ? "Check for new recordings" : "Download \(model.newRecordings.count) new",
                          systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.syncing)
            } else {
                Button {
                    Task { await model.connect() }
                } label: {
                    Label("Connect", systemImage: "antenna.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.hasSessionKey || device.phase == .connecting)
                Text("Wake the Pocket and close the vendor app first; the Pocket takes one connection at a time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        switch device.phase {
        case .disconnected: "Not connected"
        case .connecting: "Connecting…"
        case .ready: "Connected"
        case .busy(let text): text
        }
    }

    private var icon: String {
        device.isConnected ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash"
    }

    private var batteryIcon: String {
        switch device.status.battery ?? -1 {
        case 75...: "battery.100"
        case 50..<75: "battery.75"
        case 25..<50: "battery.50"
        case 0..<25: "battery.25"
        default: "battery.0"
        }
    }
}

private struct StatusPill: View {
    let icon: String
    let text: String
    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

private struct DeviceRecordingRow: View {
    @Environment(AppModel.self) private var model
    let recording: DeviceRecording

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(recording.startDate?.formatted(date: .abbreviated, time: .shortened) ?? recording.timestamp)
                Text(Duration.seconds(recording.durationSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let progress = model.downloadProgress[recording.id] {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .frame(width: 28)
            } else if model.library.needsDownload(recording) {
                Button {
                    Task { await model.download([recording]) }
                } label: {
                    Image(systemName: "arrow.down.circle").font(.title3)
                }
                .buttonStyle(.borderless)
                .disabled(model.syncing)
            } else {
                Image(systemName: model.library.hasCompleteCopy(recording) ? "checkmark.circle.fill" : "checkmark.circle")
                    .foregroundStyle(.green)
                    .accessibilityLabel("On this iPhone")
            }
        }
    }
}
