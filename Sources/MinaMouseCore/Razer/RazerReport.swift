import Foundation

/// Viper V4 Pro (receiver, PID `0x00E6`) constants.
/// Transaction id and the DPI ceiling live here so call sites do not hard-code them.
public enum RazerDeviceProfile {
    public static let vendorID: UInt32 = 0x1532
    /// Wireless / receiver PID. Wired `0x00E5` is intentionally absent.
    public static let viperV4ProWireless: UInt32 = 0x00E6
    public static let commandUsagePage: UInt32 = 0x000C
    public static let commandUsage: UInt32 = 0x0001
    public static let reportLength = 90
    /// `NOSTORE` in `driver/razercommon.h`.
    public static let noStore: UInt8 = 0x00
    /// `VARSTORE` in `driver/razercommon.h`. Reads of the stage list use this.
    /// Writes must not.
    public static let varStore: UInt8 = 0x01
    public static let minimumDPI = 100
    /// `RazerViperV4ProWired.DPI_MAX`, inherited by `RazerViperV4ProWireless`
    /// (`USB_PID = 0x00E6`) in `daemon/openrazer_daemon/hardware/mouse.py`.
    /// `razer_chroma_misc_set_dpi_xy` also clamps to this ceiling.
    public static let maximumDPI = 50_000
    /// Snap used by the slider, the main-window field, and `MouseStore.setDPI`.
    /// The write gate and `dpi set` still accept every integer in range.
    public static let dpiStep = 50

    /// `razermouse_driver.c` sets `transaction_id.id = 0x1f` for
    /// `USB_DEVICE_ID_RAZER_VIPER_V4_PRO_WIRELESS` on the DPI paths.
    public static func transactionID(productID: UInt32) -> UInt8? {
        switch productID {
        case viperV4ProWireless:
            return 0x1F
        default:
            return nil
        }
    }

    public static func deviceID(locationID: UInt32?, productID: UInt32) -> String {
        let location = String(format: "%08x", locationID ?? 0)
        let pid = String(format: "%04x", productID)
        return "razer:loc:\(location):\(pid)"
    }

    public static func matchesCommandInterface(_ info: HIDInterfaceInfo) -> Bool {
        info.vendorID == vendorID
            && info.productID == viperV4ProWireless
            && info.primaryUsagePage == commandUsagePage
            && info.primaryUsage == commandUsage
    }

    public static func dpiRanges() -> [DPIRangeSegment] {
        [DPIRangeSegment(start: minimumDPI, end: maximumDPI, step: dpiStep)]
    }
}

public enum RazerError: Error, Equatable, Sendable, LocalizedError {
    case disallowedCommand(commandClass: UInt8, commandID: UInt8)
    case writeNotPermitted
    case storeNotTemporary
    case dpiOutOfRange(value: Int, minimum: Int, maximum: Int)
    case dpiAxesDiffer
    case dpiNotRead
    case busy
    case commandFailed(commandClass: UInt8, commandID: UInt8)
    case timeout
    case unsupported(commandClass: UInt8, commandID: UInt8)
    case badCRC
    case badLength(Int)
    case dataSizeMismatch(UInt8)
    case unexpectedStatus(UInt8)
    case responseMismatch(expectedClass: UInt8, expectedID: UInt8, actualClass: UInt8, actualID: UInt8)
    case transportFailure(String)
    case unsupportedOperation(String)

    public var errorDescription: String? {
        switch self {
        case let .disallowedCommand(commandClass, commandID):
            return "Disallowed Razer command: \(hex(commandClass))/\(hex(commandID)) is not in the command whitelist"
        case .writeNotPermitted:
            return "Razer write was not permitted"
        case .storeNotTemporary:
            return "Razer DPI write must use temporary storage (NOSTORE)"
        case let .dpiOutOfRange(value, minimum, maximum):
            return "DPI \(value) is outside \(minimum)...\(maximum)"
        case .dpiAxesDiffer:
            return "Razer DPI write requires the same value on X and Y"
        case .dpiNotRead:
            return "Refusing to write DPI before the current value has been read"
        case .busy:
            return "Razer device stayed busy"
        case let .commandFailed(commandClass, commandID):
            return "Razer command \(hex(commandClass))/\(hex(commandID)) failed"
        case .timeout:
            return "Razer device did not respond. The mouse may be asleep."
        case let .unsupported(commandClass, commandID):
            return "Razer device does not support \(hex(commandClass))/\(hex(commandID))"
        case .badCRC:
            return "Razer response CRC did not match"
        case let .badLength(length):
            return "Razer report length \(length) is not \(RazerDeviceProfile.reportLength)"
        case let .dataSizeMismatch(size):
            return "Razer DPI write data size \(hex(size)) is not 0x07"
        case let .unexpectedStatus(status):
            return "Unexpected Razer status \(hex(status))"
        case let .responseMismatch(expectedClass, expectedID, actualClass, actualID):
            return "Razer response \(hex(actualClass))/\(hex(actualID)) did not match request \(hex(expectedClass))/\(hex(expectedID))"
        case let .transportFailure(message):
            return message
        case let .unsupportedOperation(name):
            return "不支持：雷蛇鼠标不能使用\(name)。"
        }
    }

