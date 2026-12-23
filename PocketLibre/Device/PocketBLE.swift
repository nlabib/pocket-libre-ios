import CoreBluetooth
import Foundation
import os

enum PocketError: LocalizedError {
    case bluetoothOff
    case bluetoothUnauthorized
    case notFound
    case connectFailed(String)
    case notConnected
    case serviceMissing
    case noReply(String)
    case authFailed
    case transfer(String)
    case wifi(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: "Bluetooth is off. Turn it on in Control Center."
        case .bluetoothUnauthorized: "Pocket Pal isn't allowed to use Bluetooth. Allow it in Settings › Privacy & Security › Bluetooth."
        case .notFound: "No Pocket found nearby. Wake it (press the button), keep it close, and make sure the vendor app isn't connected to it."
        case .connectFailed(let why): "Couldn't connect to the Pocket: \(why)"
        case .notConnected: "The Pocket disconnected."
        case .serviceMissing: "This doesn't look like a Pocket (its command service is missing)."
        case .noReply(let command): "The Pocket didn't answer \(command)."
        case .authFailed: "The Pocket refused the session key."
        case .transfer(let why): why
        case .wifi(let why): why
        }
    }
}

/// A nearby Pocket found while scanning.
struct DiscoveredPocket: Identifiable, Hashable {
    let id: UUID
    let name: String
    var rssi: Int
}

/// Low-level CoreBluetooth link to one Pocket: connect, write APP& commands,
/// keep a log of every MCU& reply, and stream audio to a collector.
///
/// Everything runs on the main actor; CoreBluetooth delivers its callbacks on
/// the main queue. Waits are short polling loops on purpose: they are easy to
/// reason about and can't leak continuations when the link drops.
@MainActor
final class PocketBLE: NSObject {
    private let log = Logger(subsystem: "PocketLibre", category: "BLE")

    private var central: CBCentralManager!
    private(set) var managerState: CBManagerState = .unknown
    private(set) var peripheral: CBPeripheral?
    private var replyCharacteristic: CBCharacteristic?
    private var audioCharacteristic: CBCharacteristic?
    private(set) var discovered: [UUID: DiscoveredPocket] = [:]
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var connectError: String?

    /// Every MCU& message received, in order. Never cleared during a
    /// connection, so replies that arrive on their own schedule can be waited
    /// for with `mark()` / `waitFor(...)`.
    private(set) var messages: [String] = []
    private var audioCollector: BLEAudioCollector?
    private(set) var audioPacketCount = 0

    /// Called for every reply, including unsolicited ones (MCU&STA, MCU&STO…).
    var onMessage: ((String) -> Void)?
    /// Called when the link drops.
    var onDisconnect: (() -> Void)?
    /// Called when Bluetooth is ready, also after iOS started the app for it.
    var onReady: (() -> Void)?
    /// Called when a Pocket we were waiting for is back. Not logged in yet.
    var onReturn: (() -> Void)?
    private var waitingFor: UUID?
    /// iOS handed back a link that's still up, from before it stopped the app.
    private var restored = false

    var isConnected: Bool {
        peripheral?.state == .connected && replyCharacteristic != nil
    }

