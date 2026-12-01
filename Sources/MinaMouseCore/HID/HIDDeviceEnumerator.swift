import Foundation
import IOKit
import IOKit.hid

public struct EnumeratedHIDDevice {
    public let manager: IOHIDManager
    public let device: IOHIDDevice
    public let info: HIDInterfaceInfo
}

public enum HIDDeviceEnumerator {
    public static func enumerateAll(includeAll: Bool = true) -> [HIDInterfaceInfo] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return []
        }
        let all = deviceSet.map { readInterfaceInfo(from: $0) }
        let filtered = filterInterfaces(all, includeAll: includeAll)
        return sortInterfaces(filtered)
    }

    public static func enumerateDescriptors(includeAll: Bool = false) -> [HIDDescriptorDump] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return []
        }
        let pairs: [(HIDInterfaceInfo, Data?)] = deviceSet.map { device in
            let info = readInterfaceInfo(from: device)
            let descriptor = readReportDescriptor(from: device)
            return (info, descriptor)
        }
        let filtered = pairs.filter { pair in
            includeAll || (pair.0.vendorID != 0x05AC && pair.0.vendorID != 0)
        }
        let sorted = filtered.sorted { lhs, rhs in
            interfaceSortOrder(lhs.0, rhs.0)
        }
        return sorted.map { HIDDescriptorDump(interface: $0.0, reportDescriptor: $0.1) }
    }

    public static func findLogitechVendorInterfaces() -> [EnumeratedHIDDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return []
        }
        let matches = deviceSet.compactMap { device -> EnumeratedHIDDevice? in
            let info = readInterfaceInfo(from: device)
            guard info.vendorID == 0x046D else { return nil }
            let hasVendorUsagePage = info.deviceUsagePairs.contains { $0.usagePage == 0xFF00 }
            guard hasVendorUsagePage else { return nil }
            return EnumeratedHIDDevice(manager: manager, device: device, info: info)
        }
        return matches.sorted { interfaceSortOrder($0.info, $1.info) }
    }

    /// Razer Viper V4 Pro command interface only: VID `0x1532`, PID `0x00E6`,
    /// usage `0x000C:0x0001`. The `0xFF13` interface is never returned.
    public static func findRazerCommandInterfaces() -> [EnumeratedHIDDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        guard let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return []
        }
        let matches = deviceSet.compactMap { device -> EnumeratedHIDDevice? in
            let info = readInterfaceInfo(from: device)
            guard RazerDeviceProfile.matchesCommandInterface(info) else { return nil }
            return EnumeratedHIDDevice(manager: manager, device: device, info: info)
        }
        return matches.sorted { interfaceSortOrder($0.info, $1.info) }
    }

    /// Product IDs for VID `0x1532`, without opening any interface.
    public static func razerProductIDs() -> [UInt32] {
        let ids = Set(enumerateAll(includeAll: true).filter { $0.vendorID == RazerDeviceProfile.vendorID }.map(\.productID))
        return ids.sorted()
    }

    public static func filterInterfaces(_ interfaces: [HIDInterfaceInfo], includeAll: Bool) -> [HIDInterfaceInfo] {
        if includeAll {
            return interfaces
        }
        return interfaces.filter { $0.vendorID != 0x05AC && $0.vendorID != 0 }
    }

    public static func groupByPhysicalDevice(_ interfaces: [HIDInterfaceInfo]) -> [HIDPhysicalDeviceGroup] {
        struct GroupKey: Hashable {
            let vendorID: UInt32
            let productID: UInt32
            let locationID: UInt32?
        }

        var order: [GroupKey] = []
        var grouped: [GroupKey: [HIDInterfaceInfo]] = [:]
        for item in sortInterfaces(interfaces) {
            let key = GroupKey(vendorID: item.vendorID, productID: item.productID, locationID: item.locationID)
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = []
            }
            grouped[key]?.append(item)
        }
        return order.compactMap { key in
            guard let items = grouped[key] else { return nil }
            return HIDPhysicalDeviceGroup(interfaces: items)
        }
    }

    public static func checkListenEventAccess() -> HIDAccessInfo {
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let status: String
        switch access {
        case kIOHIDAccessTypeGranted:
            status = "granted (kIOHIDAccessTypeGranted)"
        case kIOHIDAccessTypeDenied:
            status = "denied (kIOHIDAccessTypeDenied)"
        case kIOHIDAccessTypeUnknown:
            status = "unknown (kIOHIDAccessTypeUnknown)"
        default:
            status = "other (\(access.rawValue))"
        }
        return HIDAccessInfo(rawValue: access.rawValue, status: status)
    }

    private static func sortInterfaces(_ interfaces: [HIDInterfaceInfo]) -> [HIDInterfaceInfo] {
        interfaces.sorted(by: interfaceSortOrder)
    }

    private static func interfaceSortOrder(_ lhs: HIDInterfaceInfo, _ rhs: HIDInterfaceInfo) -> Bool {
        if lhs.vendorID != rhs.vendorID { return lhs.vendorID < rhs.vendorID }
        if lhs.productID != rhs.productID { return lhs.productID < rhs.productID }
        if (lhs.locationID ?? 0) != (rhs.locationID ?? 0) {
            return (lhs.locationID ?? 0) < (rhs.locationID ?? 0)
        }
        if (lhs.primaryUsagePage ?? 0) != (rhs.primaryUsagePage ?? 0) {
            return (lhs.primaryUsagePage ?? 0) < (rhs.primaryUsagePage ?? 0)
        }
        return (lhs.primaryUsage ?? 0) < (rhs.primaryUsage ?? 0)
    }

    private static func readInterfaceInfo(from device: IOHIDDevice) -> HIDInterfaceInfo {
        let vendorID = readUInt32(device, key: kIOHIDVendorIDKey) ?? 0
        let productID = readUInt32(device, key: kIOHIDProductIDKey) ?? 0
        let manufacturer = readString(device, key: kIOHIDManufacturerKey)
        let product = readString(device, key: kIOHIDProductKey)
        let transport = readString(device, key: kIOHIDTransportKey)
        let locationID = readUInt32(device, key: kIOHIDLocationIDKey)
        let primaryUsagePage = readUInt32(device, key: kIOHIDPrimaryUsagePageKey)
        let primaryUsage = readUInt32(device, key: kIOHIDPrimaryUsageKey)
        let usagePairs = readUsagePairs(device)
        let maxIn = readInt(device, key: kIOHIDMaxInputReportSizeKey)
        let maxOut = readInt(device, key: kIOHIDMaxOutputReportSizeKey)
        let maxFeat = readInt(device, key: kIOHIDMaxFeatureReportSizeKey)
        let serialNumber = readString(device, key: kIOHIDSerialNumberKey)

        return HIDInterfaceInfo(
            vendorID: vendorID,
            productID: productID,
            manufacturer: manufacturer,
            product: product,
            transport: transport,
            locationID: locationID,
            primaryUsagePage: primaryUsagePage,
            primaryUsage: primaryUsage,
            deviceUsagePairs: usagePairs,
            maxInputReportSize: maxIn,
            maxOutputReportSize: maxOut,
            maxFeatureReportSize: maxFeat,
            serialNumber: serialNumber
        )
    }

    private static func readReportDescriptor(from device: IOHIDDevice) -> Data? {
        guard let value = IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) else {
            return nil
        }
        return value as? Data
    }

    private static func readString(_ device: IOHIDDevice, key: String) -> String? {
        guard let value = IOHIDDeviceGetProperty(device, key as CFString) else {
            return nil
        }
        return value as? String
    }

    private static func readInt(_ device: IOHIDDevice, key: String) -> Int? {
        guard let value = IOHIDDeviceGetProperty(device, key as CFString) else {
            return nil
        }
        if let num = value as? NSNumber {
            return num.intValue
        }
        return value as? Int
    }

    private static func readUInt32(_ device: IOHIDDevice, key: String) -> UInt32? {
        guard let value = IOHIDDeviceGetProperty(device, key as CFString) else {
            return nil
        }
        if let num = value as? NSNumber {
            return num.uint32Value
        }
        return value as? UInt32
    }

    private static func readUsagePairs(_ device: IOHIDDevice) -> [HIDUsagePair] {
        guard let rawPairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] else {
            return []
        }
        return rawPairs.compactMap { dict in
            guard
                let upNum = dict[kIOHIDDeviceUsagePageKey] as? NSNumber,
                let uNum = dict[kIOHIDDeviceUsageKey] as? NSNumber
            else {
                return nil
            }
            return HIDUsagePair(usagePage: upNum.uint32Value, usage: uNum.uint32Value)
        }
    }
}
