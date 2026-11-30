import Foundation

public struct HIDPPFeatureFunction: Hashable, Sendable {
    public let featureID: UInt16
    public let function: UInt8

    public init(featureID: UInt16, function: UInt8) {
        self.featureID = featureID
        self.function = function
    }
}

public enum HIDPPError: Error, Equatable, Sendable, LocalizedError {
    case disallowedCommand(featureID: UInt16, function: UInt8)
    case featureIndexMismatch(featureID: UInt16, expectedFeatIdx: UInt8?, actualFeatIdx: UInt8, reason: String)
    case featureUnsupported(featureID: UInt16)
    case invalidSWID(UInt8)
    case invalidFunction(UInt8)
    case malformedPacket(String)
    case hidpp10Error(code: UInt8, name: String)
    case hidpp20Error(code: UInt8, name: String)
    case timeout
    case transportFailure(String)
    case writeNotPermitted(featureID: UInt16, function: UInt8)
    case dpiCurrentNotRead(devIdx: UInt8, sensor: UInt8)
    case dpiRangeNotLoaded(devIdx: UInt8, sensor: UInt8, direction: UInt8)
    case dpiOutOfRange(value: Int, direction: UInt8)
    case dpiStepMisaligned(value: Int, step: Int, rangeStart: Int, direction: UInt8)
    case dpiIndexOutOfRange(index: Int)
    case dpiIndexModeNotRead(devIdx: UInt8)
    case dpiIndexModeNotOnboard(devIdx: UInt8, modeRaw: UInt8)
    case dpiIndexNotRead(devIdx: UInt8)
    case dpiIndexUnchanged(index: UInt8)
    case dpiIndexReadbackMismatch(requested: Int, actual: Int)
    case deviceRejectedWrite(
        code: UInt8,
        name: String,
        onboardMode: OnboardMode?,
        onboardModeRaw: UInt8?,
        suggestHostMode: Bool
    )
    case onboardSectorNotAllowed(sector: UInt16)
    case onboardOffsetOutOfRange(offset: Int, sectorSize: Int)
    case onboardOffsetMisaligned(offset: Int)
    case onboardReadBudgetExceeded(completedReads: Int, sector: UInt16, offset: Int)

