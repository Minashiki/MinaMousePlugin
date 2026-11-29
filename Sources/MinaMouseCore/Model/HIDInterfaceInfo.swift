import Foundation

public struct HIDUsagePair: Codable, Sendable, Equatable, Hashable {
    public let usagePage: UInt32
    public let usagePageHex: String
    public let usage: UInt32
    public let usageHex: String

    public init(usagePage: UInt32, usage: UInt32) {
        self.usagePage = usagePage
        self.usagePageHex = HexFormat.hex16(usagePage)
        self.usage = usage
        self.usageHex = HexFormat.hex16(usage)
    }
}

public struct HIDInterfaceInfo: Codable, Sendable, Equatable {
    public let vendorID: UInt32
    public let vendorIDHex: String
    public let productID: UInt32
    public let productIDHex: String
    public let manufacturer: String?
    public let product: String?
    public let transport: String?
    public let locationID: UInt32?
    public let locationIDHex: String?
    public let primaryUsagePage: UInt32?
    public let primaryUsagePageHex: String?
    public let primaryUsage: UInt32?
    public let primaryUsageHex: String?
    public let deviceUsagePairs: [HIDUsagePair]
    public let maxInputReportSize: Int?
    public let maxOutputReportSize: Int?
    public let maxFeatureReportSize: Int?
    public let serialNumber: String?

    public init(
        vendorID: UInt32,
        productID: UInt32,
        manufacturer: String?,
        product: String?,
        transport: String?,
        locationID: UInt32?,
        primaryUsagePage: UInt32?,
        primaryUsage: UInt32?,
        deviceUsagePairs: [HIDUsagePair],
        maxInputReportSize: Int?,
        maxOutputReportSize: Int?,
        maxFeatureReportSize: Int?,
        serialNumber: String?
    ) {
        self.vendorID = vendorID
        self.vendorIDHex = HexFormat.hex16(vendorID)
        self.productID = productID
        self.productIDHex = HexFormat.hex16(productID)
        self.manufacturer = manufacturer
        self.product = product
        self.transport = transport
        self.locationID = locationID
        self.locationIDHex = locationID.map { HexFormat.hex32($0) }
        self.primaryUsagePage = primaryUsagePage
        self.primaryUsagePageHex = primaryUsagePage.map { HexFormat.hex16($0) }
        self.primaryUsage = primaryUsage
        self.primaryUsageHex = primaryUsage.map { HexFormat.hex16($0) }
        self.deviceUsagePairs = deviceUsagePairs
        self.maxInputReportSize = maxInputReportSize
        self.maxOutputReportSize = maxOutputReportSize
        self.maxFeatureReportSize = maxFeatureReportSize
        self.serialNumber = serialNumber
    }
}

public struct HIDPhysicalDeviceGroup: Codable, Sendable, Equatable {
    public let vendorID: UInt32
    public let vendorIDHex: String
    public let productID: UInt32
    public let productIDHex: String
    public let locationID: UInt32?
    public let locationIDHex: String?
    public let manufacturer: String?
    public let product: String?
    public let transport: String?
    public let serialNumber: String?
    public let interfaces: [HIDInterfaceInfo]

    public init(interfaces: [HIDInterfaceInfo]) {
        let first = interfaces.first
        self.vendorID = first?.vendorID ?? 0
        self.vendorIDHex = HexFormat.hex16(self.vendorID)
        self.productID = first?.productID ?? 0
        self.productIDHex = HexFormat.hex16(self.productID)
        self.locationID = first?.locationID
        self.locationIDHex = first?.locationIDHex
        self.manufacturer = interfaces.compactMap(\.manufacturer).first
        self.product = interfaces.compactMap(\.product).first
        self.transport = interfaces.compactMap(\.transport).first
        self.serialNumber = interfaces.compactMap(\.serialNumber).first
        self.interfaces = interfaces
    }
}

public struct HIDDescriptorDump: Codable, Sendable, Equatable {
    public let vendorID: UInt32
    public let vendorIDHex: String
    public let productID: UInt32
    public let productIDHex: String
    public let manufacturer: String?
    public let product: String?
    public let transport: String?
    public let locationID: UInt32?
    public let locationIDHex: String?
    public let primaryUsagePage: UInt32?
    public let primaryUsagePageHex: String?
    public let primaryUsage: UInt32?
    public let primaryUsageHex: String?
    public let deviceUsagePairs: [HIDUsagePair]
    public let maxInputReportSize: Int?
    public let maxOutputReportSize: Int?
    public let maxFeatureReportSize: Int?
    public let serialNumber: String?
    public let reportDescriptorLength: Int
    public let reportDescriptorHex: String

    public init(interface: HIDInterfaceInfo, reportDescriptor: Data?) {
        self.vendorID = interface.vendorID
        self.vendorIDHex = interface.vendorIDHex
        self.productID = interface.productID
        self.productIDHex = interface.productIDHex
        self.manufacturer = interface.manufacturer
        self.product = interface.product
        self.transport = interface.transport
        self.locationID = interface.locationID
        self.locationIDHex = interface.locationIDHex
        self.primaryUsagePage = interface.primaryUsagePage
        self.primaryUsagePageHex = interface.primaryUsagePageHex
        self.primaryUsage = interface.primaryUsage
        self.primaryUsageHex = interface.primaryUsageHex
        self.deviceUsagePairs = interface.deviceUsagePairs
        self.maxInputReportSize = interface.maxInputReportSize
        self.maxOutputReportSize = interface.maxOutputReportSize
        self.maxFeatureReportSize = interface.maxFeatureReportSize
        self.serialNumber = interface.serialNumber
        let data = reportDescriptor ?? Data()
        self.reportDescriptorLength = data.count
        self.reportDescriptorHex = HexFormat.continuousHex(data)
    }
}

public enum HexFormat {
    public static func hex8(_ value: UInt8) -> String {
        String(format: "0x%02X", value)
    }

    public static func hex16(_ value: UInt16) -> String {
        String(format: "0x%04X", value)
    }

    public static func hex16(_ value: UInt32) -> String {
        String(format: "0x%04X", value)
    }

    public static func hex32(_ value: UInt32) -> String {
        String(format: "0x%08X", value)
    }

    public static func hex32(_ value: Int32) -> String {
        String(format: "0x%08X", UInt32(bitPattern: value))
    }

    public static func continuousHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func continuousHex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func spacedHex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

public enum DescriptorFormatting {
    public static func filename(for info: HIDInterfaceInfo) -> String {
        let vid = String(format: "%04x", info.vendorID)
        let pid = String(format: "%04x", info.productID)
        let loc = String(format: "%08x", info.locationID ?? 0)
        let usagePage = info.primaryUsagePage ?? info.deviceUsagePairs.first?.usagePage ?? 0
        let usage = info.primaryUsage ?? info.deviceUsagePairs.first?.usage ?? 0
        let up = String(format: "%04x", usagePage)
        let u = String(format: "%04x", usage)
        return "\(vid)_\(pid)_\(loc)_\(up)_\(u).json"
    }
}
