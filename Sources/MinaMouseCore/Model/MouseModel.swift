import Foundation

public enum MouseVendor: String, Codable, Sendable, Equatable {
    case logitech
    case razer
}

public enum MouseConnection: String, Codable, Sendable, Equatable {
    case receiver
    case wired
    case bluetooth
}

public struct MouseDevice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let vendor: MouseVendor
    public let modelName: String?
    public let connection: MouseConnection
    public let online: Bool

    public init(
        id: String,
        vendor: MouseVendor,
        modelName: String?,
        connection: MouseConnection,
        online: Bool
    ) {
        self.id = id
        self.vendor = vendor
        self.modelName = modelName
        self.connection = connection
        self.online = online
    }
}

public enum BatteryLevel: String, Codable, Sendable, Equatable {
    case critical
    case low
    case good
    case full
    case unknown
}

public enum ChargingStatus: String, Codable, Sendable, Equatable {
    case discharging
    case charging
    case almostFull
    case full
    case slowCharging
    case batteryError
    case overheating
    case unknown
}

public enum OnboardMode: String, Codable, Sendable, Equatable {
    case onboard
    case host
    case other
}

public struct BatteryState: Codable, Sendable, Equatable {
    public let percentage: Int?
    /// The raw discharge byte. `percentage` is nil when this is 0 (not reported)
    /// or greater than 100 (unknown).
    public let percentageRaw: UInt8
    public let level: BatteryLevel
    public let levelBits: Int
    public let charging: ChargingStatus
    public let externalPower: Bool
    public let externalPowerRaw: UInt8
    public let readAt: Date

    public init(
        percentage: Int?,
        percentageRaw: UInt8,
        level: BatteryLevel,
        levelBits: Int,
        charging: ChargingStatus,
        externalPower: Bool,
        externalPowerRaw: UInt8,
        readAt: Date
    ) {
        self.percentage = percentage
        self.percentageRaw = percentageRaw
        self.level = level
        self.levelBits = levelBits
        self.charging = charging
        self.externalPower = externalPower
        self.externalPowerRaw = externalPowerRaw
        self.readAt = readAt
    }
}

public struct DPIRangeSegment: Codable, Sendable, Equatable {
    public let start: Int
    public let end: Int
    public let step: Int

    public init(start: Int, end: Int, step: Int) {
        self.start = start
        self.end = end
        self.step = step
    }
}

public struct DPIState: Codable, Sendable, Equatable {
    public let currentX: Int
    public let currentY: Int?
    public let defaultX: Int
    public let defaultY: Int?
    public let rangesX: [DPIRangeSegment]
    public let rangesY: [DPIRangeSegment]
    public let lod: Int?
    public let supportsYAxis: Bool
    public let supportsLOD: Bool
    public let onboardMode: OnboardMode?
    public let onboardModeRaw: UInt8?

    public init(
        currentX: Int,
        currentY: Int?,
        defaultX: Int,
        defaultY: Int?,
        rangesX: [DPIRangeSegment],
        rangesY: [DPIRangeSegment],
        lod: Int?,
        supportsYAxis: Bool,
        supportsLOD: Bool,
        onboardMode: OnboardMode?,
        onboardModeRaw: UInt8?
    ) {
        self.currentX = currentX
        self.currentY = currentY
        self.defaultX = defaultX
        self.defaultY = defaultY
        self.rangesX = rangesX
        self.rangesY = rangesY
        self.lod = lod
        self.supportsYAxis = supportsYAxis
        self.supportsLOD = supportsLOD
        self.onboardMode = onboardMode
        self.onboardModeRaw = onboardModeRaw
    }
}

/// One entry from a Razer DPI stage list (`0x04/0x86`). Display only.
public struct DPIStage: Codable, Sendable, Equatable {
    public let index: Int
    public let x: Int
    public let y: Int

    public init(index: Int, x: Int, y: Int) {
        self.index = index
        self.x = x
        self.y = y
    }
}

/// Read-only stage list. `activeIndex` is the stage number the mouse reported.
public struct DPIStageList: Codable, Sendable, Equatable {
    public let activeIndex: Int
    public let stages: [DPIStage]

    public init(activeIndex: Int, stages: [DPIStage]) {
        self.activeIndex = activeIndex
        self.stages = stages
    }
}

public struct DPISetResult: Codable, Sendable, Equatable {
    public let previousX: Int
    public let previousY: Int?
    public let requested: Int
    public let readbackX: Int?
    public let readbackY: Int?
    public let dryRun: Bool
    public let requestBytes: [UInt8]
    public let requestHex: String

    public init(
        previousX: Int,
        previousY: Int?,
        requested: Int,
        readbackX: Int?,
        readbackY: Int?,
        dryRun: Bool,
        requestBytes: [UInt8]
    ) {
        self.previousX = previousX
        self.previousY = previousY
        self.requested = requested
        self.readbackX = readbackX
        self.readbackY = readbackY
        self.dryRun = dryRun
        self.requestBytes = requestBytes
        self.requestHex = HexFormat.spacedHex(requestBytes)
    }
}

/// Live onboard DPI slot. `dpi` is the X value read from `0x2202` fn5.
/// The index is not translated into a DPI number from profile memory.
public struct DPIIndexState: Codable, Sendable, Equatable {
    public let mode: OnboardMode
    public let modeRaw: UInt8
    public let index: UInt8
    public let dpi: Int
    public let dpiY: Int

    public init(mode: OnboardMode, modeRaw: UInt8, index: UInt8, dpi: Int, dpiY: Int) {
        self.mode = mode
        self.modeRaw = modeRaw
        self.index = index
        self.dpi = dpi
        self.dpiY = dpiY
    }
}

public struct DPIIndexSetResult: Codable, Sendable, Equatable {
    public let mode: OnboardMode
    public let modeRaw: UInt8
    public let previousIndex: UInt8
    public let previousDPI: Int
    public let previousDPIY: Int
    public let requested: Int
    public let readbackIndex: UInt8?
    public let readbackDPI: Int?
    public let readbackDPIY: Int?
    public let dryRun: Bool
    public let unchanged: Bool
    public let requestBytes: [UInt8]
    public let requestHex: String

    public init(
        mode: OnboardMode,
        modeRaw: UInt8,
        previousIndex: UInt8,
        previousDPI: Int,
        previousDPIY: Int,
        requested: Int,
        readbackIndex: UInt8?,
        readbackDPI: Int?,
        readbackDPIY: Int?,
        dryRun: Bool,
        unchanged: Bool,
        requestBytes: [UInt8]
    ) {
        self.mode = mode
        self.modeRaw = modeRaw
        self.previousIndex = previousIndex
        self.previousDPI = previousDPI
        self.previousDPIY = previousDPIY
        self.requested = requested
        self.readbackIndex = readbackIndex
        self.readbackDPI = readbackDPI
        self.readbackDPIY = readbackDPIY
        self.dryRun = dryRun
        self.unchanged = unchanged
        self.requestBytes = requestBytes
        self.requestHex = HexFormat.spacedHex(requestBytes)
    }
}

public protocol MouseControlling: AnyObject {
    var device: MouseDevice { get }
    func readBattery() throws -> BatteryState
    func readDPI() throws -> DPIState
    func setDPI(_ value: Int) throws -> DPISetResult
}