    public var errorDescription: String? {
        switch self {
        case let .disallowedCommand(featureID, function):
            return "Disallowed HID++ command: feature \(HexFormat.hex16(featureID)) fn\(function) is not in the command whitelist"
        case let .featureIndexMismatch(featureID, expected, actual, reason):
            let expStr = expected.map { HexFormat.hex8($0) } ?? "unresolved"
            return "Feature index mismatch for \(HexFormat.hex16(featureID)): expected \(expStr), got \(HexFormat.hex8(actual)) (\(reason))"
        case let .featureUnsupported(featureID):
            return "Feature \(HexFormat.hex16(featureID)) is not present on this device"
        case let .invalidSWID(swid):
            return "Invalid SWID \(swid): must be in 1...15"
        case let .invalidFunction(fn):
            return "Invalid function \(fn): must be in 0...15"
        case let .malformedPacket(msg):
            return "Malformed HID++ packet: \(msg)"
        case let .hidpp10Error(code, name):
            return "HID++ 1.0 error \(HexFormat.hex8(code)) (\(name))"
        case let .hidpp20Error(code, name):
            return "HID++ 2.0 error \(HexFormat.hex8(code)) (\(name))"
        case .timeout:
            return "HID++ request timed out (the mouse may be asleep; move it and retry)"
        case let .transportFailure(msg):
            return "HID transport failure: \(msg)"
        case let .writeNotPermitted(featureID, function):
            return "Write not permitted for feature \(HexFormat.hex16(featureID)) fn\(function)"
        case let .dpiCurrentNotRead(devIdx, sensor):
            return "Refusing DPI write on devIdx \(HexFormat.hex8(devIdx)) sensor \(sensor): current DPI has not been read"
        case let .dpiRangeNotLoaded(devIdx, sensor, direction):
            return "Refusing DPI write on devIdx \(HexFormat.hex8(devIdx)) sensor \(sensor) direction \(direction): DPI range has not been read"
        case let .dpiOutOfRange(value, direction):
            return "DPI \(value) is outside the device range for direction \(direction)"
        case let .dpiStepMisaligned(value, step, rangeStart, direction):
            return "DPI \(value) is not aligned to step \(step) from \(rangeStart) on direction \(direction)"
        case let .dpiIndexOutOfRange(index):
            return "DPI index \(index) is outside 0...4"
        case let .dpiIndexModeNotRead(devIdx):
            return "Refusing DPI index write on devIdx \(HexFormat.hex8(devIdx)): onboard mode has not been read"
        case let .dpiIndexModeNotOnboard(devIdx, modeRaw):
            return "Refusing DPI index write on devIdx \(HexFormat.hex8(devIdx)): onboard mode \(HexFormat.hex8(modeRaw)) is not onboard (0x01)"
        case let .dpiIndexNotRead(devIdx):
            return "Refusing DPI index write on devIdx \(HexFormat.hex8(devIdx)): current DPI index has not been read"
        case let .dpiIndexUnchanged(index):
            return "已经是第 \(index) 档"
        case let .dpiIndexReadbackMismatch(requested, actual):
            return "读回的档位序号是 \(actual)，请求的是 \(requested)"
        case let .deviceRejectedWrite(code, _, mode, _, suggestHostMode):
            let modeName = mode?.rawValue ?? "unknown"
            if suggestHostMode && mode == .onboard {
                return "设备拒绝（HID++ \(HexFormat.hex8(code))）；当前板载模式 \(modeName)，主机设置的 DPI 可能需要先切换到主机模式"
            }
            return "设备拒绝（HID++ \(HexFormat.hex8(code))）；当前板载模式 \(modeName)"
        case let .onboardSectorNotAllowed(sector):
            return "Refusing onboard memory read: sector \(HexFormat.hex16(sector)) is not the profile directory or a directory entry"
        case let .onboardOffsetOutOfRange(offset, sectorSize):
            return "Refusing onboard memory read: the 16-byte read window at offset \(offset) extends outside sector size \(sectorSize)"
        case let .onboardOffsetMisaligned(offset):
            return "Refusing onboard memory read: offset \(offset) is not aligned to 16 bytes"
        case let .onboardReadBudgetExceeded(completedReads, sector, offset):
            return "Stopped onboard memory read after \(completedReads) reads; next read would be sector \(HexFormat.hex16(sector)) offset \(offset)"
        }
    }
}

public enum HIDPPAccess: String, Sendable, Equatable, Codable {
    case read
    case write
}

public struct HIDPPWhitelistEntry: Hashable, Sendable {
    public let featureID: UInt16
    public let function: UInt8
    public let access: HIDPPAccess
    public let name: String

    public init(featureID: UInt16, function: UInt8, access: HIDPPAccess, name: String) {
        self.featureID = featureID
        self.function = function
        self.access = access
        self.name = name
    }
}

/// Explicit permission for one whitelisted write.
/// `.dpiSet` authorizes only `0x2202` fn6. `.dpiIndexSet` authorizes only `0x8100` fn12.
/// Internal: tests use `@testable import`, and the CLI only calls `LogitechMouseDriver`.
struct HIDPPWritePermit: Hashable, Sendable {
    let featureID: UInt16
    let function: UInt8

    static let dpiSet = HIDPPWritePermit(featureID: 0x2202, function: 6)
    static let dpiIndexSet = HIDPPWritePermit(featureID: 0x8100, function: 12)
}

