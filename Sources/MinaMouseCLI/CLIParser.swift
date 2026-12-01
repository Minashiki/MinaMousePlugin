import Foundation
import MinaMouseCore

public enum CLICommand: Equatable, Sendable {
    case help
    case list(includeAll: Bool, json: Bool, verbose: Bool)
    case dumpDescriptors(outDir: String, includeAll: Bool, verbose: Bool)
    case probeLogitech(json: Bool, timeoutMs: Int, verbose: Bool)
    case probeRazer(json: Bool, verbose: Bool)
    case devices(json: Bool, verbose: Bool)
    case battery(deviceID: String?, json: Bool, verbose: Bool)
    case dpiGet(deviceID: String?, json: Bool, verbose: Bool)
    case dpiSet(value: Int, deviceID: String?, dryRun: Bool, json: Bool, verbose: Bool)
    case dpiIndexGet(deviceID: String?, json: Bool, verbose: Bool)
    case dpiIndexSet(index: Int, deviceID: String?, dryRun: Bool, json: Bool, verbose: Bool)
    case onboard(deviceID: String?, dumpDir: String?, json: Bool, verbose: Bool)
}

public enum CLIParseError: Error, LocalizedError, Equatable, Sendable {
    case missingSubcommand
    case unknownSubcommand(String)
    case unknownOption(String)
    case missingOptionValue(String)
    case invalidOptionValue(String, String)
    case missingRequiredOption(String)
    case unexpectedArgument(String)
    case missingDPIAction
    case missingDPIValue
    case missingDPIIndexAction
    case missingDPIIndexValue

    public var errorDescription: String? {
        switch self {
        case .missingSubcommand:
            return "Missing subcommand."
        case let .unknownSubcommand(cmd):
            return "Unknown subcommand: \(cmd)"
        case let .unknownOption(opt):
            return "Unknown option: \(opt)"
        case let .missingOptionValue(opt):
            return "Option \(opt) requires a value."
        case let .invalidOptionValue(opt, val):
            return "Invalid value '\(val)' for option \(opt)."
        case let .missingRequiredOption(opt):
            return "Missing required option: \(opt)"
        case let .unexpectedArgument(arg):
            return "Unexpected argument: \(arg)"
        case .missingDPIAction:
            return "Missing dpi action. Use 'dpi get', 'dpi set <value>', 'dpi index get', or 'dpi index set <0-4>'."
        case .missingDPIValue:
            return "Missing DPI value. Usage: dpi set <value> [--device <id>] [--dry-run]."
        case .missingDPIIndexAction:
            return "Missing dpi index action. Use 'dpi index get' or 'dpi index set <0-4>'."
        case .missingDPIIndexValue:
            return "Missing DPI index. Usage: dpi index set <0-4> [--device <id>] [--dry-run]."
        }
    }
}

public enum CLIExitCode {
    public static let success: Int32 = 0
    public static let other: Int32 = 1
    public static let deviceNotFound: Int32 = 2
    public static let noResponse: Int32 = 3
    public static let rejected: Int32 = 4
    public static let invalidValue: Int32 = 5
    public static let deviceRejected: Int32 = 6
    /// The index read back after `0x8100` fn12 is not the requested index.
    /// M2 had no readback-mismatch exit code before this command.
    public static let readbackMismatch: Int32 = 7
    public static let usage: Int32 = 64

    public static func code(for indexResult: DPIIndexSetResult) -> Int32 {
        if indexResult.unchanged || indexResult.dryRun {
            return success
        }
        guard let actual = indexResult.readbackIndex else {
            return other
        }
        if Int(actual) != indexResult.requested {
            return readbackMismatch
        }
        return success
    }

    /// Logitech `dpi set` stays exit 0. A Razer read-back that misses X or Y is exit 7.
    public static func code(for result: DPISetResult, vendor: MouseVendor) -> Int32 {
        guard vendor == .razer, !result.dryRun else { return success }
        guard let readbackX = result.readbackX, let readbackY = result.readbackY,
              readbackX == result.requested, readbackY == result.requested else {
            return readbackMismatch
        }
        return success
    }