    var deviceName: String? { peripheral?.name }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true,
                                             // Lets iOS start the app again when the Pocket turns up.
                                             CBCentralManagerOptionRestoreIdentifierKey: "PocketBLE"])
    }

    // MARK: - Small helpers

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func waitPoweredOn(timeout: Double = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while managerState == .unknown || managerState == .resetting {
            if Date() > deadline { break }
            await pause(0.05)
        }
        switch managerState {
        case .poweredOn: return
        case .unauthorized: throw PocketError.bluetoothUnauthorized
        default: throw PocketError.bluetoothOff
        }
    }

    // MARK: - Scanning and connecting

    /// Scan for Pockets for `seconds`, returning what was found (strongest first).
    func scan(seconds: Double) async throws -> [DiscoveredPocket] {
        try await waitPoweredOn()
        discovered.removeAll()
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        await pause(seconds)
        central.stopScan()
        return discovered.values.sorted { $0.rssi > $1.rssi }
    }

    /// Connect to the Pocket with `knownID` if iOS still knows it, otherwise to
    /// the strongest Pocket a scan finds. Returns its identifier.
    @discardableResult
    func connect(knownID: UUID?, scanSeconds: Double = 6, timeout: Double = 15) async throws -> UUID {
        try await waitPoweredOn()
        if isConnected, let peripheral { return peripheral.identifier }
        waitingFor = nil

        var target: CBPeripheral?
        if let knownID {
            target = central.retrievePeripherals(withIdentifiers: [knownID]).first
        }
        if target == nil {
            discovered.removeAll()
            central.scanForPeripherals(withServices: nil, options: nil)
            let deadline = Date().addingTimeInterval(scanSeconds)
            while Date() < deadline {
                if let knownID, discoveredPeripherals[knownID] != nil, discovered[knownID] != nil {
                    break
                }
                if knownID == nil, !discovered.isEmpty, Date() > deadline.addingTimeInterval(-scanSeconds + 2) {
                    break
                }
                await pause(0.1)
            }
            central.stopScan()
            if let knownID, let p = discoveredPeripherals[knownID], discovered[knownID] != nil {
                target = p
            } else if let best = discovered.values.max(by: { $0.rssi < $1.rssi }) {
                target = discoveredPeripherals[best.id]
            }
        }
        guard let target else { throw PocketError.notFound }

        messages.removeAll()
        replyCharacteristic = nil
        audioCharacteristic = nil
        connectError = nil
        peripheral = target
        target.delegate = self
        central.connect(target, options: nil)

        let deadline = Date().addingTimeInterval(timeout)
        while target.state != .connected {
            if let connectError { throw PocketError.connectFailed(connectError) }
            if Date() > deadline {
                central.cancelPeripheralConnection(target)
                throw PocketError.notFound
            }
            await pause(0.05)
        }

        target.discoverServices([PocketUUID.service])
        while replyCharacteristic == nil || audioCharacteristic == nil {
            if target.state != .connected { throw PocketError.notConnected }
            if Date() > deadline {
                central.cancelPeripheralConnection(target)
                throw PocketError.serviceMissing
            }
            await pause(0.05)
        }

        guard let reply = replyCharacteristic else { throw PocketError.serviceMissing }
        target.setNotifyValue(true, for: reply)
        while !reply.isNotifying {
            if target.state != .connected { throw PocketError.notConnected }
            if Date() > deadline { throw PocketError.connectFailed("replies could not be enabled") }
            await pause(0.05)
        }
        log.info("Connected to \(target.name ?? "Pocket", privacy: .public)")
        return target.identifier
    }

    func disconnect() {
        waitingFor = nil
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
    }

    /// Ask iOS to connect whenever this Pocket is in reach. The request has no
    /// time limit and also holds while the app is in the background.
    func waitForReturn(of id: UUID, delay: Int = 0) {
        guard managerState == .poweredOn, waitingFor != id,
              let target = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        peripheral = target
        target.delegate = self
        if restored, target.state == .connected {
            restored = false
            onReturn?()
            return
        }
        restored = false
        guard target.state == .disconnected || target.state == .connecting else {
            // Still hanging up. Wait for that, or it would look like a return.
            Task {
                await pause(1)
                if peripheral === target, !isConnected { waitForReturn(of: id, delay: delay) }
            }
            return
        }
        waitingFor = id
        central.connect(target, options: delay > 0 ? [CBConnectPeripheralOptionStartDelayKey: delay] : nil)
    }

    func stopWaiting() {
        guard waitingFor != nil else { return }
        disconnect()
    }

    // MARK: - Commands

    /// Write APP&<command>.
    func write(_ command: String) async throws {
        guard let peripheral, let reply = replyCharacteristic, peripheral.state == .connected else {
            throw PocketError.notConnected
        }
        let payload = Data(("APP&" + command).utf8)
        let deadline = Date().addingTimeInterval(2)
        while !peripheral.canSendWriteWithoutResponse && Date() < deadline {
            await pause(0.01)
        }
        if payload.count > peripheral.maximumWriteValueLength(for: .withoutResponse) {
            log.warning("Command longer than the link allows: \(payload.count) bytes")
        }
        peripheral.writeValue(payload, for: reply, type: .withoutResponse)
    }

    /// A position in `messages`; `waitFor(since:)` only looks after it.
    func mark() -> Int { messages.count }

    /// The value of the first "MCU&<name>&<value>" (or bare "MCU&<name>")
    /// received after `since` and passing `accept`, or nil on timeout or disconnect.
    func waitFor(_ name: String, since: Int, timeout: Double,
                 accept: ((String) -> Bool)? = nil) async -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        var index = since
        while true {
            while index < messages.count {
                let message = messages[index]
                index += 1
                if let value = PocketMessages.value(of: message, name: name),
                   accept?(value) ?? true {
                    return value
                }
            }
            if Date() > deadline || peripheral?.state != .connected { return nil }
            await pause(0.02)
        }
    }

    /// Send APP&<command> and wait for the value of "MCU&<answer>…".
    func request(_ command: String, answer: String, timeout: Double = 5,
                 accept: ((String) -> Bool)? = nil) async throws -> String? {
        let since = mark()
        try await write(command)
        return await waitFor(answer, since: since, timeout: timeout, accept: accept)
    }

    /// Send APP&<command> and collect replies until they go quiet for `quiet`
    /// seconds (at most `limit` seconds), like pocket-libre's _send.
    func collect(_ command: String, quiet: Double = 0.5, limit: Double = 5) async throws -> [String] {
        let since = mark()
        try await write(command)
        await pause(0.3)
        let deadline = Date().addingTimeInterval(limit)
        var lastCount = messages.count
        var lastChange = Date()
        while Date() < deadline {
            await pause(0.05)
            if messages.count != lastCount {
                lastCount = messages.count
                lastChange = Date()
            } else if Date().timeIntervalSince(lastChange) >= quiet {
                break
            }
        }
        return Array(messages[min(since, messages.count)...])
    }

    /// Messages received after `since`.
    func messages(since: Int) -> [String] {
        Array(messages[min(since, messages.count)...])
    }

    // MARK: - Audio

    /// Subscribe to the audio characteristic, collecting into a fresh collector.
    /// A BLE transfer only runs while something is subscribed.
    func startAudio() async throws {
        guard let peripheral, let audio = audioCharacteristic else { throw PocketError.notConnected }
        audioCollector = BLEAudioCollector()
        audioPacketCount = 0
        if !audio.isNotifying {
            peripheral.setNotifyValue(true, for: audio)
            let deadline = Date().addingTimeInterval(5)
            while !audio.isNotifying {
                if peripheral.state != .connected { throw PocketError.notConnected }
                if Date() > deadline { throw PocketError.transfer("Couldn't subscribe to the audio channel.") }
                await pause(0.02)
            }
        }
    }

    var audioSnapshot: BLEAudioCollector? { audioCollector }

    /// Stop collecting and return what arrived.
    func stopAudio() -> BLEAudioCollector? {
        if let peripheral, let audio = audioCharacteristic, peripheral.state == .connected, audio.isNotifying {
            peripheral.setNotifyValue(false, for: audio)
        }
        let collected = audioCollector
        audioCollector = nil
        return collected
    }
}

