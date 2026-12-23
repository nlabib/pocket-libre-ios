import SwiftUI
import UniformTypeIdentifiers

/// First launch: privacy promise, where files go, the Pocket, and the AI.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var keyDraft = ""
    @State private var pickingFolder = false
    @State private var showPairing = false

    var body: some View {
        @Bindable var engine = model.engine

        VStack(spacing: 0) {
            TabView(selection: $page) {
                welcome.tag(0)
                storage.tag(1)
                pocket.tag(2)
                ai(engine: $engine.kind).tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button {
                if page < 3 {
                    withAnimation { page += 1 }
                } else {
                    finish()
                }
            } label: {
                Text(page < 3 ? "Continue" : "Start using Pocket Pal")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .padding()
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                do {
                    try model.library.usePickedFolder(url)
                } catch {
                    model.show("Couldn't use that folder: \(error.localizedDescription)", error: true)
                }
            }
        }
        .sheet(isPresented: $showPairing) { PairingView() }
        .onAppear { keyDraft = model.sessionKey ?? "" }
        .interactiveDismissDisabled()
    }

    private func finish() {
        if SessionKey.isValid(keyDraft), keyDraft != model.sessionKey {
            model.setSessionKey(keyDraft)
        }
        UserDefaults.standard.set(true, forKey: "onboarded")
        dismiss()
    }

    // MARK: - Pages

    private var welcome: some View {
        OnboardingPage(icon: "lock.iphone", title: "Your recordings stay on your iPhone") {
            VStack(alignment: .leading, spacing: 14) {
                Point(icon: "antenna.radiowaves.left.and.right", text: "Recordings come straight off your Pocket over Bluetooth.")
                Point(icon: "waveform", text: "A speech model on this iPhone writes the transcript. For English mixed with Bangla, choose it in Settings.")
                Point(icon: "person.wave.2", text: "Name someone once, and the app knows their voice in later recordings.")
                Point(icon: "sparkles", text: "Summaries, action items and mind maps come from an AI model running on this iPhone.")
                Point(icon: "icloud.slash", text: "No account, no subscription, nothing uploaded.")
            }
        }
    }

    private var storage: some View {
        OnboardingPage(icon: "folder", title: "Where should files go?") {
            VStack(alignment: .leading, spacing: 14) {
                Text("For files that stay on this iPhone and survive reinstalling the app: tap the button, open **On My iPhone**, create a folder (for example \"Pocket Recordings\"), and choose it.")
                    .font(.subheadline)
                Button {
                    pickingFolder = true
                } label: {
                    Label(model.library.usesPickedFolder ? "Saving to \(model.library.folderDescription)" : "Choose a folder…",
                          systemImage: model.library.usesPickedFolder ? "checkmark.circle.fill" : "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                Text("Skip this and files go to the app's own folder, which is deleted if you delete the app. Avoid iCloud Drive if you don't want copies on Apple's servers.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var pocket: some View {
        OnboardingPage(icon: "key", title: "Connect your Pocket") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Paste the Pocket's 16-character session key, or pair a freshly reset Pocket so it gets a new key of its own.")
                    .font(.subheadline)
                SecureField("Session key", text: $keyDraft)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                if !keyDraft.isEmpty && !SessionKey.isValid(keyDraft) {
                    Text("Session keys are 16 letters and digits.").font(.caption).foregroundStyle(.orange)
                }
                Button("Pair a reset Pocket instead…") { showPairing = true }
                if model.hasSessionKey {
                    Label("A key is saved.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        }
    }

    private func ai(engine kind: Binding<EngineKind>) -> some View {
        OnboardingPage(icon: "cpu", title: "Pick the on-device AI") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Model", selection: kind) {
                    Text("Apple Intelligence").tag(EngineKind.apple)
                    Text("Hugging Face").tag(EngineKind.huggingFace)
                }
                .pickerStyle(.segmented)
                if kind.wrappedValue == .apple {
                    let status = model.engine.appleStatus
                    Text("Built into iOS, nothing to download. Best for recordings up to about 20 minutes.")
                        .font(.subheadline)
                    Label(status.message, systemImage: status.available ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(status.available ? .green : .orange)
                } else {
                    Text("\(model.engine.hfOption.name): \(model.engine.hfOption.detail) Downloaded once, then works offline. Handles long meetings better.")
                        .font(.subheadline)
                    HFModelStatusRow()
                }
                Text("You can change this any time in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct OnboardingPage<Content: View>: View {
    let icon: String
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: icon)
                    .font(.system(size: 48, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 48)
                Text(title)
                    .font(.largeTitle.bold())
                content
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Point: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            Text(text)
        }
    }
}