public enum HIDPPWhitelist {
    /// M1 reads plus the M2 commands that have a public source.
    /// `0x1004` fn0 and `0x2202` fn0 are omitted: neither Solaar nor libratbag
    /// implements them, and the driver does not send them.
    public static let entries: [HIDPPWhitelistEntry] = [
        HIDPPWhitelistEntry(featureID: 0x0000, function: 0, access: .read, name: "IRoot.getFeature"),
        HIDPPWhitelistEntry(featureID: 0x0000, function: 1, access: .read, name: "IRoot.getProtocolVersion"),
        HIDPPWhitelistEntry(featureID: 0x0001, function: 0, access: .read, name: "IFeatureSet.getCount"),
        HIDPPWhitelistEntry(featureID: 0x0001, function: 1, access: .read, name: "IFeatureSet.getFeatureID"),
        HIDPPWhitelistEntry(featureID: 0x0005, function: 0, access: .read, name: "IDeviceName.getCount"),
        HIDPPWhitelistEntry(featureID: 0x0005, function: 1, access: .read, name: "IDeviceName.getDeviceName"),
        HIDPPWhitelistEntry(featureID: 0x0005, function: 2, access: .read, name: "IDeviceName.getDeviceType"),
        HIDPPWhitelistEntry(featureID: 0x1004, function: 1, access: .read, name: "UnifiedBattery.getStatus"),
        HIDPPWhitelistEntry(featureID: 0x2202, function: 1, access: .read, name: "ExtendedAdjustableDpi.getSensorCapabilities"),
        HIDPPWhitelistEntry(featureID: 0x2202, function: 2, access: .read, name: "ExtendedAdjustableDpi.getSensorDpiRanges"),
        HIDPPWhitelistEntry(featureID: 0x2202, function: 5, access: .read, name: "ExtendedAdjustableDpi.getSensorDpi"),
        HIDPPWhitelistEntry(featureID: 0x2202, function: 6, access: .write, name: "ExtendedAdjustableDpi.setSensorDpi"),
        HIDPPWhitelistEntry(featureID: 0x8100, function: 0, access: .read, name: "OnboardProfiles.getProfilesDesc"),
        HIDPPWhitelistEntry(featureID: 0x8100, function: 2, access: .read, name: "OnboardProfiles.getOnboardMode"),
        HIDPPWhitelistEntry(featureID: 0x8100, function: 4, access: .read, name: "OnboardProfiles.getCurrentProfile"),
        HIDPPWhitelistEntry(featureID: 0x8100, function: 5, access: .read, name: "OnboardProfiles.memoryRead"),
        HIDPPWhitelistEntry(featureID: 0x8100, function: 11, access: .read, name: "OnboardProfiles.getCurrentDpiIndex"),
        // libratbag `hidpp20_onboard_profiles_set_current_dpi_index`: short report,
        // address `CMD_ONBOARD_PROFILES_SET_CURRENT_DPI_INDEX` (0xC0). Solaar does not call it.
        HIDPPWhitelistEntry(featureID: 0x8100, function: 12, access: .write, name: "OnboardProfiles.setCurrentDpiIndex"),
    ]

    public static let allowedFunctions: Set<HIDPPFeatureFunction> = Set(
        entries.map { HIDPPFeatureFunction(featureID: $0.featureID, function: $0.function) }
    )

    public static let allowedFeatureIDs: Set<UInt16> = Set(entries.map(\.featureID))

    public static func entry(featureID: UInt16, function: UInt8) -> HIDPPWhitelistEntry? {
        entries.first { $0.featureID == featureID && $0.function == function }
    }

    public static func isAllowed(featureID: UInt16, function: UInt8) -> Bool {
        entry(featureID: featureID, function: function) != nil
    }

    public static func validate(featureID: UInt16, function: UInt8) throws {
        guard isAllowed(featureID: featureID, function: function) else {
            throw HIDPPError.disallowedCommand(featureID: featureID, function: function)
        }
    }
}

public struct HIDPPRequest: Sendable, Equatable {
    public let devIdx: UInt8
    public let featIdx: UInt8
    public let featureID: UInt16
    public let function: UInt8
    public let swid: UInt8
    public let parameters: [UInt8]

