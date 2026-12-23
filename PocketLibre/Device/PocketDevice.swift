import Foundation
import Observation
import UIKit

struct DeviceStatus: Equatable {
    var battery: Int?
    var firmware: String?
    var wifiFirmware: String?
    var freeMB: Int?
    var totalMB: Int?

    var usedFraction: Double? {
        guard let freeMB, let totalMB, totalMB > 0 else { return nil }
        return Double(totalMB - freeMB) / Double(totalMB)
    }
}

/// The result of one BLE download.
struct DownloadResult {
    let data: Data
    /// The device announced a size and exactly that many bytes arrived. Only
    /// verified downloads may later justify deleting the recording from the device.
    let verified: Bool
    let duplicateBytes: Int
}

/// High-level operations on the Pocket, mirroring pocket-libre's
/// PocketCommander and download_checked.
@MainActor
@Observable
final class PocketDevice {
    enum Phase: Equatable {
        case disconnected
        case connecting
        case ready
        case busy(String)
    }

    private(set) var phase: Phase = .disconnected
    private(set) var status = DeviceStatus()
    private(set) var recordings: [DeviceRecording] = []
    private(set) var deviceName: String?
    private(set) var lastError: String?
    /// Name of a recording the device reports as being recorded right now.
    private(set) var recordingInProgress: String?

    @ObservationIgnored let ble = PocketBLE()
    @ObservationIgnored private var authenticated = false
    @ObservationIgnored var onRecordingFinished: (() -> Void)?
    /// The Pocket came back in reach by itself; log in and see what's new.
    @ObservationIgnored var onReturn: (() -> Void)?
    /// Whether to connect by itself when the Pocket is near.
    @ObservationIgnored var mayWait: () -> Bool = { false }
    @ObservationIgnored private var pairing = false
    @ObservationIgnored private var connectedAt: Date?

    private let knownIDKey = "pocket.peripheralID"

    var knownPeripheralID: UUID? {
        get { UserDefaults.standard.string(forKey: knownIDKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: knownIDKey) }
    }

    /// Observable connection state for the UI (`ble` itself isn't observed).
    var isConnected: Bool {
        switch phase {
        case .ready, .busy: true
        case .disconnected, .connecting: false
        }
    }

    init() {
        ble.onDisconnect = { [weak self] in
            guard let self else { return }
            let wasConnecting = self.phase == .connecting
            self.authenticated = false
            self.phase = .disconnected
            // While connecting, connect() decides what happens next. If the Pocket
            // keeps hanging up straight away, don't keep both batteries busy.
            if !wasConnecting {
                let brief = self.connectedAt.map { Date().timeIntervalSince($0) < 60 } ?? true
                self.waitForReturn(delay: brief ? 60 : 0)
            }
        }
        ble.onReady = { [weak self] in self?.waitForReturn() }
        ble.onReturn = { [weak self] in self?.onReturn?() }
        ble.onMessage = { [weak self] message in
            guard let self else { return }
            if let name = PocketMessages.value(of: message, name: "STA") {
                self.recordingInProgress = name
            } else if message == "MCU&STO" {
                self.recordingInProgress = nil
                self.onRecordingFinished?()
            }
        }
    }

    // MARK: - Connection

    private let disconnectedKey = "pocket.disconnectedByUser"

    /// Connect by itself the next time the Pocket is near, even in the background.
    func waitForReturn(delay: Int = 0) {
        guard mayWait(), !pairing, !authenticated, phase == .disconnected, let id = knownPeripheralID,
              !UserDefaults.standard.bool(forKey: disconnectedKey) else { return }
        ble.waitForReturn(of: id, delay: delay)
    }

    func stopWaiting() {
        if phase == .disconnected { ble.stopWaiting() }
    }

    /// Connect and authenticate with `sessionKey`.
    func connect(sessionKey: String) async throws {
        if ble.isConnected && authenticated { phase = .ready; return }
        phase = .connecting
        lastError = nil
        do {
            let id = try await ble.connect(knownID: knownPeripheralID)
            switch try await login(sessionKey) {
            case .some(true): break
            case .some(false):
                ble.disconnect()
                throw PocketError.authFailed
            case .none:
                ble.disconnect()
                throw PocketError.noReply("the session key")
            }
            knownPeripheralID = id
            authenticated = true
            connectedAt = Date()
            UserDefaults.standard.set(false, forKey: disconnectedKey)
            deviceName = ble.deviceName
            phase = .ready
            // Recordings are named after the device clock; keep it on UTC like the vendor app.
            _ = try? await ble.request("T&\(RecordingName.deviceClockString())", answer: "T", timeout: 3)
        } catch {
            phase = .disconnected
            lastError = error.localizedDescription
            if case PocketError.authFailed = error {
                // Trying the same key again won't help.
                UserDefaults.standard.set(true, forKey: disconnectedKey)
            }
            connectedAt = nil
            ble.disconnect()
            waitForReturn(delay: 60)
            throw error
        }
    }