    public static func code(for error: Error) -> Int32 {
        if error is CLIParseError {
            return usage
        }
        if let command = error as? CLICommandError {
            switch command {
            case .deviceNotFound: return deviceNotFound
            case .noResponse: return noResponse
            case .ambiguousDevice: return usage
            case .openFailed: return other
            }
        }
        if let razer = error as? RazerError {
            switch razer {
            case .timeout:
                return noResponse
            case .disallowedCommand, .writeNotPermitted, .storeNotTemporary, .dpiNotRead,
                 .unsupportedOperation, .dataSizeMismatch:
                return rejected
            case .dpiOutOfRange, .dpiAxesDiffer:
                return invalidValue
            case .unsupported, .busy, .commandFailed, .badCRC, .badLength, .unexpectedStatus,
                 .responseMismatch, .transportFailure:
                return other
            }
        }
        if let hidpp = error as? HIDPPError {
            switch hidpp {
            case .timeout:
                return noResponse
            case .disallowedCommand, .writeNotPermitted, .dpiCurrentNotRead, .dpiRangeNotLoaded,
                 .featureIndexMismatch:
                return rejected
            case .dpiOutOfRange, .dpiStepMisaligned, .dpiIndexOutOfRange:
                return invalidValue
            case .dpiIndexModeNotRead, .dpiIndexModeNotOnboard, .dpiIndexNotRead:
                return rejected
            case .dpiIndexUnchanged:
                return success
            case .dpiIndexReadbackMismatch:
                return readbackMismatch
            case .deviceRejectedWrite:
                return deviceRejected
            case .onboardSectorNotAllowed, .onboardOffsetOutOfRange, .onboardOffsetMisaligned,
                 .onboardReadBudgetExceeded:
                return rejected
            default:
                return other
            }
        }
        return other
    }
}

public enum DeviceSelector {
    /// Picks one discovered device. A requested id that is absent because nothing
    /// responded (the mouse is asleep) is exit code 3, the same as omitting `--device`.
    public static func select(
        ids: [String],
        requestedID: String?,
        sawTimeout: Bool,
        failureMessage: String?,
        timedOutIDs: Set<String> = []
    ) throws -> Int {
        if let requestedID, timedOutIDs.contains(requestedID) {
            throw CLICommandError.noResponse(
                "Device \(requestedID) did not respond. The mouse may be asleep; move it and retry."
            )
        }
        if let requestedID {
            if let index = ids.firstIndex(of: requestedID) {
                return index
            }
            if ids.isEmpty && sawTimeout {
                throw CLICommandError.noResponse(
                    "No device responded. The mouse may be asleep; move it and retry."
                )
            }
            throw CLICommandError.deviceNotFound("No online device with id \(requestedID).")
        }
        if ids.count == 1 {
            return 0
        }
        if ids.isEmpty {
            if sawTimeout {
                throw CLICommandError.noResponse(
                    "No device responded. The mouse may be asleep; move it and retry."
                )
            }
            if let failureMessage, !failureMessage.isEmpty {
                throw CLICommandError.openFailed(failureMessage)
            }
            throw CLICommandError.deviceNotFound("No online Logitech HID++ device found.")
        }
        throw CLICommandError.ambiguousDevice(ids: ids)
    }
}

public enum CLICommandError: Error, LocalizedError, Equatable {
    case deviceNotFound(String)
    case noResponse(String)
    case ambiguousDevice(ids: [String])
    case openFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .deviceNotFound(message):
            return message
        case let .noResponse(message):
            return message
        case let .ambiguousDevice(ids):
            return "More than one device is online. Pass --device <id>. Candidates: \(ids.joined(separator: ", "))"
        case let .openFailed(message):
            return message
        }
    }
}

/// `probe-razer --json` always uses this object. `devices` is an array for
/// zero, one, or many readings. `status` is `ok`, `notFound`, `openFailed`, or `timeout`.
public struct RazerProbeEnvelope: Codable, Equatable, Sendable {
    public struct Reading: Codable, Equatable, Sendable {
        public var device: MouseDevice
        public var firmware: String
        public var battery: BatteryState
        public var dpi: DPIState
        public var stages: DPIStageList?
        public var otherProductIDs: [String]

        public init(
            device: MouseDevice,
            firmware: String,
            battery: BatteryState,
            dpi: DPIState,
            stages: DPIStageList?,
            otherProductIDs: [String]
        ) {
            self.device = device
            self.firmware = firmware
            self.battery = battery
            self.dpi = dpi
            self.stages = stages
            self.otherProductIDs = otherProductIDs
        }
    }

    public static let statusOK = "ok"
    public static let statusNotFound = "notFound"
    public static let statusOpenFailed = "openFailed"
    public static let statusTimeout = "timeout"

    public var devices: [Reading]
    public var status: String
    public var message: String?
    public var openReturnName: String?
    public var openReturnCode: String?
    public var otherProductIDs: [String]