    public var params: (UInt8, UInt8, UInt8) {
        (
            parameters.count > 0 ? parameters[0] : 0,
            parameters.count > 1 ? parameters[1] : 0,
            parameters.count > 2 ? parameters[2] : 0
        )
    }

    public var usesLongReport: Bool { parameters.count > 3 }

    public init(
        devIdx: UInt8,
        featIdx: UInt8,
        featureID: UInt16,
        function: UInt8,
        swid: UInt8 = 0x0A,
        params: (UInt8, UInt8, UInt8) = (0, 0, 0)
    ) {
        self.init(
            devIdx: devIdx,
            featIdx: featIdx,
            featureID: featureID,
            function: function,
            swid: swid,
            parameters: [params.0, params.1, params.2]
        )
    }

    public init(
        devIdx: UInt8,
        featIdx: UInt8,
        featureID: UInt16,
        function: UInt8,
        swid: UInt8 = 0x0A,
        parameters: [UInt8]
    ) {
        self.devIdx = devIdx
        self.featIdx = featIdx
        self.featureID = featureID
        self.function = function
        self.swid = swid
        self.parameters = parameters
    }

    public static func == (lhs: HIDPPRequest, rhs: HIDPPRequest) -> Bool {
        lhs.devIdx == rhs.devIdx
            && lhs.featIdx == rhs.featIdx
            && lhs.featureID == rhs.featureID
            && lhs.function == rhs.function
            && lhs.swid == rhs.swid
            && lhs.parameters == rhs.parameters
    }
}

public enum HIDPPReportKind: Sendable, Equatable {
    case short
    case long
}

public enum HIDPPMatchedResponse: Sendable, Equatable {
    case success(kind: HIDPPReportKind, payload: [UInt8])
    case hidpp10Error(code: UInt8, name: String)
    case hidpp20Error(code: UInt8, name: String)
}

public struct HIDPPProtocolVersion: Sendable, Equatable {
    public let major: UInt8
    public let minor: UInt8
    public let pingByte: UInt8
    public let pingMatched: Bool
}

public struct HIDPPGetFeatureResponse: Sendable, Equatable {
    public let featureIndex: UInt8
    public let typeFlags: UInt8
    public let version: UInt8
}

public struct HIDPPFeatureIDResponse: Sendable, Equatable {
    public let index: UInt8
    public let featureID: UInt16
    public let typeFlags: UInt8
    public let version: UInt8?
}

public enum HIDPPCodec {
    public static let shortReportID: UInt8 = 0x10
    public static let longReportID: UInt8 = 0x11
    public static let shortReportLength = 7
    public static let longReportLength = 20
    public static let hidpp10ErrorSubID: UInt8 = 0x8F
    public static let hidpp20ErrorFeatIdx: UInt8 = 0xFF
    public static let defaultSWID: UInt8 = 0x0A

    public static func validateStaticFeatureIndexInvariant(_ request: HIDPPRequest) throws {
        if request.featureID == 0x0000 && request.featIdx != 0x00 {
            throw HIDPPError.featureIndexMismatch(
                featureID: request.featureID,
                expectedFeatIdx: 0x00,
                actualFeatIdx: request.featIdx,
                reason: "IRoot (0x0000) must use featIdx 0x00"
            )
        }
        if request.featureID != 0x0000 && request.featIdx == 0x00 {
            throw HIDPPError.featureIndexMismatch(
                featureID: request.featureID,
                expectedFeatIdx: nil,
                actualFeatIdx: request.featIdx,
                reason: "Non-root feature cannot use featIdx 0x00"
            )
        }
    }

