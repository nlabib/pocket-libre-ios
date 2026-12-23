import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showOnboarding = false

    var body: some View {
        @Bindable var settings = model.settings

        NavigationStack {
            Form {
                Section {
                    Picker("Language", selection: $settings.languageID) {
                        Text("iPhone language").tag("")
                        Text("English + Bangla (Banglish)").tag(AppSettings.mixedLanguageID)
                        ForEach(["en-US", "en-GB", "es-ES", "es-MX", "fr-FR", "de-DE", "it-IT", "pt-BR", "ja-JP", "ko-KR", "zh-CN"], id: \.self) { id in
                            Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
                        }
                    }
                    if settings.languageID == AppSettings.mixedLanguageID { SpeechModelStatusRow() }
                    Toggle("Recognize voices", isOn: $settings.recognizeVoices)
                    Toggle("Process new recordings automatically", isOn: $settings.autoProcess)
                } header: {
                    Text("Transcription")
                } footer: {
                    Text("English + Bangla uses two open models and spells the Bangla in English letters. Recognizing voices tells people apart and names the ones in your People tab.")
                }

                Section {
                    NavigationLink { AISettings() } label: {
                        SettingsLabel("Summaries and AI", icon: "sparkles", color: .purple, value: model.engine.engineDescription)
                    }
                    NavigationLink { PocketSettings() } label: {
                        SettingsLabel("Pocket", icon: "dot.radiowaves.left.and.right", color: .blue,
                                      value: model.hasSessionKey ? "Set up" : "Needs a key")
                    }
                    NavigationLink { StorageSettings() } label: {
                        SettingsLabel("Recordings folder", icon: "folder.fill", color: .orange,
                                      value: model.library.usesPickedFolder ? model.library.folderDescription : "In the app")
                    }
                    if let problem = model.library.folderProblem {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("Privacy") {
                    Label("Transcripts, voices, summaries, mind maps and answers are made on this iPhone.", systemImage: "lock.iphone")
                    Label("Voices are kept only on this iPhone, and left out of iCloud backups.", systemImage: "person.wave.2")
                    Label("Apple Intelligence runs only on-device here; this app never uses Private Cloud Compute.", systemImage: "cpu")
                    Label("The only downloads are the speech, speaker and summary models, once each from Hugging Face.", systemImage: "arrow.down.circle")
                }
                .font(.footnote)

                Section("About") {
                    LabeledContent("Version", value: version)
                    Button("Show setup again") {
                        UserDefaults.standard.set(false, forKey: "onboarded")
                        showOnboarding = true
                    }
                    Link("pocket-libre protocol notes", destination: URL(string: "https://github.com/shahcolate/pocket-libre/blob/main/PROTOCOL.md")!)
                }
            }
            .navigationTitle("Settings")
            .fullScreenCover(isPresented: $showOnboarding) { OnboardingView() }
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "1.0") (\(info?["CFBundleVersion"] as? String ?? "–"))"
    }
}

private struct SettingsLabel: View {
    let title: String
    let icon: String
    let color: Color
    let value: String

    init(_ title: String, icon: String, color: Color, value: String) {
        self.title = title
        self.icon = icon
        self.color = color
        self.value = value
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.footnote.bold())
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 8))
            Text(title)
            Spacer(minLength: 8)
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