    /// The user's own choice, so it stays that way until they connect again.
    func disconnect() {
        UserDefaults.standard.set(true, forKey: disconnectedKey)
        ble.disconnect()
        authenticated = false
        phase = .disconnected
    }

    /// APP&SK&<key>: true for OK, false for ERR, nil if no answer came in time.
    private func login(_ key: String) async throws -> Bool? {
        let since = ble.mark()
        try await ble.write("SK&\(key)")
        let value = await ble.waitFor("SK", since: since, timeout: 5) { $0 == "OK" || $0 == "ERR" }
        switch value {
        case "OK": return true
        case "ERR": return false
        default: return nil
        }
    }

    /// Pair a hardware-reset Pocket with a new key of its own. After a reset the
    /// device accepts the first key it is sent and refuses every other one. It
    /// drops that first connection about a second later, so we reconnect and
    /// check the key works before reporting success.
    /// `onAccepted` runs the moment the device takes the key, before anything
    /// else can fail, so the caller can save it: from then on the device
    /// refuses every other key.
    func pair(newKey: String, deviceID: UUID?, onAccepted: (UUID) -> Void) async throws -> UUID {
        pairing = true
        phase = .connecting
        defer {
            pairing = false
            if phase == .connecting { phase = .disconnected }
        }
        if let deviceID { knownPeripheralID = deviceID }
        let id = try await ble.connect(knownID: deviceID)
        guard try await login(newKey) == true else {
            ble.disconnect()
            throw PocketError.transfer("The Pocket refused the new key. It only takes a new key right after a hardware reset: triple-click the side button, then hold it until the red blinking stops.")
        }
        onAccepted(id)
        try? await Task.sleep(for: .seconds(3))
        ble.disconnect()
        try? await Task.sleep(for: .seconds(2))
        knownPeripheralID = id
        authenticated = false
        try await connect(sessionKey: newKey)
        return id
    }

    // MARK: - Status

    func refreshStatus() async throws {
        try requireReady()
        var s = DeviceStatus()
        if let v = try await ble.request("BAT", answer: "BAT") { s.battery = Int(v) }
        if let v = try await ble.request("FW", answer: "FW") { s.firmware = v.trimmingCharacters(in: .whitespaces) }
        if let v = try await ble.request("WF", answer: "WF") { s.wifiFirmware = v.trimmingCharacters(in: .whitespaces) }
        if let v = try await ble.request("SPACE", answer: "SPA", accept: { $0.contains("&") }) {
            let parts = v.split(separator: "&").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2 { s.freeMB = parts[0]; s.totalMB = parts[1] }
        }
        status = s
    }

    // MARK: - Listing

    func refreshRecordings() async throws {
        try requireReady()
        phase = .busy("Listing recordings…")
        defer { if case .busy = phase { phase = ble.isConnected ? .ready : .disconnected } }
        recordings = try await listAll()
    }