    private func hex(_ value: UInt8) -> String {
        String(format: "0x%02X", value)
    }
}

public struct RazerDecodedReport: Sendable, Equatable {
    public let status: UInt8
    public let commandClass: UInt8
    public let commandID: UInt8
    public let dataSize: UInt8
    public let arguments: [UInt8]
}

enum RazerWhitelist {
    /// `(class, id, isWrite)`. Anything else is rejected before a report is sent.
    private static let entries: [(UInt8, UInt8, Bool)] = [
        (0x00, 0x81, false),
        (0x07, 0x80, false),
        (0x07, 0x84, false),
        (0x04, 0x85, false),
        (0x04, 0x05, true),
        (0x04, 0x86, false),
    ]

    static func validate(commandClass: UInt8, commandID: UInt8, writing: Bool) throws {
        guard let entry = entries.first(where: { $0.0 == commandClass && $0.1 == commandID }) else {
            throw RazerError.disallowedCommand(commandClass: commandClass, commandID: commandID)
        }
        if writing != entry.2 {
            throw RazerError.disallowedCommand(commandClass: commandClass, commandID: commandID)
        }
    }
}

enum RazerWriteGate {
    /// Checks the bytes that would be sent, not only the caller's arguments.
    static func authorize(packet: [UInt8], permit: Bool, didReadCurrentDPI: Bool) throws {
        guard packet.count == RazerDeviceProfile.reportLength else {
            throw RazerError.badLength(packet.count)
        }
        guard packet[6] == 0x04, packet[7] == 0x05 else {
            throw RazerError.disallowedCommand(commandClass: packet[6], commandID: packet[7])
        }
        guard packet[5] == 0x07 else { throw RazerError.dataSizeMismatch(packet[5]) }
        guard permit else { throw RazerError.writeNotPermitted }
        guard packet[8] == RazerDeviceProfile.noStore else { throw RazerError.storeNotTemporary }
        guard packet[88] == RazerReportCodec.crc(packet) else { throw RazerError.badCRC }
        let x = Int(packet[9]) << 8 | Int(packet[10])
        let y = Int(packet[11]) << 8 | Int(packet[12])
        guard x == y else { throw RazerError.dpiAxesDiffer }
        guard (RazerDeviceProfile.minimumDPI...RazerDeviceProfile.maximumDPI).contains(x) else {
            throw RazerError.dpiOutOfRange(
                value: x,
                minimum: RazerDeviceProfile.minimumDPI,
                maximum: RazerDeviceProfile.maximumDPI
            )
        }
        guard didReadCurrentDPI else { throw RazerError.dpiNotRead }
    }
}