    public static func encodeShortRequest(_ request: HIDPPRequest) throws -> [UInt8] {
        try HIDPPWhitelist.validate(featureID: request.featureID, function: request.function)
        try validateStaticFeatureIndexInvariant(request)
        guard request.swid >= 1 && request.swid <= 0x0F else {
            throw HIDPPError.invalidSWID(request.swid)
        }
        guard request.function <= 0x0F else {
            throw HIDPPError.invalidFunction(request.function)
        }
        guard request.parameters.count <= 3 else {
            throw HIDPPError.malformedPacket(
                "Short request has \(request.parameters.count) parameter bytes; maximum is 3"
            )
        }
        let fnSwid = ((request.function & 0x0F) << 4) | (request.swid & 0x0F)
        return [
            shortReportID,
            request.devIdx,
            request.featIdx,
            fnSwid,
            request.params.0,
            request.params.1,
            request.params.2,
        ]
    }

    public static func encodeLongRequest(_ request: HIDPPRequest) throws -> [UInt8] {
        try HIDPPWhitelist.validate(featureID: request.featureID, function: request.function)
        try validateStaticFeatureIndexInvariant(request)
        guard request.swid >= 1 && request.swid <= 0x0F else {
            throw HIDPPError.invalidSWID(request.swid)
        }
        guard request.function <= 0x0F else {
            throw HIDPPError.invalidFunction(request.function)
        }
        guard request.parameters.count <= 16 else {
            throw HIDPPError.malformedPacket(
                "Long request has \(request.parameters.count) parameter bytes; maximum is 16"
            )
        }
        let fnSwid = ((request.function & 0x0F) << 4) | (request.swid & 0x0F)
        var bytes: [UInt8] = [longReportID, request.devIdx, request.featIdx, fnSwid]
        bytes.append(contentsOf: request.parameters)
        if bytes.count < longReportLength {
            bytes.append(contentsOf: Array(repeating: 0, count: longReportLength - bytes.count))
        }
        return bytes
    }

    public static func encodeRequest(_ request: HIDPPRequest) throws -> [UInt8] {
        if request.usesLongReport {
            return try encodeLongRequest(request)
        }
        return try encodeShortRequest(request)
    }

    public static func matchResponse(
        _ bytes: [UInt8],
        expectedDevIdx: UInt8,
        expectedFeatIdx: UInt8,
        expectedFunction: UInt8,
        expectedSWID: UInt8
    ) -> HIDPPMatchedResponse? {
        guard !bytes.isEmpty else { return nil }
        let expectedFnSwid = ((expectedFunction & 0x0F) << 4) | (expectedSWID & 0x0F)
        let reportID = bytes[0]

        switch reportID {
        case shortReportID:
            guard bytes.count >= shortReportLength else { return nil }
            guard bytes[1] == expectedDevIdx else { return nil }

            if bytes[2] == hidpp10ErrorSubID {
                guard bytes[3] == expectedFeatIdx, bytes[4] == expectedFnSwid else {
                    return nil
                }
                let errCode = bytes[5]
                return .hidpp10Error(
                    code: errCode,
                    name: HIDPPErrorNames.hidpp10ErrorName(errCode)
                )
            }

            if bytes[2] == hidpp20ErrorFeatIdx {
                guard bytes[3] == expectedFeatIdx, bytes[4] == expectedFnSwid else {
                    return nil
                }
                let errCode = bytes[5]
                return .hidpp20Error(
                    code: errCode,
                    name: HIDPPErrorNames.hidpp20ErrorName(errCode)
                )
            }

            guard bytes[2] == expectedFeatIdx, bytes[3] == expectedFnSwid else {
                return nil
            }
            return .success(kind: .short, payload: Array(bytes[4..<shortReportLength]))

        case longReportID:
            guard bytes.count >= longReportLength else { return nil }
            guard bytes[1] == expectedDevIdx else { return nil }

            if bytes[2] == hidpp20ErrorFeatIdx {
                guard bytes[3] == expectedFeatIdx, bytes[4] == expectedFnSwid else {
                    return nil
                }
                let errCode = bytes[5]
                return .hidpp20Error(
                    code: errCode,
                    name: HIDPPErrorNames.hidpp20ErrorName(errCode)
                )
            }

            guard bytes[2] == expectedFeatIdx, bytes[3] == expectedFnSwid else {
                return nil
            }
            return .success(kind: .long, payload: Array(bytes[4..<longReportLength]))

        default:
            return nil
        }
    }

