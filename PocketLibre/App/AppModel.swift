import Foundation
import Observation

@MainActor
@Observable
final class AppSettings {
    /// The transcription choice for conversations that mix English and Bangla.
    static let mixedLanguageID = "en+bn"

    private let defaults = UserDefaults.standard

    var summaryStyle: SummaryStyle {
        didSet { defaults.set(summaryStyle.rawValue, forKey: "summaryStyle") }
    }
    /// Tell people apart by voice, and name the ones the app knows.
    var recognizeVoices: Bool {
        didSet { defaults.set(recognizeVoices, forKey: "recognizeVoices") }
    }
    var autoProcess: Bool {
        didSet { defaults.set(autoProcess, forKey: "autoProcess") }
    }
    /// Download new recordings as soon as the Pocket reports one finished,
    /// while the app is connected.
    var autoSyncOnRecord: Bool {
        didSet { defaults.set(autoSyncOnRecord, forKey: "autoSyncOnRecord") }
    }
    /// Use the Pocket's WiFi for longer recordings (needs a paid developer account).
    var useWiFi: Bool {
        didSet { defaults.set(useWiFi, forKey: "useWiFi") }
    }
    /// Transcription language; empty means the iPhone's language.
    var languageID: String {
        didSet { defaults.set(languageID, forKey: "languageID") }
    }

    init() {
        summaryStyle = SummaryStyle(rawValue: defaults.string(forKey: "summaryStyle") ?? "") ?? .meeting
        recognizeVoices = defaults.object(forKey: "recognizeVoices") as? Bool ?? true
        autoProcess = defaults.object(forKey: "autoProcess") as? Bool ?? true
        autoSyncOnRecord = defaults.object(forKey: "autoSyncOnRecord") as? Bool ?? true
        useWiFi = defaults.bool(forKey: "useWiFi")
        languageID = defaults.string(forKey: "languageID") ?? ""
    }
}

/// Owns everything and runs the multi-step jobs (sync, free up space, pair).
@MainActor
@Observable
final class AppModel {
    struct Banner: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    let settings: AppSettings
    let library: Library
    let engine: AIEngine
    let device: PocketDevice
    let processor: Processor
    let speechModels: SpeechModelStore
    let voices: VoiceBook
    let speakers: Speakers

    private(set) var sessionKey: String?
    private(set) var syncing = false
    private(set) var syncText: String?
    private(set) var downloadProgress: [String: Double] = [:]
    var banner: Banner?

    init() {
        let settings = AppSettings()
        let library = Library()
        let engine = AIEngine()
        self.settings = settings
        self.library = library
        self.engine = engine
        self.device = PocketDevice()
        let speechModels = SpeechModelStore()
        self.speechModels = speechModels
        let voices = VoiceBook()
        self.voices = voices
        let speakers = Speakers(library: library, book: voices)
        self.speakers = speakers
        self.processor = Processor(library: library, engine: engine, settings: settings, speechModels: speechModels,
                                   speakers: speakers)
        self.sessionKey = Keychain.string(for: "sessionKey")
        device.onRecordingFinished = { [weak self] in
            guard let self, self.settings.autoSyncOnRecord else { return }
            Task {
                // Give the device a moment to close the file.
                try? await Task.sleep(for: .seconds(2))
                await self.syncNew()
            }
        }
    }

    var hasSessionKey: Bool { sessionKey.map(SessionKey.isValid) ?? false }

    func setSessionKey(_ key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(trimmed, for: "sessionKey")
        sessionKey = trimmed?.isEmpty == false ? trimmed : nil
    }

    func show(_ text: String, error: Bool = false) {
        banner = Banner(text: text, isError: error)
    }

    /// Removes a recording from this iPhone, with what the app knows about its voices.
    func delete(_ item: LibraryItem) {
        do {
            try library.deleteLocal(item)
            voices.forgetRecording(item.id)
        } catch {
            show("Couldn't delete it: \(error.localizedDescription)", error: true)
        }
    }

    /// Puts a name to a speaker and says where else that person turned up.
    func name(_ label: String, as name: String, in item: LibraryItem) async {
        do {
            let found = try await speakers.name(label, as: name, in: item)
            if found > 0 { show("Also found \(name) in \(found) other recording\(found == 1 ? "" : "s").") }
        } catch {
            show("Couldn't save the name: \(error.localizedDescription)", error: true)
        }
    }

    // MARK: - Device