/// 90-byte Razer report. Layout matches `struct razer_report` in `driver/razercommon.h`.
/// CRC is `razer_calculate_crc`: XOR of bytes `[2]` through `[87]`, stored at `[88]`.
public enum RazerReportCodec {
    public static func encode(
        transactionID: UInt8,
        commandClass: UInt8,
        commandID: UInt8,
        dataSize: UInt8,
        arguments: [UInt8] = []
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: RazerDeviceProfile.reportLength)
        bytes[1] = transactionID
        bytes[5] = dataSize
        bytes[6] = commandClass
        bytes[7] = commandID
        for (offset, byte) in arguments.prefix(80).enumerated() {
            bytes[8 + offset] = byte
        }
        bytes[88] = crc(bytes)
        return bytes
    }

    public static func crc(_ bytes: [UInt8]) -> UInt8 {
        var value: UInt8 = 0
        let end = min(bytes.count, 88)
        guard end > 2 else { return 0 }
        for byte in bytes[2..<end] {
            value ^= byte
        }
        return value
    }

    public static func decode(
        _ bytes: [UInt8],
        expectedClass: UInt8,
        expectedID: UInt8
    ) throws -> RazerDecodedReport {
        guard bytes.count == RazerDeviceProfile.reportLength else {
            throw RazerError.badLength(bytes.count)
        }
        guard bytes[88] == crc(bytes) else { throw RazerError.badCRC }
        switch bytes[0] {
        case 0x01:
            throw RazerError.busy
        case 0x02:
            break
        case 0x03:
            throw RazerError.commandFailed(commandClass: bytes[6], commandID: bytes[7])
        case 0x04:
            throw RazerError.timeout
        case 0x05:
            throw RazerError.unsupported(commandClass: bytes[6], commandID: bytes[7])
        default:
            throw RazerError.unexpectedStatus(bytes[0])
        }
        guard bytes[6] == expectedClass, bytes[7] == expectedID else {
            throw RazerError.responseMismatch(
                expectedClass: expectedClass,
                expectedID: expectedID,
                actualClass: bytes[6],
                actualID: bytes[7]
            )
        }
        return RazerDecodedReport(
            status: bytes[0],
            commandClass: bytes[6],
            commandID: bytes[7],
            dataSize: bytes[5],
            arguments: Array(bytes[8..<88])
        )
    }

    /// `args[0]` major, `args[1]` minor. The measured `01 02` is `1.2`.
    public static func firmwareVersion(_ arguments: [UInt8]) -> String {
        let major = arguments.count > 0 ? Int(arguments[0]) : 0
        let minor = arguments.count > 1 ? Int(arguments[1]) : 0
        return "\(major).\(minor)"
    }

    /// `percentage = round(raw / 255 × 100)`. Half rounds away from zero.
    /// Level bands, chosen to line up with the menu-bar colors and the 15% / 5% alerts:
    /// 0...5 critical, 6...15 low, 16...89 good, 90...100 full.
    /// Razer has no HID++ level bits, so `levelBits` is 0 and `percentageRaw` keeps the 0...255 byte.
    public static func battery(raw: UInt8, chargingByte: UInt8, at date: Date) -> BatteryState {
        let percentage = Int((Double(raw) / 255.0 * 100.0).rounded(.toNearestOrAwayFromZero))
        let charging = chargingStatus(chargingByte)
        return BatteryState(
            percentage: percentage,
            percentageRaw: raw,
            level: level(percentage: percentage),
            levelBits: 0,
            charging: charging,
            externalPower: charging == .charging,
            externalPowerRaw: chargingByte,
            readAt: date
        )
    }

    public static func level(percentage: Int) -> BatteryLevel {
        switch percentage {
        case ...5:
            return .critical
        case ...15:
            return .low
        case ...89:
            return .good
        default:
            return .full
        }
    }

    /// `0` discharging, `1` charging, anything else unknown.
    /// `razer_chroma_misc_get_charging_status` documents `0->1` in `arg[1]`.
    public static func chargingStatus(_ byte: UInt8) -> ChargingStatus {
        switch byte {
        case 0:
            return .discharging
        case 1:
            return .charging
        default:
            return .unknown
        }
    }

    /// `args[1..2]` X and `args[3..4]` Y, big-endian.
    /// `razer_chroma_misc_get_dpi_xy` / the measured `03 20` pair (800).
    public static func dpi(arguments: [UInt8]) -> (x: Int, y: Int) {
        let x = be16(arguments, 1)
        let y = be16(arguments, 3)
        return (x, y)
    }

    public static func dpiState(x: Int, y: Int) -> DPIState {
        let ranges = RazerDeviceProfile.dpiRanges()
        return DPIState(
            currentX: x,
            currentY: y,
            defaultX: x,
            defaultY: y,
            rangesX: ranges,
            rangesY: ranges,
            lod: nil,
            supportsYAxis: true,
            supportsLOD: false,
            onboardMode: nil,
            onboardModeRaw: nil
        )
    }

    /// `razer_attr_read_dpi_stages`: `[1]` active stage, `[2]` count, then 7-byte
    /// records starting at `[3]` (stage number, X, Y, two reserved bytes).
    /// Returns nil when the payload does not contain a stage.
    public static func dpiStages(_ arguments: [UInt8]) -> DPIStageList? {
        guard arguments.count >= 3 else { return nil }
        let count = Int(arguments[2])
        guard count > 0 else { return nil }
        var stages: [DPIStage] = []
        var offset = 3
        for _ in 0..<count {
            guard offset + 4 < arguments.count else { break }
            let index = Int(arguments[offset])
            let x = Int(arguments[offset + 1]) << 8 | Int(arguments[offset + 2])
            let y = Int(arguments[offset + 3]) << 8 | Int(arguments[offset + 4])
            stages.append(DPIStage(index: index, x: x, y: y))
            offset += 7
        }
        guard !stages.isEmpty else { return nil }
        return DPIStageList(activeIndex: Int(arguments[1]), stages: stages)
    }

    private static func be16(_ bytes: [UInt8], _ index: Int) -> Int {
        guard index + 1 < bytes.count else { return 0 }
        return Int(bytes[index]) << 8 | Int(bytes[index + 1])
    }
}

public enum RazerHex {
    /// Drops zero bytes that sit strictly between the last used payload byte and the CRC.
    /// The CRC at index 88 is always included, even when it is zero.
    public static func display(_ bytes: [UInt8]) -> String {
        guard bytes.count == RazerDeviceProfile.reportLength else {
            return HexFormat.spacedHex(bytes)
        }
        var last = 0
        for index in 0..<88 where bytes[index] != 0 {
            last = index
        }
        let head = HexFormat.spacedHex(Array(bytes[0...last]))
        let crc = String(format: "%02X", bytes[88])
        if last < 87 {
            return "\(head) … crc \(crc)"
        }
        return "\(head) \(crc)"
    }
}

enum RazerTransactor {
    static let maxAttempts = 5

    static func transact(
        request: [UInt8],
        pause: (Int) -> Void,
        exchange: ([UInt8]) throws -> [UInt8]
    ) throws -> [UInt8] {
        for attempt in 1...maxAttempts {
            let response = try exchange(request)
            if response.count == RazerDeviceProfile.reportLength, response[0] == 0x01 {
                if attempt == maxAttempts {
                    throw RazerError.busy
                }
                pause(50)
                continue
            }
            return response
        }
        throw RazerError.busy
    }
}
