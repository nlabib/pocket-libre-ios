import CoreBluetooth
import Foundation

/// The Pocket's BLE protocol: plain ASCII commands ("APP&…") written to one
/// characteristic, replies ("MCU&…") as notifications on the same one, and the
/// recording itself as raw MP3 notifications on another.
/// Ported from pocket-libre's protocol.py / PROTOCOL.md.
enum PocketUUID {
    /// 001120A0: the only service the vendor app uses.
    static let service = CBUUID(string: "001120A0-2233-4455-6677-889912345678")
    /// 001120A1: MP3 audio (notify).
    static let audio = CBUUID(string: "001120A1-2233-4455-6677-889912345678")
    /// 001120A3: commands in (write without response), replies out (notify).
    static let reply = CBUUID(string: "001120A3-2233-4455-6677-889912345678")
}

enum PocketConstants {
    static let namePrefix = "PKT01"
    /// 32 kbps MP3: 4000 bytes per second of audio.
    static let bytesPerSecond = 4000
    /// BLE transfers arrive in 4096-byte blocks, each closed by a short notification.
    static let bleBlockSize = 4096
    static let mp3Sync: [UInt8] = [0xFF, 0xF3]

    // WiFi transfer (firmware 1.7 / 1.8, WiFi firmware V9)
    static let transferHost = "192.168.200.1"
    static let transferPort: UInt16 = 8475
    static let endMarker: [UInt8] = [0xBA, 0x5A, 0x02, 0x8F, 0x04, 0xBA, 0x5A, 0x02, 0x8F, 0x04]

    /// Transfer connections the device serves per access-point session.
    static func filesPerAPSession(firmware: String) -> Int {
        let line = firmware.split(separator: ".").prefix(2).joined(separator: ".")
        switch line {
        case "1.8": return 2
        case "1.7": return 1
        default: return 1
        }
    }

    static func wifiTransferSupported(firmware: String) -> Bool {
        let line = firmware.split(separator: ".").prefix(2).joined(separator: ".")
        return line == "1.7" || line == "1.8"
    }
}

/// A recording stored on the device, as `MCU&F&<date>&<timestamp>&<seconds>` lists it.
struct DeviceRecording: Identifiable, Hashable, Sendable {
    let date: String          // "2026-03-28"
    let timestamp: String     // "20260328001919" or "PH261002211958"
    let durationSeconds: Int

    var id: String { "\(date)/\(timestamp)" }
    var filename: String { "\(timestamp).mp3" }
    var estimatedBytes: Int { max(durationSeconds, 0) * PocketConstants.bytesPerSecond }

    /// Oldest-first order. PH + YYMMDDHHmmss names are compared by the time they carry.
    var sortKey: String {
        date + (timestamp.hasPrefix("PH") ? "20" + timestamp.dropFirst(2) : timestamp)
    }

    /// The start time the name carries (UTC, the device clock), if it parses.
    var startDate: Date? { RecordingName.date(from: timestamp) }
}

enum RecordingName {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    /// Names are UTC once the clock has been set by this app or the vendor app.
    /// Treat them as names first; this is only for display.
    static func date(from timestamp: String) -> Date? {
        if timestamp.hasPrefix("PH"), timestamp.count == 14 {
            return formatter.date(from: "20" + timestamp.dropFirst(2))
        }
        guard timestamp.count == 14, timestamp.allSatisfy(\.isNumber) else { return nil }
        return formatter.date(from: timestamp)
    }

    static func deviceClockString(_ date: Date = Date()) -> String {
        formatter.string(from: date)
    }
}