    public static func decodeProtocolVersion(
        payload: [UInt8],
        expectedPingByte: UInt8
    ) throws -> HIDPPProtocolVersion {
        guard payload.count >= 3 else {
            throw HIDPPError.malformedPacket("getProtocolVersion payload too short (\(payload.count) bytes)")
        }
        let major = payload[0]
        let minor = payload[1]
        let echoed = payload[2]
        return HIDPPProtocolVersion(
            major: major,
            minor: minor,
            pingByte: echoed,
            pingMatched: echoed == expectedPingByte
        )
    }

    public static func decodeGetFeature(payload: [UInt8]) throws -> HIDPPGetFeatureResponse {
        guard payload.count >= 3 else {
            throw HIDPPError.malformedPacket("getFeature payload too short (\(payload.count) bytes)")
        }
        return HIDPPGetFeatureResponse(
            featureIndex: payload[0],
            typeFlags: payload[1],
            version: payload[2]
        )
    }

    public static func decodeFeatureSetCount(payload: [UInt8]) throws -> UInt8 {
        guard payload.count >= 1 else {
            throw HIDPPError.malformedPacket("getCount payload is empty")
        }
        return payload[0]
    }

    public static func decodeFeatureID(index: UInt8, payload: [UInt8]) throws -> HIDPPFeatureIDResponse {
        guard payload.count >= 3 else {
            throw HIDPPError.malformedPacket("getFeatureID payload too short (\(payload.count) bytes)")
        }
        let featureID = (UInt16(payload[0]) << 8) | UInt16(payload[1])
        let typeFlags = payload[2]
        let version: UInt8? = payload.count >= 4 ? payload[3] : nil
        return HIDPPFeatureIDResponse(
            index: index,
            featureID: featureID,
            typeFlags: typeFlags,
            version: version
        )
    }

    public static func decodeDeviceNameLength(payload: [UInt8]) throws -> Int {
        guard payload.count >= 1 else {
            throw HIDPPError.malformedPacket("deviceName getCount payload is empty")
        }
        return Int(payload[0])
    }

    public struct NameChunkAppendResult: Sendable, Equatable {
        public let bytesAdded: Int
        public let reachedNullTerminator: Bool
    }

    @discardableResult
    public static func appendDeviceNameChunk(
        payload: [UInt8],
        into buffer: inout [UInt8],
        expectedLength: Int
    ) -> NameChunkAppendResult {
        guard expectedLength > buffer.count, !payload.isEmpty else {
            return NameChunkAppendResult(bytesAdded: 0, reachedNullTerminator: false)
        }
        let remaining = expectedLength - buffer.count
        let sliceCount = min(payload.count, remaining)
        let slice = payload.prefix(sliceCount)
        var added = 0
        var hitNull = false
        for byte in slice {
            if byte == 0x00 {
                hitNull = true
                break
            }
            buffer.append(byte)
            added += 1
        }
        return NameChunkAppendResult(bytesAdded: added, reachedNullTerminator: hitNull)
    }

    public static func finalizeDeviceName(_ buffer: [UInt8]) -> String {
        let trimmed: [UInt8]
        if let firstNull = buffer.firstIndex(of: 0x00) {
            trimmed = Array(buffer[..<firstNull])
        } else {
            trimmed = buffer
        }
        return String(decoding: trimmed, as: UTF8.self)
    }

    public static func decodeDeviceType(payload: [UInt8]) throws -> String {
        guard payload.count >= 1 else {
            throw HIDPPError.malformedPacket("getDeviceType payload is empty")
        }
        return HIDPPDeviceTypes.name(for: payload[0])
    }
}
