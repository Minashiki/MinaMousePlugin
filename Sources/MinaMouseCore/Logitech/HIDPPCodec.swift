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
    case invalidSWID(UInt8)
    case invalidFunction(UInt8)
    case malformedPacket(String)
    case hidpp10Error(code: UInt8, name: String)
    case hidpp20Error(code: UInt8, name: String)
    case timeout
    case transportFailure(String)

    public var errorDescription: String? {
        switch self {
        case let .disallowedCommand(featureID, function):
            return "Disallowed HID++ command: feature \(HexFormat.hex16(featureID)) fn\(function) is not in the M1 read-only whitelist"
        case let .featureIndexMismatch(featureID, expected, actual, reason):
            let expStr = expected.map { HexFormat.hex8($0) } ?? "unresolved"
            return "Feature index mismatch for \(HexFormat.hex16(featureID)): expected \(expStr), got \(HexFormat.hex8(actual)) (\(reason))"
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
            return "HID++ request timed out"
        case let .transportFailure(msg):
            return "HID transport failure: \(msg)"
        }
    }
}

public enum HIDPPWhitelist {
    public static let allowedFunctions: Set<HIDPPFeatureFunction> = [
        HIDPPFeatureFunction(featureID: 0x0000, function: 0), // IRoot.getFeature
        HIDPPFeatureFunction(featureID: 0x0000, function: 1), // IRoot.getProtocolVersion
        HIDPPFeatureFunction(featureID: 0x0001, function: 0), // IFeatureSet.getCount
        HIDPPFeatureFunction(featureID: 0x0001, function: 1), // IFeatureSet.getFeatureID
        HIDPPFeatureFunction(featureID: 0x0005, function: 0), // IDeviceName.getCount
        HIDPPFeatureFunction(featureID: 0x0005, function: 1), // IDeviceName.getDeviceName
        HIDPPFeatureFunction(featureID: 0x0005, function: 2), // IDeviceName.getDeviceType
    ]

    public static let allowedFeatureIDs: Set<UInt16> = Set(allowedFunctions.map(\.featureID))

    public static func isAllowed(featureID: UInt16, function: UInt8) -> Bool {
        allowedFunctions.contains(HIDPPFeatureFunction(featureID: featureID, function: function))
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
    public let params: (UInt8, UInt8, UInt8)

    public init(
        devIdx: UInt8,
        featIdx: UInt8,
        featureID: UInt16,
        function: UInt8,
        swid: UInt8 = 0x0A,
        params: (UInt8, UInt8, UInt8) = (0, 0, 0)
    ) {
        self.devIdx = devIdx
        self.featIdx = featIdx
        self.featureID = featureID
        self.function = function
        self.swid = swid
        self.params = params
    }

    public static func == (lhs: HIDPPRequest, rhs: HIDPPRequest) -> Bool {
        lhs.devIdx == rhs.devIdx
            && lhs.featIdx == rhs.featIdx
            && lhs.featureID == rhs.featureID
            && lhs.function == rhs.function
            && lhs.swid == rhs.swid
            && lhs.params.0 == rhs.params.0
            && lhs.params.1 == rhs.params.1
            && lhs.params.2 == rhs.params.2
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