enum PocketMessages {
    /// One notification can carry several MCU& messages back to back
    /// ("MCU&WIFIOMCU&OFF"); split them, dropping padding NULs.
    static func split(_ raw: String) -> [String] {
        let text = raw.replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var parts: [String] = []
        var rest = Substring(text)
        while let range = rest.range(of: "MCU&", options: [], range: rest.index(after: rest.startIndex)..<rest.endIndex) {
            parts.append(String(rest[..<range.lowerBound]))
            rest = rest[range.lowerBound...]
            if rest.count <= 4 { break }
        }
        parts.append(String(rest))
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The value of "MCU&<name>&<value>" (or "" for a bare "MCU&<name>"), else nil.
    static func value(of message: String, name: String) -> String? {
        let exact = "MCU&\(name)"
        if message == exact { return "" }
        let prefix = exact + "&"
        guard message.hasPrefix(prefix) else { return nil }
        return String(message.dropFirst(prefix.count))
    }

    /// Recording identifiers become file names, and the device is not a trusted
    /// input, so only plain names are accepted.
    static func isSafeID(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
                || scalar == "." || scalar == "_" || scalar == "-"
        }
    }

    /// The recordings in a LIST answer, and whether it was complete: it must end
    /// with MCU&LIST&<count> and that count must match the entries.
    static func parseListing(_ messages: [String]) -> (recordings: [DeviceRecording], complete: Bool) {
        var recordings: [DeviceRecording] = []
        var seen = Set<String>()
        var wellFormed = 0
        var count: Int?
        for message in messages {
            if let value = value(of: message, name: "LIST") {
                count = Int(value.trimmingCharacters(in: .whitespaces))
                continue
            }
            guard message.hasPrefix("MCU&F&") else { continue }
            let parts = message.split(separator: "&", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5 else { continue }
            // A repeated notification must not count twice.
            guard seen.insert(parts[2] + "/" + parts[3]).inserted else { continue }
            wellFormed += 1
            let date = parts[2], timestamp = parts[3]
            guard isSafeID(date), isSafeID(timestamp) else { continue }
            let duration = Int(parts[4].trimmingCharacters(in: .whitespaces)) ?? 0
            recordings.append(DeviceRecording(date: date, timestamp: timestamp, durationSeconds: duration))
        }
        return (recordings, count == wellFormed)
    }
}

/// Collects BLE audio, dropping the duplicate that firmware 1.8.9 sends.
///
/// The device sends the file in 4096-byte blocks, each split into MTU-sized
/// notifications with a short one at the end. Firmware 1.8.9 sends that short
/// closing notification twice, and the announced size counts both copies
/// (pocket-libre issue #42). A notification is dropped only when it comes right
/// after a short one that closed a block exactly and is byte-identical to it.
struct BLEAudioCollector {
    private(set) var data = Data()
    /// Everything that arrived, duplicates included: what MCU&U&<size> counts.
    private(set) var receivedBytes = 0
    private(set) var duplicateBytes = 0
    private var blockFill = 0
    private var blockTail: Data?
    private var maxPacket = 0

    mutating func add(_ packet: Data) {
        receivedBytes += packet.count
        let tail = blockTail
        blockTail = nil
        if let tail, packet == tail {
            duplicateBytes += packet.count
            return
        }
        data.append(packet)
        maxPacket = max(maxPacket, packet.count)
        blockFill += packet.count
        if blockFill == PocketConstants.bleBlockSize && packet.count < maxPacket {
            blockTail = packet
        }
        blockFill %= PocketConstants.bleBlockSize
    }
}

enum MP3 {
    /// Drop anything before the first MP3 frame.
    static func trimmedToFirstFrame(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 1 else { return data }
        for i in 0..<(bytes.count - 1) where bytes[i] == 0xFF && bytes[i + 1] == 0xF3 {
            return i == 0 ? data : data.subdata(in: data.startIndex.advanced(by: i)..<data.endIndex)
        }
        return data
    }
}

enum SessionKey {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    /// A new random 16-character key, for pairing a reset device.
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<16).map { _ in alphabet.randomElement(using: &generator)! })
    }

    /// 16 letters and digits, the form the vendor app uses.
    static func isValid(_ key: String) -> Bool {
        key.count == 16 && key.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }
}