    private func listDates() async throws -> [String] {
        let since = ble.mark()
        try await ble.write("LIST_DIRS")
        // Ends with MCU&DIRS_SUM&<count>; fall back to whatever came if it doesn't.
        _ = await ble.waitFor("DIRS_SUM", since: since, timeout: 6)
        try? await Task.sleep(for: .milliseconds(200))
        var seen = Set<String>()
        return ble.messages(since: since)
            .compactMap { PocketMessages.value(of: $0, name: "DIRS") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { PocketMessages.isSafeID($0) && seen.insert($0).inserted }
    }

    /// The complete listing of one date, or nil if none arrived.
    func listDate(_ date: String, tries: Int = 2) async throws -> [DeviceRecording]? {
        for attempt in 0..<tries {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            let since = ble.mark()
            try await ble.write("LIST&\(date)")
            guard await ble.waitFor("LIST", since: since, timeout: 8) != nil else { continue }
            try? await Task.sleep(for: .milliseconds(150))
            let (recs, complete) = PocketMessages.parseListing(ble.messages(since: since))
            if complete { return recs }
        }
        return nil
    }

    private func listAll() async throws -> [DeviceRecording] {
        var all: [DeviceRecording] = []
        for date in try await listDates() {
            if let recs = try await listDate(date) {
                all.append(contentsOf: recs)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return all.sorted { $0.sortKey < $1.sortKey }
    }

    // MARK: - BLE download

    /// Download one recording over BLE, retrying on a dropped or short transfer.
    /// A partial transfer is never returned.
    func download(_ recording: DeviceRecording, sessionKey: String, maxAttempts: Int = 3,
                  progress: @escaping (Double) -> Void) async throws -> DownloadResult {
        var lastProblem = "No data received."
        var unverified: DownloadResult?
        for attempt in 1...maxAttempts {
            if attempt > 1 {
                try? await Task.sleep(for: .seconds(3))
                if !ble.isConnected || !authenticated {
                    try? await connect(sessionKey: sessionKey)
                }
            }
            guard ble.isConnected, authenticated else { lastProblem = "The Pocket disconnected."; continue }
            do {
                let result = try await downloadOnce(recording, progress: progress)
                if result.verified { return result }
                unverified = result
                lastProblem = "The Pocket didn't announce the size, so the transfer couldn't be checked."
            } catch {
                lastProblem = error.localizedDescription
            }
        }
        if let unverified { return unverified }
        throw PocketError.transfer(lastProblem)
    }

    private func downloadOnce(_ recording: DeviceRecording,
                              progress: @escaping (Double) -> Void) async throws -> DownloadResult {
        phase = .busy("Downloading \(recording.timestamp)…")
        defer { if case .busy = phase { phase = ble.isConnected ? .ready : .disconnected } }

        try await ble.startAudio()
        let since = ble.mark()
        try await ble.write("U&\(recording.date)&\(recording.timestamp)")
        let sizeValue = await ble.waitFor("U", since: since, timeout: 10) {
            !$0.isEmpty && $0.allSatisfy(\.isNumber)
        }
        let expected = Int(sizeValue ?? "") ?? 0
        let estimate = max(expected, recording.estimatedBytes, 1)

        var lastReceived = -1
        var lastGrowth = Date()
        while true {
            try Task.checkCancellation()
            guard ble.isConnected else { break }
            let received = ble.audioSnapshot?.receivedBytes ?? 0
            if received != lastReceived {
                lastReceived = received
                lastGrowth = Date()
                progress(min(Double(received) / Double(estimate), 1))
            }
            if expected > 0 && received >= expected { break }
            // MCU&OFF ends the transfer; give stragglers a moment.
            if ble.messages(since: since).contains("MCU&OFF"),
               Date().timeIntervalSince(lastGrowth) > 1 { break }
            if Date().timeIntervalSince(lastGrowth) > 25 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let disconnected = !ble.isConnected
        guard let collected = ble.stopAudio(), !collected.data.isEmpty else {
            throw PocketError.transfer("No audio arrived.")
        }
        if disconnected || collected.receivedBytes < expected {
            throw PocketError.transfer("Incomplete transfer: \(collected.receivedBytes) of \(expected) bytes.")
        }
        let data = MP3.trimmedToFirstFrame(collected.data)
        if recording.durationSeconds > 0, data.count < recording.estimatedBytes / 2 {
            throw PocketError.transfer("Short transfer: \(data.count) bytes, expected about \(recording.estimatedBytes).")
        }
        return DownloadResult(data: data,
                              verified: expected > 0 && collected.receivedBytes == expected,
                              duplicateBytes: collected.duplicateBytes)
    }

    // MARK: - Deleting

    /// Delete a recording. True once it's gone from a complete listing of its
    /// date, false if still listed, nil if no complete listing came back.
    func delete(_ recording: DeviceRecording) async throws -> Bool? {
        try requireReady()
        let since = ble.mark()
        try await ble.write("D&\(recording.date)&\(recording.timestamp)")
        _ = await ble.waitFor("D", since: since, timeout: 5)
        guard let remaining = try await listDate(recording.date) else { return nil }
        let gone = !remaining.contains { $0.timestamp == recording.timestamp }
        if gone { recordings.removeAll { $0.id == recording.id } }
        return gone
    }

    // MARK: -

    func setBusy(_ text: String?) {
        if let text { phase = .busy(text) } else { phase = ble.isConnected ? .ready : .disconnected }
    }

    private func requireReady() throws {
        guard ble.isConnected, authenticated else { throw PocketError.notConnected }
    }
}

/// Keeps the app running briefly when it goes to the background mid-transfer.
@MainActor
final class BackgroundActivity {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}