    public init(
        devices: [Reading],
        status: String,
        message: String? = nil,
        openReturnName: String? = nil,
        openReturnCode: String? = nil,
        otherProductIDs: [String]
    ) {
        self.devices = devices
        self.status = status
        self.message = message
        self.openReturnName = openReturnName
        self.openReturnCode = openReturnCode
        self.otherProductIDs = otherProductIDs
    }
}

public enum CLIParser {
    public static let helpText = """
    Usage: minamouse-cli <subcommand> [options]

    Subcommands:
      list [--all] [--json] [--verbose]
          Enumerate HID interfaces (read-only, does not open devices).
          Default filters out Apple built-in/virtual devices (VID 0x05AC and 0x0000).

      dump-descriptors --out <dir> [--all] [--verbose]
          Write per-interface JSON files including raw ReportDescriptor hex bytes.
          Does not open devices. --out <dir> is required (no default path).

      probe-logitech [--json] [--timeout-ms N] [--verbose]
          Read-only HID++ probe of the first Logitech vendor interface
          (VID 0x046D, UsagePage 0xFF00). Default timeout is 1000 ms.

      probe-razer [--json] [--verbose]
          Read-only probe of a Razer Viper V4 Pro on the 0x000C:0x0001 interface
          (VID 0x1532, PID 0x00E6). Prints the name, PID, firmware, battery,
          charging state, current DPI, and DPI stages when the mouse reports them.
          --json always prints one object. Readings are in the "devices" array
          (empty, one, or many). "status" is ok, notFound, openFailed, or timeout.

      devices [--json] [--verbose]
          List online Logitech HID++ devices and a connected Razer Viper V4 Pro.
          Logitech interfaces are probed at devIdx 0x01-0x06 and 0xFF.
          When no Razer command interface is present, the Logitech listing is unchanged.

      battery [--device <id>] [--json] [--verbose]
          Read battery percentage, level, and charging status.
          --device may be omitted when exactly one device is online.

      dpi get [--device <id>] [--json] [--verbose]
          Read the current DPI, the default DPI, the allowed ranges, and onboard mode.

      dpi set <value> [--device <id>] [--dry-run] [--json] [--verbose]
          Read the current DPI, check the range and step, then write a temporary value
          and read it back. --dry-run prints the request and does not send it.
          On a Razer mouse, exit code 7 means the read-back X or Y differs from
          the requested value. The Logitech path does not use that check.

      dpi index get [--device <id>] [--json] [--verbose]
          Read onboard mode, the current DPI slot index, and the current DPI.
          A Razer device does not support this command (exit code 4).

      dpi index set <0-4> [--device <id>] [--dry-run] [--json] [--verbose]
          Switch the current onboard DPI slot with 0x8100 fn12.
          Does not change onboard mode and does not write profile memory.
          --dry-run prints the request and does not send it.

      onboard [--device <id>] [--dump <dir>] [--json] [--verbose]
          Read onboard profile info, the current profile, and the current DPI slot.
          --dump writes raw sector hex files. There is no default dump directory.

    Global Options:
      -h, --help        Show this help message and exit.
      --verbose         Print raw packet hex bytes (TX/RX and ignored packets) to stderr.

    Exit codes:
      0   success
      1   other error
      2   device not found
      3   device did not respond (it may be asleep)
      4   whitelist or write gate rejected the request
      5   target value is not legal for this device
      6   the device rejected a write
      7   the value read back after a write does not match the request
          (Logitech DPI index, or Razer DPI X or Y)
      64  usage error
    """

    public static func parse(_ arguments: [String]) throws -> CLICommand {
        let args = Array(arguments.dropFirst())
        guard let first = args.first else {
            throw CLIParseError.missingSubcommand
        }
        if first == "--help" || first == "-h" {
            return .help
        }

        let subcommand = first
        let rest = Array(args.dropFirst())
        if rest.contains("--help") || rest.contains("-h") {
            return .help
        }

        switch subcommand {
        case "list":
            return try parseList(rest)
        case "dump-descriptors":
            return try parseDump(rest)
        case "probe-logitech":
            return try parseProbe(rest)
        case "probe-razer":
            return try parseProbeRazer(rest)
        case "devices":
            return try parseDevices(rest)
        case "battery":
            return try parseBattery(rest)
        case "dpi":
            return try parseDPI(rest)
        case "onboard":
            return try parseOnboard(rest)
        default:
            if subcommand.hasPrefix("-") {
                throw CLIParseError.unknownOption(subcommand)
            }
            throw CLIParseError.unknownSubcommand(subcommand)
        }
    }