    func connect() async {
        guard let key = sessionKey, hasSessionKey else {
            show("Add your session key in Settings first.", error: true)
            return
        }
        do {
            try await device.connect(sessionKey: key)
            try await device.refreshStatus()
            try await device.refreshRecordings()
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func refreshDevice() async {
        guard device.ble.isConnected else { return await connect() }
        do {
            try await device.refreshStatus()
            try await device.refreshRecordings()
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    var newRecordings: [DeviceRecording] {
        device.recordings.filter { library.needsDownload($0) }
    }

    /// Download everything that isn't on the iPhone yet, then process it.
    func syncNew() async {
        guard !syncing else { return }
        if !device.ble.isConnected { await connect() }
        guard device.ble.isConnected else { return }
        do { try await device.refreshRecordings() } catch {
            show(error.localizedDescription, error: true)
            return
        }
        let pending = newRecordings
        guard !pending.isEmpty else {
            show("Everything on the Pocket is already on this iPhone.")
            return
        }
        await download(pending)
    }

    func download(_ recordings: [DeviceRecording]) async {
        guard let key = sessionKey, !syncing else { return }
        syncing = true
        let activity = BackgroundActivity("Downloading recordings")
        defer {
            syncing = false
            syncText = nil
            downloadProgress = [:]
            device.setBusy(nil)
            activity.end()
        }

        var remaining = recordings
        var saved: [LibraryItem] = []
        var failures: [String] = []

        // Longer recordings over WiFi when it's on and the firmware supports it.
        let firmware = device.status.firmware ?? ""
        let wifiCandidates = remaining.filter { $0.durationSeconds >= 120 }
        if settings.useWiFi, PocketConstants.wifiTransferSupported(firmware: firmware), !wifiCandidates.isEmpty {
            let wifi = WiFiTransfer(ble: device.ble) { [weak self] text in self?.syncText = text }
            do {
                device.setBusy("Starting WiFi transfer…")
                try await wifi.start(firmware: firmware)
                for recording in wifiCandidates {
                    syncText = "WiFi: \(recording.timestamp)"
                    device.setBusy("WiFi: \(recording.timestamp)")
                    let data = try await wifi.download(recording) { [weak self] p in
                        self?.downloadProgress[recording.id] = p
                    }
                    saved.append(try library.save(data, verified: true, for: recording))
                    remaining.removeAll { $0.id == recording.id }
                }
            } catch {
                show("WiFi transfer stopped: \(error.localizedDescription) Continuing over Bluetooth.", error: true)
            }
            await wifi.close()
        }

        for (index, recording) in remaining.enumerated() {
            syncText = "Downloading \(index + 1) of \(remaining.count)"
            do {
                let result = try await device.download(recording, sessionKey: key) { [weak self] p in
                    self?.downloadProgress[recording.id] = p
                }
                saved.append(try library.save(result.data, verified: result.verified, for: recording))
            } catch {
                failures.append("\(recording.timestamp): \(error.localizedDescription)")
                if !device.ble.isConnected { break }
            }
        }

        if settings.autoProcess {
            for item in saved { processor.enqueue(item) }
        }
        if failures.isEmpty {
            show("Downloaded \(saved.count) recording\(saved.count == 1 ? "" : "s").")
        } else {
            show("Downloaded \(saved.count); \(failures.count) failed. \(failures.first ?? "")", error: true)
        }
    }

    // MARK: - Free up space

    /// Recordings with a complete, verified copy on this iPhone.
    var deletableRecordings: [DeviceRecording] {
        device.recordings.filter { library.hasCompleteCopy($0) }
    }

    func deleteFromDevice(_ recordings: [DeviceRecording]) async {
        var deleted = 0
        var kept: [String] = []
        device.setBusy("Deleting from the Pocket…")
        defer { device.setBusy(nil) }
        for recording in recordings {
            // Re-check right before deleting: deleting can't be undone.
            guard library.hasCompleteCopy(recording) else {
                kept.append(recording.timestamp)
                continue
            }
            do {
                if try await device.delete(recording) == true { deleted += 1 } else { kept.append(recording.timestamp) }
            } catch {
                kept.append(recording.timestamp)
                if !device.ble.isConnected { break }
            }
        }
        show(kept.isEmpty ? "Deleted \(deleted) from the Pocket."
             : "Deleted \(deleted); kept \(kept.count) that couldn't be confirmed.", error: !kept.isEmpty)
    }

    // MARK: - Pairing

    /// Pair a hardware-reset Pocket with a fresh random key and save it.
    func pairNewDevice(_ pocket: DiscoveredPocket?) async throws {
        let key = SessionKey.generate()
        _ = try await device.pair(newKey: key, deviceID: pocket?.id) { [weak self] _ in
            self?.setSessionKey(key)
        }
        try? await device.refreshStatus()
        try? await device.refreshRecordings()
    }
}