private struct AISettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        @Bindable var engine = model.engine

        Form {
            Section {
                Picker("Model", selection: $engine.kind) {
                    ForEach(EngineKind.allCases) { Text($0.label).tag($0) }
                }
                if engine.kind == .apple {
                    let status = engine.appleStatus
                    Label(status.message, systemImage: status.available ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(status.available ? .green : .orange)
                } else {
                    Picker("Downloaded model", selection: $engine.hfModelID) {
                        ForEach(HFModelOption.all) { option in
                            Text(option.name).tag(option.id)
                        }
                    }
                    Text(engine.hfOption.detail).font(.footnote).foregroundStyle(.secondary)
                    HFModelStatusRow()
                }
            } footer: {
                Text("Writes the summaries, action items, mind maps and answers. It runs on this iPhone. A downloaded model comes from Hugging Face once and then works offline.")
            }
            Section {
                Picker("Summary style", selection: $settings.summaryStyle) {
                    ForEach(SummaryStyle.allCases) { Text($0.label).tag($0) }
                }
            }
        }
        .navigationTitle("Summaries and AI")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PocketSettings: View {
    @Environment(AppModel.self) private var model
    @State private var keyDraft = ""
    @State private var showKey = false
    @State private var showPairing = false

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section {
                HStack {
                    Group {
                        if showKey {
                            TextField("16-character session key", text: $keyDraft)
                        } else {
                            SecureField("16-character session key", text: $keyDraft)
                        }
                    }
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    Button { showKey.toggle() } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                }
                if !keyDraft.isEmpty && !SessionKey.isValid(keyDraft) {
                    Text("Session keys are 16 letters and digits.").font(.caption).foregroundStyle(.orange)
                }
                Button("Save key") {
                    model.setSessionKey(keyDraft)
                    model.device.disconnect()
                    model.show("Session key saved.")
                }
                .disabled(!SessionKey.isValid(keyDraft) || keyDraft == model.sessionKey)
                Button("Pair a reset Pocket…") { showPairing = true }
                if model.device.knownPeripheralID != nil {
                    Button("Forget this Pocket", role: .destructive) {
                        model.device.disconnect()
                        model.device.knownPeripheralID = nil
                    }
                }
            } header: {
                Text("Session key")
            } footer: {
                Text("The key is stored in the iPhone's Keychain. Its first 8 characters are also the Pocket's WiFi password, so keep it private. To keep using the vendor app too, use the key it pairs with (see the README); pairing here locks the vendor app out until the next reset.")
            }

            Section {
                Toggle("Download new recordings by itself", isOn: $settings.autoSyncOnRecord)
                    .onChange(of: settings.autoSyncOnRecord) { _, on in
                        if on { model.device.waitForReturn() } else { model.device.stopWaiting() }
                    }
                Toggle("Use the Pocket's WiFi for long recordings", isOn: $settings.useWiFi)
            } header: {
                Text("Transfer")
            } footer: {
                Text("The app connects when your Pocket is near and downloads what's new, also in the background. New recordings are transcribed while your iPhone is idle and charging, or when you open the app. Swiping the app away in the app switcher stops this until you open it again.\n\nBluetooth works on every account. WiFi is about 20× faster for recordings over two minutes (firmware 1.7 and 1.8), but joining the Pocket's network from the app needs the Hotspot Configuration capability, which only a paid Apple Developer account can sign. If it isn't available the app falls back to Bluetooth.")
            }
        }
        .navigationTitle("Pocket")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { keyDraft = model.sessionKey ?? "" }
        .onChange(of: model.sessionKey) { _, newValue in keyDraft = newValue ?? "" }
        .sheet(isPresented: $showPairing) { PairingView() }
    }
}

private struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @State private var pickingFolder = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Saving to", value: model.library.folderDescription)
                if let problem = model.library.folderProblem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                Button(model.library.usesPickedFolder ? "Choose a different folder…" : "Choose a folder in Files…") {
                    pickingFolder = true
                }
                if model.library.usesPickedFolder {
                    Button("Use the app's own folder instead") { model.library.useAppFolder() }
                }
            } header: {
                Text("Recordings folder")
            } footer: {
                Text("To keep everything on this iPhone, pick a folder you made under On My iPhone: it survives reinstalling or deleting the app, and choosing it again after a reinstall brings the whole library back. A folder in iCloud Drive also works, but iCloud keeps a copy on Apple's servers.")
            }
        }
        .navigationTitle("Recordings folder")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                do {
                    try model.library.usePickedFolder(url)
                    model.show("Saving recordings to \(url.lastPathComponent).")
                } catch {
                    model.show("Couldn't use that folder: \(error.localizedDescription)", error: true)
                }
            case .failure(let error):
                model.show(error.localizedDescription, error: true)
            }
        }
    }
}

