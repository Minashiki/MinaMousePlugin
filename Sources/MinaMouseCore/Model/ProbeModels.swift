import Foundation

public struct HIDAccessInfo: Codable, Sendable, Equatable {
    public let rawValue: UInt32
    public let status: String

    public init(rawValue: UInt32, status: String) {
        self.rawValue = rawValue
        self.status = status
    }
}

public struct HIDPPFeatureEntry: Codable, Sendable, Equatable {
    public let index: UInt8
    public let indexHex: String
    public let featureID: UInt16
    public let featureIDHex: String
    public let name: String
    public let typeFlags: UInt8
    public let typeFlagsHex: String
    public let typeFlagNames: [String]
    public let version: UInt8?

    public init(
        index: UInt8,
        featureID: UInt16,
        name: String,
        typeFlags: UInt8,
        typeFlagNames: [String],
        version: UInt8?
    ) {
        self.index = index
        self.indexHex = HexFormat.hex8(index)
        self.featureID = featureID
        self.featureIDHex = HexFormat.hex16(featureID)
        self.name = name
        self.typeFlags = typeFlags
        self.typeFlagsHex = HexFormat.hex8(typeFlags)
        self.typeFlagNames = typeFlagNames
        self.version = version
    }
}

public struct HIDPPFeatureReadFailure: Codable, Sendable, Equatable {
    public let index: UInt8
    public let indexHex: String
    public let error: String

    public init(index: UInt8, error: String) {
        self.index = index
        self.indexHex = HexFormat.hex8(index)
        self.error = error
    }
}

public struct HIDPPDeviceSummary: Codable, Sendable, Equatable {
    public let devIdx: UInt8
    public let devIdxHex: String
    public let deviceName: String?
    public let deviceType: String?
    public let batteryFeatures: [String]
    public let dpiFeatures: [String]
    public let supportsOnboardProfiles: Bool
    public let featureCountRead: Int
    public let featureCountTotal: Int?
    public let featureTableError: String?

    public init(
        devIdx: UInt8,
        deviceName: String?,
        deviceType: String?,
        batteryFeatures: [String],
        dpiFeatures: [String],
        supportsOnboardProfiles: Bool,
        featureCountRead: Int = 0,
        featureCountTotal: Int? = nil,
        featureTableError: String? = nil
    ) {
        self.devIdx = devIdx
        self.devIdxHex = HexFormat.hex8(devIdx)
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.batteryFeatures = batteryFeatures
        self.dpiFeatures = dpiFeatures
        self.supportsOnboardProfiles = supportsOnboardProfiles
        self.featureCountRead = featureCountRead
        self.featureCountTotal = featureCountTotal
        self.featureTableError = featureTableError
    }
}

public enum HIDPPDeviceProbeStatus: String, Codable, Sendable, Equatable {
    case hidpp20 = "hidpp20"
    case hidpp10OrOffline = "hidpp10_or_offline"
    case hidpp20Error = "hidpp20_error"
    case noResponse = "no_response"
    case transportError = "transport_error"
}

public struct HIDPPDeviceProbeResult: Codable, Sendable, Equatable {
    public let devIdx: UInt8
    public let devIdxHex: String
    public let status: HIDPPDeviceProbeStatus
    public let protocolMajor: UInt8?
    public let protocolMinor: UInt8?
    public let protocolVersion: String?
    public let pingByteMatched: Bool?
    public let errorCode: UInt8?
    public let errorCodeHex: String?
    public let errorName: String?
    public let message: String?
    public let deviceName: String?
    public let deviceType: String?
    public let expectedFeatureCount: Int?
    public let featureTableError: String?
    public let features: [HIDPPFeatureEntry]
    public let featureFailures: [HIDPPFeatureReadFailure]
    public let summary: HIDPPDeviceSummary?

    public init(
        devIdx: UInt8,
        status: HIDPPDeviceProbeStatus,
        protocolMajor: UInt8? = nil,
        protocolMinor: UInt8? = nil,
        pingByteMatched: Bool? = nil,
        errorCode: UInt8? = nil,
        errorName: String? = nil,
        message: String? = nil,
        deviceName: String? = nil,
        deviceType: String? = nil,
        expectedFeatureCount: Int? = nil,
        featureTableError: String? = nil,
        features: [HIDPPFeatureEntry] = [],
        featureFailures: [HIDPPFeatureReadFailure] = [],
        summary: HIDPPDeviceSummary? = nil
    ) {
        self.devIdx = devIdx
        self.devIdxHex = HexFormat.hex8(devIdx)
        self.status = status
        self.protocolMajor = protocolMajor
        self.protocolMinor = protocolMinor
        if let major = protocolMajor, let minor = protocolMinor {
            self.protocolVersion = "\(major).\(minor)"
        } else {
            self.protocolVersion = nil
        }
        self.pingByteMatched = pingByteMatched
        self.errorCode = errorCode
        self.errorCodeHex = errorCode.map { HexFormat.hex8($0) }
        self.errorName = errorName
        self.message = message
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.expectedFeatureCount = expectedFeatureCount
        self.featureTableError = featureTableError
        self.features = features
        self.featureFailures = featureFailures
        self.summary = summary
    }
}

public struct LogitechProbeReport: Codable, Sendable, Equatable {
    public let interfaceFound: Bool
    public let interface: HIDInterfaceInfo?
    public let openReturnCode: Int32?
    public let openReturnHex: String?
    public let openReturnName: String?
    public let listenEventAccess: HIDAccessInfo
    public let devices: [HIDPPDeviceProbeResult]
    public let onlineSummaries: [HIDPPDeviceSummary]
    public let exitCode: Int32

    public init(
        interfaceFound: Bool,
        interface: HIDInterfaceInfo?,
        openReturnCode: Int32?,
        openReturnName: String?,
        listenEventAccess: HIDAccessInfo,
        devices: [HIDPPDeviceProbeResult],
        onlineSummaries: [HIDPPDeviceSummary],
        exitCode: Int32
    ) {
        self.interfaceFound = interfaceFound
        self.interface = interface
        self.openReturnCode = openReturnCode
        self.openReturnHex = openReturnCode.map { HexFormat.hex32($0) }
        self.openReturnName = openReturnName
        self.listenEventAccess = listenEventAccess
        self.devices = devices
        self.onlineSummaries = onlineSummaries
        self.exitCode = exitCode
    }
}