    private static func parseList(_ rest: [String]) throws -> CLICommand {
        var includeAll = false
        var json = false
        var verbose = false
        for arg in rest {
            switch arg {
            case "--all": includeAll = true
            case "--json": json = true
            case "--verbose": verbose = true
            default:
                if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                }
                throw CLIParseError.unexpectedArgument(arg)
            }
        }
        return .list(includeAll: includeAll, json: json, verbose: verbose)
    }

    private static func parseDump(_ rest: [String]) throws -> CLICommand {
        var outDir: String?
        var includeAll = false
        var verbose = false
        var i = 0
        while i < rest.count {
            let arg = rest[i]
            switch arg {
            case "--out":
                i += 1
                guard i < rest.count else { throw CLIParseError.missingOptionValue("--out") }
                outDir = rest[i]
            case "--all":
                includeAll = true
            case "--verbose":
                verbose = true
            default:
                if arg.hasPrefix("--out=") {
                    let val = String(arg.dropFirst("--out=".count))
                    guard !val.isEmpty else { throw CLIParseError.missingOptionValue("--out") }
                    outDir = val
                } else if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                } else {
                    throw CLIParseError.unexpectedArgument(arg)
                }
            }
            i += 1
        }
        guard let resolvedOut = outDir, !resolvedOut.isEmpty else {
            throw CLIParseError.missingRequiredOption("--out <dir>")
        }
        return .dumpDescriptors(outDir: resolvedOut, includeAll: includeAll, verbose: verbose)
    }

    private static func parseProbe(_ rest: [String]) throws -> CLICommand {
        var json = false
        var timeoutMs = 1000
        var verbose = false
        var i = 0
        while i < rest.count {
            let arg = rest[i]
            switch arg {
            case "--json":
                json = true
            case "--verbose":
                verbose = true
            case "--timeout-ms":
                i += 1
                guard i < rest.count else { throw CLIParseError.missingOptionValue("--timeout-ms") }
                guard let parsed = Int(rest[i]), parsed > 0 else {
                    throw CLIParseError.invalidOptionValue("--timeout-ms", rest[i])
                }
                timeoutMs = parsed
            default:
                if arg.hasPrefix("--timeout-ms=") {
                    let val = String(arg.dropFirst("--timeout-ms=".count))
                    guard let parsed = Int(val), parsed > 0 else {
                        throw CLIParseError.invalidOptionValue("--timeout-ms", val)
                    }
                    timeoutMs = parsed
                } else if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                } else {
                    throw CLIParseError.unexpectedArgument(arg)
                }
            }
            i += 1
        }
        return .probeLogitech(json: json, timeoutMs: timeoutMs, verbose: verbose)
    }

    private static func parseProbeRazer(_ rest: [String]) throws -> CLICommand {
        var json = false
        var verbose = false
        for arg in rest {
            switch arg {
            case "--json":
                json = true
            case "--verbose":
                verbose = true
            default:
                if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                }
                throw CLIParseError.unexpectedArgument(arg)
            }
        }
        return .probeRazer(json: json, verbose: verbose)
    }

    private static func parseDevices(_ rest: [String]) throws -> CLICommand {
        var json = false
        var verbose = false
        for arg in rest {
            switch arg {
            case "--json": json = true
            case "--verbose": verbose = true
            default:
                if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                }
                throw CLIParseError.unexpectedArgument(arg)
            }
        }
        return .devices(json: json, verbose: verbose)
    }

    private static func parseBattery(_ rest: [String]) throws -> CLICommand {
        let flags = try parseDeviceFlags(rest, allowDryRun: false, requireValue: false)
        return .battery(deviceID: flags.deviceID, json: flags.json, verbose: flags.verbose)
    }

    private static func parseDPI(_ rest: [String]) throws -> CLICommand {
        guard let action = rest.first else {
            throw CLIParseError.missingDPIAction
        }
        let tail = Array(rest.dropFirst())
        switch action {
        case "get":
            let flags = try parseDeviceFlags(tail, allowDryRun: false, requireValue: false)
            if flags.value != nil {
                throw CLIParseError.unexpectedArgument(String(flags.value ?? 0))
            }
            return .dpiGet(deviceID: flags.deviceID, json: flags.json, verbose: flags.verbose)
        case "set":
            let flags = try parseDeviceFlags(tail, allowDryRun: true, requireValue: true)
            guard let value = flags.value else {
                throw CLIParseError.missingDPIValue
            }
            return .dpiSet(
                value: value,
                deviceID: flags.deviceID,
                dryRun: flags.dryRun,
                json: flags.json,
                verbose: flags.verbose
            )
        case "index":
            return try parseDPIIndex(tail)
        default:
            if action.hasPrefix("-") {
                throw CLIParseError.unknownOption(action)
            }
            throw CLIParseError.unknownSubcommand("dpi \(action)")
        }
    }

    private static func parseDPIIndex(_ rest: [String]) throws -> CLICommand {
        guard let action = rest.first else {
            throw CLIParseError.missingDPIIndexAction
        }
        let tail = Array(rest.dropFirst())
        switch action {
        case "get":
            let flags = try parseDeviceFlags(tail, allowDryRun: false, requireValue: false)
            if flags.value != nil {
                throw CLIParseError.unexpectedArgument(String(flags.value ?? 0))
            }
            return .dpiIndexGet(deviceID: flags.deviceID, json: flags.json, verbose: flags.verbose)
        case "set":
            let flags = try parseDeviceFlags(
                tail,
                allowDryRun: true,
                requireValue: true,
                missingValue: .missingDPIIndexValue
            )
            guard let index = flags.value else {
                throw CLIParseError.missingDPIIndexValue
            }
            return .dpiIndexSet(
                index: index,
                deviceID: flags.deviceID,
                dryRun: flags.dryRun,
                json: flags.json,
                verbose: flags.verbose
            )
        default:
            if action.hasPrefix("-") {
                throw CLIParseError.unknownOption(action)
            }
            throw CLIParseError.unknownSubcommand("dpi index \(action)")
        }
    }

    private static func parseOnboard(_ rest: [String]) throws -> CLICommand {
        var deviceID: String?
        var dumpDir: String?
        var json = false
        var verbose = false
        var i = 0
        while i < rest.count {
            let arg = rest[i]
            switch arg {
            case "--json":
                json = true
            case "--verbose":
                verbose = true
            case "--device":
                i += 1
                guard i < rest.count else { throw CLIParseError.missingOptionValue("--device") }
                deviceID = rest[i]
            case "--dump":
                i += 1
                guard i < rest.count else { throw CLIParseError.missingOptionValue("--dump") }
                dumpDir = rest[i]
            default:
                if arg.hasPrefix("--device=") {
                    let val = String(arg.dropFirst("--device=".count))
                    guard !val.isEmpty else { throw CLIParseError.missingOptionValue("--device") }
                    deviceID = val
                } else if arg.hasPrefix("--dump=") {
                    let val = String(arg.dropFirst("--dump=".count))
                    guard !val.isEmpty else { throw CLIParseError.missingOptionValue("--dump") }
                    dumpDir = val
                } else if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                } else {
                    throw CLIParseError.unexpectedArgument(arg)
                }
            }
            i += 1
        }
        return .onboard(deviceID: deviceID, dumpDir: dumpDir, json: json, verbose: verbose)
    }

    private struct DeviceFlags {
        var deviceID: String?
        var json = false
        var verbose = false
        var dryRun = false
        var value: Int?
    }

    private static func parseDeviceFlags(
        _ rest: [String],
        allowDryRun: Bool,
        requireValue: Bool,
        missingValue: CLIParseError = .missingDPIValue
    ) throws -> DeviceFlags {
        var flags = DeviceFlags()
        var i = 0
        while i < rest.count {
            let arg = rest[i]
            switch arg {
            case "--json":
                flags.json = true
            case "--verbose":
                flags.verbose = true
            case "--dry-run":
                guard allowDryRun else { throw CLIParseError.unknownOption(arg) }
                flags.dryRun = true
            case "--device":
                i += 1
                guard i < rest.count else { throw CLIParseError.missingOptionValue("--device") }
                flags.deviceID = rest[i]
            default:
                if arg.hasPrefix("--device=") {
                    let val = String(arg.dropFirst("--device=".count))
                    guard !val.isEmpty else { throw CLIParseError.missingOptionValue("--device") }
                    flags.deviceID = val
                } else if requireValue && flags.value == nil, let parsed = Int(arg) {
                    // 0, negative, and values above 65535 stay in the command so the
                    // driver can reject them with exit code 5. Non-integers still fail here.
                    flags.value = parsed
                } else if arg.hasPrefix("-") {
                    throw CLIParseError.unknownOption(arg)
                } else if requireValue && flags.value == nil {
                    throw CLIParseError.invalidOptionValue("dpi", arg)
                } else {
                    throw CLIParseError.unexpectedArgument(arg)
                }
            }
            i += 1
        }
        if requireValue && flags.value == nil {
            throw missingValue
        }
        return flags
    }
}

public enum VendorCommandPolicy {
    /// Logitech onboard-slot commands. A Razer mouse gets exit code 4.
    public static func assertSupportsDPIIndex(vendor: MouseVendor) throws {
        if vendor == .razer {
            throw RazerError.unsupportedOperation("档位切换")
        }
    }
}