// MARK: - CoreBluetooth delegates (main queue)

extension PocketBLE: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        managerState = central.state
        if central.state == .poweredOn {
            onReady?()
        } else {
            // Turning Bluetooth off drops the link without a disconnect callback.
            waitingFor = nil
            if replyCharacteristic != nil {
                replyCharacteristic = nil
                audioCharacteristic = nil
                onDisconnect?()
            }
        }
    }

    /// iOS started the app again and hands back the Pocket it was watching.
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        peripheral = restored
        restored.delegate = self
        self.restored = true
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard name.hasPrefix(PocketConstants.namePrefix) else { return }
        discoveredPeripherals[peripheral.identifier] = peripheral
        discovered[peripheral.identifier] = DiscoveredPocket(id: peripheral.identifier, name: name,
                                                             rssi: RSSI.intValue)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log.debug("didConnect")
        if waitingFor == peripheral.identifier {
            waitingFor = nil
            onReturn?()
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        connectError = error?.localizedDescription ?? "unknown error"
        if waitingFor == peripheral.identifier {
            waitingFor = nil
            waitForReturn(of: peripheral.identifier, delay: 60)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        replyCharacteristic = nil
        audioCharacteristic = nil
        onDisconnect?()
    }
}

extension PocketBLE: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == PocketUUID.service }) else {
            connectError = "command service not found"
            return
        }
        peripheral.discoverCharacteristics([PocketUUID.reply, PocketUUID.audio], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == PocketUUID.reply { replyCharacteristic = characteristic }
            if characteristic.uuid == PocketUUID.audio { audioCharacteristic = characteristic }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let value = characteristic.value else { return }
        if characteristic.uuid == PocketUUID.audio {
            audioPacketCount += 1
            audioCollector?.add(value)
            return
        }
        guard characteristic.uuid == PocketUUID.reply else { return }
        let text = String(decoding: value, as: UTF8.self)
        let parts = PocketMessages.split(text)
        for part in parts.isEmpty ? [text] : parts {
            messages.append(part)
            onMessage?(part)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let error { log.error("Notify state: \(error.localizedDescription, privacy: .public)") }
    }
}
