import Foundation
import Network
import NetworkExtension

/// Fast transfer over the Pocket's own WiFi access point (firmware 1.7 / 1.8),
/// about 1 MB/s instead of tens of KB/s over Bluetooth. Port of pocket-libre's
/// WifiSession.
///
/// Joining the hidden network from inside the app needs the Hotspot
/// Configuration capability, which only paid Apple Developer accounts can
/// sign. Without it `start()` fails with a clear message and the app keeps
/// using Bluetooth.
///
/// The sequence, per PROTOCOL.md: subscribe to audio, APP&WIFIO, APP&WIFI for
/// the credentials, join, wait for MCU&WIFIS&1; then per file open TCP
/// 192.168.200.1:8475, APP&U&<date>&<ts>, APP&U&WIFI, read exactly <size> bytes.
@MainActor
final class WiFiTransfer {
    private let ble: PocketBLE
    private let log: (String) -> Void
    private var ssid: String?
    private var password: String?
    private var connections = 0
    private var filesPerSession = 1
    private var raised = false
    private var joined = false
    private var heartbeat: Task<Void, Never>?

    init(ble: PocketBLE, log: @escaping (String) -> Void) {
        self.ble = ble
        self.log = log
    }

    func start(firmware: String) async throws {
        filesPerSession = PocketConstants.filesPerAPSession(firmware: firmware)
        // The WiFi switch needs a running Bluetooth transfer, which only runs
        // while the audio characteristic has a subscriber.
        try await ble.startAudio()
        heartbeat = Task { [ble] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                try? await ble.write("WPING")
            }
        }
        try await bringUp(restart: false)
    }

    private func bringUp(restart: Bool) async throws {
        let waits: [Double] = [2, 5, 10]
        for (attempt, wait) in waits.enumerated() {
            if restart || attempt > 0 {
                _ = try? await ble.request("WIFIC", answer: "WIFIC", timeout: 5)
                raised = false
                if restart && attempt == 0 { leave() }
                try? await Task.sleep(for: .seconds(wait))
            }
            do {
                try await raiseAP()
                return
            } catch let error as APNotRaised {
                if attempt == waits.count - 1 || !ble.isConnected { throw PocketError.wifi(error.message) }
                log("The access point didn't come up; restarting it…")
            }
        }
    }

    private struct APNotRaised: Error { let message: String }

    private func raiseAP() async throws {
        let since = ble.mark()
        raised = true
        guard try await ble.request("WIFIO", answer: "WIFIO", timeout: 5) != nil else {
            throw APNotRaised(message: "The Pocket didn't acknowledge the WiFi request.")
        }
        if ssid == nil {
            guard let creds = try await ble.request("WIFI", answer: "WIFI", timeout: 5,
                                                    accept: { $0.contains("&") }),
                  let amp = creds.firstIndex(of: "&") else {
                throw PocketError.wifi("The Pocket didn't report its WiFi network.")
            }
            ssid = String(creds[..<amp])
            password = String(creds[creds.index(after: amp)...])
        }
        guard let ssid, let password else { return }
        log("Joining the Pocket's WiFi (\(ssid))…")

        let poll = Task { [ble] in
            while !Task.isCancelled {
                try? await ble.write("WIFIS")
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { poll.cancel() }

        try await join(ssid: ssid, password: password)
        joined = true
        guard await ble.waitFor("WIFIS", since: since, timeout: 90,
                                accept: { $0.trimmingCharacters(in: .whitespaces) == "1" }) != nil else {
            throw PocketError.wifi("The Pocket never saw this iPhone join its network.")
        }
        connections = 0
        log("On the Pocket's WiFi.")
    }

    private func join(ssid: String, password: String) async throws {
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        configuration.hidden = true
        configuration.joinOnce = true
        do {
            try await NEHotspotConfigurationManager.shared.apply(configuration)
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain {
            switch NEHotspotConfigurationError(rawValue: error.code) {
            case .alreadyAssociated:
                return
            case .userDenied:
                throw PocketError.wifi("You declined joining the Pocket's WiFi.")
            default:
                throw PocketError.wifi("Couldn't join the Pocket's WiFi (\(error.localizedDescription)). Joining it from the app needs the Hotspot Configuration capability, which requires a paid Apple Developer account; see the README. Bluetooth transfer still works.")
            }
        }
    }

    private func leave() {
        if let ssid, joined {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            joined = false
        }
    }

    /// Transfer one recording. A connection reset before any data is retried
    /// once on a fresh access point; any other failure fails the file.
    func download(_ recording: DeviceRecording, progress: @escaping (Double) -> Void) async throws -> Data {
        do {
            return try await downloadOnce(recording, progress: progress)
        } catch TransferSocket.Failure.droppedBeforeData {
            guard ble.isConnected else { throw PocketError.notConnected }
            log("The Pocket dropped the connection; trying again on a fresh access point…")
            connections = filesPerSession
            return try await downloadOnce(recording, progress: progress)
        }
    }

    private func downloadOnce(_ recording: DeviceRecording,
                              progress: @escaping (Double) -> Void) async throws -> Data {
        if connections >= filesPerSession {
            log("Restarting the access point for the next file…")
            try await bringUp(restart: true)
        }
        // The connection must be open BEFORE the switch: APP&U&WIFI with no
        // client connected hangs the device.
        let socket: TransferSocket
        do {
            socket = try await TransferSocket.open(host: PocketConstants.transferHost,
                                                   port: PocketConstants.transferPort, wait: 15)
        } catch {
            connections = filesPerSession
            throw error
        }
        connections += 1
        defer { socket.close() }
        do {
            guard let value = try await ble.request("U&\(recording.date)&\(recording.timestamp)", answer: "U",
                                                    timeout: 10,
                                                    accept: { !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
                  let size = Int(value), size > 0 else {
                throw PocketError.wifi("The Pocket didn't answer the file request.")
            }
            try? await Task.sleep(for: .milliseconds(300))
            let switched = ble.mark()
            try await ble.write("U&WIFI")
            let data = try await socket.receive(exactly: size, firstByteTimeout: 15, idleTimeout: 15,
                                                progress: progress)
            if await ble.waitFor("OFF", since: switched, timeout: 10) == nil {
                log("The Pocket didn't report the end of the transfer.")
            }
            return MP3.trimmedToFirstFrame(data)
        } catch {
            connections = filesPerSession
            throw error
        }
    }

    /// Lower the access point and leave its network. Safe to call more than once.
    func close() async {
        heartbeat?.cancel()
        heartbeat = nil
        if raised && ble.isConnected {
            _ = try? await ble.request("WIFIC", answer: "WIFIC", timeout: 5)
        }
        raised = false
        _ = ble.stopAudio()
        leave()
    }
}

/// One TCP connection to the Pocket's transfer port.
@MainActor
final class TransferSocket {
    enum Failure: LocalizedError {
        case couldNotConnect(String)
        case droppedBeforeData
        case cutShort(Int, Int)
        case stalled

        var errorDescription: String? {
            switch self {
            case .couldNotConnect(let why): "The Pocket's transfer port didn't accept a connection (\(why))."
            case .droppedBeforeData: "The Pocket closed the transfer before sending data."
            case .cutShort(let got, let want): "The WiFi transfer was cut short: \(got) of \(want) bytes."
            case .stalled: "The WiFi transfer stalled."
            }
        }
    }

    private let connection: NWConnection

    private init(connection: NWConnection) {
        self.connection = connection
    }

    /// Connect, retrying refusals for `wait` seconds: after a transfer the
    /// device refuses new connections for a few seconds before it listens again.
    static func open(host: String, port: UInt16, wait: Double) async throws -> TransferSocket {
        let deadline = Date().addingTimeInterval(wait)
        var last = "timed out"
        while true {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .wifi
            let connection = NWConnection(host: NWEndpoint.Host(host),
                                          port: NWEndpoint.Port(rawValue: port)!, using: parameters)
            switch await ready(connection, timeout: 3) {
            case .success:
                return TransferSocket(connection: connection)
            case .failure(let why):
                last = why
                connection.cancel()
            }
            if Date() >= deadline { throw Failure.couldNotConnect(last) }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private enum ReadyResult { case success, failure(String) }

    private static func ready(_ connection: NWConnection, timeout: Double) async -> ReadyResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<ReadyResult, Never>) in
            var finished = false
            let finish: (ReadyResult) -> Void = { result in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success)
                case .failed(let error): finish(.failure(error.localizedDescription))
                case .waiting(let error): finish(.failure(error.localizedDescription))
                case .cancelled: finish(.failure("cancelled"))
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(.failure("timed out")) }
        }
    }

    /// Read exactly `size` bytes: the raw MP3 file from byte 0. (A fixed
    /// 10-byte end marker follows; it's ignored.)
    func receive(exactly size: Int, firstByteTimeout: Double, idleTimeout: Double,
                 progress: @escaping (Double) -> Void) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(size + PocketConstants.endMarker.count)
        while buffer.count < size {
            let timeout = buffer.isEmpty ? firstByteTimeout : idleTimeout
            guard let chunk = try await receiveChunk(timeout: timeout) else {
                if buffer.isEmpty { throw Failure.droppedBeforeData }
                throw Failure.cutShort(buffer.count, size)
            }
            if chunk.isEmpty { continue }
            buffer.append(chunk)
            progress(min(Double(buffer.count) / Double(size), 1))
        }
        return buffer.prefix(size)
    }

    /// One chunk, or nil when the device closed the connection. Cancels the
    /// connection if nothing arrives within `timeout`.
    private func receiveChunk(timeout: Double) async throws -> Data? {
        let connection = self.connection
        var timedOut = false
        let watchdog = DispatchWorkItem {
            timedOut = true
            connection.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        let result: (Data?, Bool, String?) = await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, isComplete, error in
                continuation.resume(returning: (data, isComplete, error?.localizedDescription))
            }
        }
        if timedOut { throw Failure.stalled }
        let (data, isComplete, error) = result
        if let data, !data.isEmpty { return data }
        if isComplete || error != nil { return nil }
        return Data()
    }

    func close() {
        connection.cancel()
    }
}