/// Download, progress and removal of the English + Bangla speech models.
struct SpeechModelStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.speechModels
        switch store.state {
        case .missing:
            Button { store.install() } label: {
                Label("Download speech models (2.1 GB, use WiFi)", systemImage: "arrow.down.circle")
            }
        case .working(let text, let fraction):
            VStack(alignment: .leading) {
                Text(text).font(.footnote)
                ProgressView(value: fraction)
                HStack {
                    Text("Keep the app open.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { store.cancel() }.font(.caption).buttonStyle(.borderless)
                }
            }
        case .ready:
            HStack {
                Label("English + Bangla models ready", systemImage: "checkmark.circle.fill")
                    .font(.footnote).foregroundStyle(.green)
                Spacer()
                Button("Remove", role: .destructive) { store.remove() }.font(.footnote).buttonStyle(.borderless)
            }
        case .failed(let why):
            VStack(alignment: .leading, spacing: 6) {
                Text(why).font(.footnote).foregroundStyle(.orange)
                Button("Try again") { store.install() }
            }
        }
    }
}

struct HFModelStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.engine
        switch engine.hfState {
        case .notDownloaded:
            Button {
                Task { try? await engine.loadHFModel(anyway: true) }
            } label: {
                Label("Download model (use WiFi)", systemImage: "arrow.down.circle")
            }
        case .downloading(let fraction):
            VStack(alignment: .leading) {
                Text("Downloading… \(Int(fraction * 100))%").font(.footnote)
                ProgressView(value: fraction)
            }
        case .downloaded:
            HStack {
                Label("Downloaded", systemImage: "checkmark.circle").foregroundStyle(.green)
                Spacer()
                Button("Load now") { Task { try? await engine.loadHFModel(anyway: true) } }
                    .buttonStyle(.borderless)
            }
            .font(.footnote)
        case .loaded:
            HStack {
                Label("Loaded and ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Spacer()
                Button("Unload") { engine.unloadHFModel() }
                    .buttonStyle(.borderless)
            }
            .font(.footnote)
        case .failed(let why):
            VStack(alignment: .leading, spacing: 6) {
                Text(why).font(.footnote).foregroundStyle(.orange)
                Button("Try again") { Task { try? await engine.loadHFModel(anyway: true) } }
            }
        }
    }
}

struct PairingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var found: [DiscoveredPocket] = []
    @State private var selected: DiscoveredPocket?
    @State private var scanning = false
    @State private var pairing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("1. Hardware-reset the Pocket: triple-click the side button (the LED blinks red), then press and hold it until the red blinking stops. The LED then pulses blue.")
                    Text("2. Make sure no phone or app is connected to it.")
                    Text("3. Find it below and tap Pair.")
                } footer: {
                    Text("A reset Pocket accepts the first key it's sent and refuses every other key afterwards. This gives it a new random key, saved on this iPhone. The vendor app won't be able to connect until the Pocket is reset again.")
                }
                Section("Nearby") {
                    if scanning { ProgressView() }
                    ForEach(found) { pocket in
                        Button {
                            selected = pocket
                        } label: {
                            HStack {
                                Text(pocket.name)
                                Spacer()
                                if selected == pocket { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Button(found.isEmpty ? "Look for Pockets" : "Look again") {
                        Task { await scan() }
                    }
                    .disabled(scanning || pairing)
                }
                if let error {
                    Section { Text(error).foregroundStyle(.orange) }
                }
            }
            .navigationTitle("Pair a Pocket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if pairing {
                        ProgressView()
                    } else {
                        Button("Pair") { Task { await pair() } }
                            .disabled(selected == nil)
                    }
                }
            }
            .task { await scan() }
        }
    }

    private func scan() async {
        scanning = true
        defer { scanning = false }
        do {
            found = try await model.device.ble.scan(seconds: 5)
            if selected == nil { selected = found.first }
            error = found.isEmpty ? "No Pocket found. Is it awake and not connected to a phone?" : nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pair() async {
        pairing = true
        defer { pairing = false }
        do {
            try await model.pairNewDevice(selected)
            model.show("Paired. The new key is saved on this iPhone.")
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
