import Darwin
import Foundation
import IOKit
import IOKit.hid
import MinaMouseCLI
import MinaMouseCore

private func printStderr(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .custom { date, encoder in
        var container = encoder.singleValueContainer()
        try container.encode(formatUTC(date))
    }
    let data = try encoder.encode(value)
    return String(decoding: data, as: UTF8.self)
}

private func runList(includeAll: Bool, json: Bool, verbose: Bool) -> Int32 {
    let interfaces = HIDDeviceEnumerator.enumerateAll(includeAll: includeAll)
    let groups = HIDDeviceEnumerator.groupByPhysicalDevice(interfaces)
    if verbose {
        printStderr("[verbose] Enumerated \(interfaces.count) interface(s) across \(groups.count) physical device(s).")
    }

    if json {
        do {
            print(try encodeJSON(groups))
            return 0
        } catch {
            printStderr("JSON encoding failed: \(error.localizedDescription)")
            return 1
        }
    }

    if groups.isEmpty {
        print("No HID devices found (use --all to include Apple built-in/virtual devices).")
        return 0
    }

    for (groupIdx, group) in groups.enumerated() {
        let productTitle = group.product ?? "(Unknown Product)"
        let mfgTitle = group.manufacturer ?? "(Unknown Manufacturer)"
        let locStr = group.locationIDHex ?? "N/A"
        print("[\(groupIdx + 1)] \(mfgTitle) - \(productTitle)")
        print("    VID: \(group.vendorIDHex)  PID: \(group.productIDHex)  LocationID: \(locStr)  Transport: \(group.transport ?? "N/A")")
        if let serial = group.serialNumber, !serial.isEmpty {
            print("    SerialNumber: \(serial)")
        }
        print("    Interfaces (\(group.interfaces.count)):")
        for (ifIdx, iface) in group.interfaces.enumerated() {
            let up = iface.primaryUsagePageHex ?? "N/A"
            let u = iface.primaryUsageHex ?? "N/A"
            let pairsStr = iface.deviceUsagePairs
                .map { "\($0.usagePageHex):\($0.usageHex)" }
                .joined(separator: ", ")
            let inSz = iface.maxInputReportSize.map(String.init) ?? "N/A"
            let outSz = iface.maxOutputReportSize.map(String.init) ?? "N/A"
            let featSz = iface.maxFeatureReportSize.map(String.init) ?? "N/A"
            print("      (\(ifIdx + 1)) PrimaryUsagePage: \(up)  PrimaryUsage: \(u)")
            print("          DeviceUsagePairs: [\(pairsStr)]")
            print("          MaxReportSize (In/Out/Feature): \(inSz) / \(outSz) / \(featSz)")
            if let ifProduct = iface.product, ifProduct != group.product {
                print("          Product: \(ifProduct)")
            }
            if let ifSerial = iface.serialNumber, ifSerial != group.serialNumber {
                print("          SerialNumber: \(ifSerial)")
            }
        }
    }
    return 0
}

private func runDumpDescriptors(outDir: String, includeAll: Bool, verbose: Bool) -> Int32 {
    let dumps = HIDDeviceEnumerator.enumerateDescriptors(includeAll: includeAll)
    let fileManager = FileManager.default
    let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)

    do {
        try fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)
    } catch {
        printStderr("Failed to create output directory '\(outDir)': \(error.localizedDescription)")
        return 1
    }

    if dumps.isEmpty {
        print("No matching HID interfaces found to dump.")
        return 0
    }

    var usedNames: [String: Int] = [:]
    var writtenCount = 0

    for dump in dumps {
        let info = HIDInterfaceInfo(
            vendorID: dump.vendorID,
            productID: dump.productID,
            manufacturer: dump.manufacturer,
            product: dump.product,
            transport: dump.transport,
            locationID: dump.locationID,
            primaryUsagePage: dump.primaryUsagePage,
            primaryUsage: dump.primaryUsage,
            deviceUsagePairs: dump.deviceUsagePairs,
            maxInputReportSize: dump.maxInputReportSize,
            maxOutputReportSize: dump.maxOutputReportSize,
            maxFeatureReportSize: dump.maxFeatureReportSize,
            serialNumber: dump.serialNumber
        )
        let baseName = DescriptorFormatting.filename(for: info)
        let count = (usedNames[baseName] ?? 0) + 1
        usedNames[baseName] = count
        let finalName: String
        if count == 1 {
            finalName = baseName
        } else {
            let stem = String(baseName.dropLast(".json".count))
            finalName = "\(stem)_\(count).json"
        }

        let fileURL = dirURL.appendingPathComponent(finalName)
        do {
            let json = try encodeJSON(dump)
            try (json + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            writtenCount += 1
            if verbose {
                printStderr("[verbose] Wrote \(fileURL.path) (\(dump.reportDescriptorLength) descriptor bytes)")
            }
        } catch {
            printStderr("Failed to write '\(fileURL.path)': \(error.localizedDescription)")
            return 1
        }
    }

    print("Wrote \(writtenCount) descriptor JSON file(s) to \(dirURL.path)")
    return 0
}

private func runProbeLogitech(json: Bool, timeoutMs: Int, verbose: Bool) -> Int32 {
    let accessInfo = HIDDeviceEnumerator.checkListenEventAccess()
    let candidates = HIDDeviceEnumerator.findLogitechVendorInterfaces()

    guard let target = candidates.first else {
        let report = LogitechProbeReport(
            interfaceFound: false,
            interface: nil,
            openReturnCode: nil,
            openReturnName: nil,
            listenEventAccess: accessInfo,
            devices: [],
            onlineSummaries: [],
            exitCode: 2
        )
        outputProbeReport(report, json: json)
        return 2
    }

    if verbose && candidates.count > 1 {
        printStderr("[verbose] Found \(candidates.count) Logitech 0xFF00 interfaces; probing the first one.")
    }

    let transport = IOKitHIDReportTransport(device: target)
    defer { transport.close() }

    let openRC = transport.openResult
    let openName = IOReturnNames.name(for: openRC)

    guard openRC == kIOReturnSuccess else {
        let report = LogitechProbeReport(
            interfaceFound: true,
            interface: target.info,
            openReturnCode: openRC,
            openReturnName: openName,
            listenEventAccess: accessInfo,
            devices: [],
            onlineSummaries: [],
            exitCode: 1
        )
        outputProbeReport(report, json: json)
        return 1
    }

    let verboseLogger: ((String) -> Void)? = verbose ? { msg in
        printStderr("[verbose] \(msg)")
    } : nil

    let results = LogitechProber.probe(
        transport: transport,
        timeoutMs: timeoutMs,
        verboseLog: verboseLogger
    )
    let summaries = results.compactMap(\.summary)
    let hasFeatureTable = results.contains { $0.status == .hidpp20 && !$0.features.isEmpty }
    let exitCode: Int32 = hasFeatureTable ? 0 : 3

    let report = LogitechProbeReport(
        interfaceFound: true,
        interface: target.info,
        openReturnCode: openRC,
        openReturnName: openName,
        listenEventAccess: accessInfo,
        devices: results,
        onlineSummaries: summaries,
        exitCode: exitCode
    )
    outputProbeReport(report, json: json)
    return exitCode
}

private func outputProbeReport(_ report: LogitechProbeReport, json: Bool) {
    if json {
        do {
            print(try encodeJSON(report))
        } catch {
            printStderr("JSON encoding failed: \(error.localizedDescription)")
        }
        return
    }

    print("=== Logitech HID++ Probe (Read-Only) ===")
    print("ListenEvent Access (IOHIDCheckAccess): \(report.listenEventAccess.status) [raw=\(report.listenEventAccess.rawValue)]")

    guard report.interfaceFound, let iface = report.interface else {
        print("Logitech 0xFF00 Interface: NOT FOUND")
        return
    }

    print("Interface: \(iface.manufacturer ?? "Logitech") \(iface.product ?? "") "
        + "VID=\(iface.vendorIDHex) PID=\(iface.productIDHex) "
        + "LocationID=\(iface.locationIDHex ?? "N/A") "
        + "PrimaryUsagePage=\(iface.primaryUsagePageHex ?? "N/A") "
        + "PrimaryUsage=\(iface.primaryUsageHex ?? "N/A")")
    print("IOHIDDeviceOpen (kIOHIDOptionsTypeNone): \(report.openReturnHex ?? "N/A") (\(report.openReturnName ?? "N/A"))")

    if let rc = report.openReturnCode, rc != kIOReturnSuccess {
        print("Failed to open Logitech 0xFF00 interface.")
        return
    }

    print("")
    print("--- Probed Device Indices ---")
    for dev in report.devices {
        switch dev.status {
        case .hidpp20:
            let pingStatus = (dev.pingByteMatched == true) ? "ping ok" : "ping mismatch"
            print("devIdx \(dev.devIdxHex): HID++ \(dev.protocolVersion ?? "?") (\(pingStatus))")
            print("  Name: \(dev.deviceName ?? "(unavailable)")  Type: \(dev.deviceType ?? "(unavailable)")")
            if let tableErr = dev.featureTableError {
                print("  Features: <读取失败: \(tableErr)>")
            } else {
                let totalLabel = dev.expectedFeatureCount.map(String.init) ?? "?"
                print("  Features (已读 \(dev.features.count) / 共 \(totalLabel) 项):")
                enum FeatureRow {
                    case ok(HIDPPFeatureEntry)
                    case failed(HIDPPFeatureReadFailure)
                    var index: UInt8 {
                        switch self {
                        case let .ok(e): return e.index
                        case let .failed(f): return f.index
                        }
                    }
                }
                let rows = (dev.features.map { FeatureRow.ok($0) } + dev.featureFailures.map { FeatureRow.failed($0) })
                    .sorted { $0.index < $1.index }
                for row in rows {
                    switch row {
                    case let .ok(feat):
                        let flagsDesc = feat.typeFlagNames.isEmpty ? "none" : feat.typeFlagNames.joined(separator: "|")
                        let verDesc = feat.version.map { "v\($0)" } ?? "v?"
                        print("    [\(feat.indexHex)] \(feat.featureIDHex)  \(feat.name)  \(verDesc)  flags=\(feat.typeFlagsHex) (\(flagsDesc))")
                    case let .failed(fail):
                        print("    [\(fail.indexHex)] <读取失败: \(fail.error)>")
                    }
                }
            }
        case .hidpp10OrOffline:
            if let codeHex = dev.errorCodeHex, let errName = dev.errorName {
                print("devIdx \(dev.devIdxHex): HID++ 1.0 / Offline (\(codeHex) \(errName))")
            } else {
                print("devIdx \(dev.devIdxHex): HID++ 1.0 (\(dev.protocolVersion ?? "?"))")
            }
        case .hidpp20Error:
            print("devIdx \(dev.devIdxHex): HID++ 2.0 Error (\(dev.errorCodeHex ?? "?") \(dev.errorName ?? ""))")
        case .noResponse:
            print("devIdx \(dev.devIdxHex): \(dev.message ?? "无响应 (timeout)")")
        case .transportError:
            print("devIdx \(dev.devIdxHex): Transport Error (\(dev.message ?? "unknown"))")
        }
    }

    print("")
    print("--- Online Device Summary ---")
    if report.onlineSummaries.isEmpty {
        print("No online HID++ 2.0 devices responded with a feature table.")
    } else {
        for sum in report.onlineSummaries {
            let bat = sum.batteryFeatures.isEmpty ? "None" : sum.batteryFeatures.joined(separator: ", ")
            let dpi = sum.dpiFeatures.isEmpty ? "None" : sum.dpiFeatures.joined(separator: ", ")
            let onboard = sum.supportsOnboardProfiles ? "Yes (0x8100 ONBOARD_PROFILES)" : "No"
            print("devIdx \(sum.devIdxHex) [\(sum.deviceName ?? "Unknown") / \(sum.deviceType ?? "Unknown")]:")
            if let tableErr = sum.featureTableError {
                print("  功能表完整性     : 读取失败 (\(tableErr))")
            } else if let total = sum.featureCountTotal {
                print("  功能表完整性     : 已读 \(sum.featureCountRead) / 共 \(total) 项")
            } else {
                print("  功能表完整性     : 已读 \(sum.featureCountRead) 项")
            }
            print("  Battery Feature : \(bat)")
            print("  DPI Feature     : \(dpi)")
            print("  Onboard Profiles: \(onboard)")
        }
    }
}

// MARK: - Devices, battery, DPI

private func discoverLogitechDevices(
    verbose: Bool
) throws -> (report: LogitechDiscoveryReport, opened: [OpenedLogitechInterface]) {
    let verboseLogger: ((String) -> Void)? = verbose ? { message in
        printStderr("[verbose] \(message)")
    } : nil
    do {
        let opened = try LogitechReceiverOpening.openAll(verboseLog: verboseLogger)
        let report = LogitechReceiverOpening.discover(opened: opened, verboseLog: verboseLogger)
        return (report, opened)
    } catch let error as LogitechOpenFailure {
        switch error {
        case .noInterface:
            throw CLICommandError.deviceNotFound("No Logitech 0xFF00 interface found.")
        case let .openFailed(message):
            throw CLICommandError.openFailed(message)
        }
    }
}

private func close(_ opened: [OpenedLogitechInterface]) {
    LogitechReceiverOpening.close(opened)
}

private func selectDevice(
    _ report: LogitechDiscoveryReport,
    deviceID: String?
) throws -> DiscoveredLogitechDevice {
    let index = try DeviceSelector.select(
        ids: report.devices.map(\.device.id),
        requestedID: deviceID,
        sawTimeout: report.sawTimeout,
        failureMessage: report.failures.isEmpty ? nil : report.failures.joined(separator: "; ")
    )
    return report.devices[index]
}

private func runDevices(json: Bool, verbose: Bool) -> Int32 {
    if HIDDeviceEnumerator.findRazerCommandInterfaces().isEmpty {
        return runLogitechDevices(json: json, verbose: verbose)
    }
    return runMixedDevices(json: json, verbose: verbose)
}

private func runLogitechDevices(json: Bool, verbose: Bool) -> Int32 {
    do {
        let (report, opened) = try discoverLogitechDevices(verbose: verbose)
        defer { close(opened) }
        if report.devices.isEmpty {
            if report.sawTimeout {
                printStderr("No device responded. The mouse may be asleep; move it and retry.")
                return 3
            }
            if !report.failures.isEmpty {
                printStderr(report.failures.joined(separator: "; "))
                return 1
            }
            print("No online Logitech HID++ device found.")
            return 2
        }
        let devices = report.devices.map(\.device)
        if json {
            print(try encodeJSON(devices))
        } else {
            print("Logitech HID++ devices (\(devices.count)):")
            for (index, device) in devices.enumerated() {
                print("[\(index + 1)] \(device.id)")
                print("    vendor=\(device.vendor.rawValue)  model=\(device.modelName ?? "(unknown)")  "
                    + "connection=\(device.connection.rawValue)  online=\(device.online)")
            }
        }
        return 0
    } catch {
        printStderr("Error: \(error.localizedDescription)")
        return CLIExitCode.code(for: error)
    }
}

private func runBattery(deviceID: String?, json: Bool, verbose: Bool) -> Int32 {
    runSelecting(deviceID: deviceID, verbose: verbose) { endpoint in
        switch endpoint {
        case let .logitech(found):
            let driver = LogitechMouseDriver(client: found.client, devIdx: found.devIdx, device: found.device)
            let battery = try driver.readBattery()
            try printBattery(device: found.device, battery: battery, json: json)
        case let .razer(live):
            let driver = try makeRazerDriver(live, verbose: verbose)
            let battery = try driver.readBattery()
            try printBattery(
                device: RazerIdentity.mouseDevice(info: live.info, online: true),
                battery: battery,
                json: json
            )
        }
        return 0
    }
}

private func runDPIGet(deviceID: String?, json: Bool, verbose: Bool) -> Int32 {
    runSelecting(deviceID: deviceID, verbose: verbose) { endpoint in
        switch endpoint {
        case let .logitech(found):
            let driver = LogitechMouseDriver(client: found.client, devIdx: found.devIdx, device: found.device)
            let dpi = try driver.readDPI()
            if json {
                print(try encodeJSON(DPIReport(device: found.device, dpi: dpi)))
            } else {
                printDPI(device: found.device, dpi: dpi)
            }
        case let .razer(live):
            let driver = try makeRazerDriver(live, verbose: verbose)
            let device = RazerIdentity.mouseDevice(info: live.info, online: true)
            let dpi = try driver.readDPI()
            let stages = driver.readDPIStages()
            if json {
                print(try encodeJSON(RazerDPIReport(device: device, dpi: dpi, stages: stages)))
            } else {
                printDPI(device: device, dpi: dpi)
                printStages(stages)
            }
        }
        return 0
    }
}

private func runOnboard(deviceID: String?, dumpDir: String?, json: Bool, verbose: Bool) -> Int32 {
    runOnDevice(deviceID: deviceID, verbose: verbose) { found in
        let driver = LogitechMouseDriver(client: found.client, devIdx: found.devIdx, device: found.device)
        let onboard = try driver.readOnboard()
        if let dumpDir {
            try OnboardDumpWriter.write(sectors: onboard.sectors, to: dumpDir)
        }
        if json {
            print(try encodeJSON(OnboardReport(device: found.device, onboard: onboard, dumpDir: dumpDir)))
        } else {
            printOnboard(device: found.device, onboard: onboard, dumpDir: dumpDir)
        }
        return 0
    }
}

private func runDPISet(value: Int, deviceID: String?, dryRun: Bool, json: Bool, verbose: Bool) -> Int32 {
    runSelecting(deviceID: deviceID, verbose: verbose) { endpoint in
        let device: MouseDevice
        let result: DPISetResult
        switch endpoint {
        case let .logitech(found):
            let driver = LogitechMouseDriver(client: found.client, devIdx: found.devIdx, device: found.device)
            result = try dryRun ? driver.previewSetDPI(value) : driver.setDPI(value)
            device = found.device
        case let .razer(live):
            let driver = try makeRazerDriver(live, verbose: verbose)
            result = try dryRun ? driver.previewSetDPI(value, permit: true) : driver.setDPI(value, permit: true)
            device = RazerIdentity.mouseDevice(info: live.info, online: true)
        }
        if json {
            print(try encodeJSON(DPISetReport(device: device, result: result)))
        } else {
            let readback = result.readbackX.map(String.init) ?? "(not sent)"
            print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
            print("DPI \(result.previousX) → \(result.requested) → \(readback)")
            if let previousY = result.previousY {
                let readbackY = result.readbackY.map(String.init) ?? "(not sent)"
                print("DPI Y \(previousY) → \(result.requested) → \(readbackY)")
            }
            if result.dryRun {
                print("Request (not transmitted): \(result.requestHex)")
            }
        }
        let code = CLIExitCode.code(for: result, vendor: device.vendor)
        if code == CLIExitCode.readbackMismatch {
            printStderr(
                "读回的 DPI 是 \(result.readbackX.map(String.init) ?? "?") x "
                    + "\(result.readbackY.map(String.init) ?? "?")，请求的是 \(result.requested)"
            )
        }
        return code
    }
}

private func runDPIIndexGet(deviceID: String?, json: Bool, verbose: Bool) -> Int32 {
    runSelecting(deviceID: deviceID, verbose: verbose) { endpoint in
        switch endpoint {
        case let .logitech(found):
            try VendorCommandPolicy.assertSupportsDPIIndex(vendor: found.device.vendor)
            let driver = LogitechMouseDriver(client: found.client, devIdx: found.devIdx, device: found.device)
            let state = try driver.readDPIIndex()
            if json {
                print(try encodeJSON(DPIIndexReport(device: found.device, state: state)))
            } else {
                printDPIIndex(device: found.device, state: state)
            }
        case .razer:
            try VendorCommandPolicy.assertSupportsDPIIndex(vendor: .razer)
        }
        return 0
    }
}

private func runDPIIndexSet(index: Int, deviceID: String?, dryRun: Bool, json: Bool, verbose: Bool) -> Int32 {
    runSelecting(deviceID: deviceID, verbose: verbose) { endpoint in
        let found: DiscoveredLogitechDevice
        switch endpoint {
        case let .logitech(device):
            try VendorCommandPolicy.assertSupportsDPIIndex(vendor: device.device.vendor)
            found = device
        case .razer:
            try VendorCommandPolicy.assertSupportsDPIIndex(vendor: .razer)
            return 0
        }
        let driver = LogitechMouseDriver(client: found.client, devIdx: found.devIdx, device: found.device)
        let result = try dryRun ? driver.previewSetDPIIndex(index) : driver.setDPIIndex(index)
        if json {
            print(try encodeJSON(DPIIndexSetReport(device: found.device, result: result)))
        } else {
            printDPIIndexSet(device: found.device, result: result)
        }
        let code = CLIExitCode.code(for: result)
        if code == CLIExitCode.readbackMismatch {
            printStderr("读回的档位序号是 \(result.readbackIndex.map(String.init) ?? "?")，请求的是 \(result.requested)")
        }
        return code
    }
}

private func runOnDevice(
    deviceID: String?,
    verbose: Bool,
    body: (DiscoveredLogitechDevice) throws -> Int32
) -> Int32 {
    do {
        let (report, opened) = try discoverLogitechDevices(verbose: verbose)
        defer { close(opened) }
        let found = try selectDevice(report, deviceID: deviceID)
        return try body(found)
    } catch {
        if let hidpp = error as? HIDPPError, case .deviceRejectedWrite = hidpp {
            printStderr(hidpp.localizedDescription)
            return CLIExitCode.deviceRejected
        }
        printStderr("Error: \(error.localizedDescription)")
        return CLIExitCode.code(for: error)
    }
}

private struct BatteryReport: Codable {
    let device: MouseDevice
    let battery: BatteryState
}

private struct DPIReport: Codable {
    let device: MouseDevice
    let dpi: DPIState
}

private struct RazerDPIReport: Codable {
    let device: MouseDevice
    let dpi: DPIState
    let stages: DPIStageList?
}

private struct DPISetReport: Codable {
    let device: MouseDevice
    let result: DPISetResult
}

private struct DPIIndexReport: Codable {
    let device: MouseDevice
    let state: DPIIndexState
}

private struct DPIIndexSetReport: Codable {
    let device: MouseDevice
    let result: DPIIndexSetResult
}

private struct OnboardReport: Codable {
    let device: MouseDevice
    let onboard: OnboardConfiguration
    let dumpDir: String?
}

private func formatUTC(_ date: Date) -> String {
    var time = time_t(date.timeIntervalSince1970)
    var parts = tm()
    gmtime_r(&time, &parts)
    return String(
        format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
        parts.tm_year + 1900,
        parts.tm_mon + 1,
        parts.tm_mday,
        parts.tm_hour,
        parts.tm_min,
        parts.tm_sec
    )
}

private func printDPIIndex(device: MouseDevice, state: DPIIndexState) {
    print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
    print("Mode: \(state.mode.rawValue) (\(HexFormat.hex8(state.modeRaw)))")
    print("DPI index: \(state.index)")
    print("DPI: \(state.dpi)")
    if state.dpiY != state.dpi {
        print("DPI Y: \(state.dpiY)")
    }
}

private func printDPIIndexSet(device: MouseDevice, result: DPIIndexSetResult) {
    print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
    print("Mode: \(result.mode.rawValue) (\(HexFormat.hex8(result.modeRaw)))")
    if result.unchanged {
        print("已经是第 \(result.previousIndex) 档")
        print("DPI index: \(result.previousIndex)")
        print("DPI: \(result.previousDPI)")
        return
    }
    let afterIndex = result.readbackIndex.map(String.init) ?? "(not sent)"
    let afterDPI = result.readbackDPI.map(String.init) ?? "(not sent)"
    print("DPI index \(result.previousIndex) → \(result.requested) → \(afterIndex)")
    print("DPI \(result.previousDPI) → \(afterDPI)")
    if result.previousDPIY != result.previousDPI || (result.readbackDPIY != nil && result.readbackDPIY != result.readbackDPI) {
        let afterY = result.readbackDPIY.map(String.init) ?? "(not sent)"
        print("DPI Y \(result.previousDPIY) → \(afterY)")
    }
    if result.dryRun {
        print("Request (not transmitted): \(result.requestHex)")
    }
}

private func printDPI(device: MouseDevice, dpi: DPIState) {
    print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
    print("DPI X: \(dpi.currentX) (default \(dpi.defaultX))")
    if let currentY = dpi.currentY, let defaultY = dpi.defaultY {
        print("DPI Y: \(currentY) (default \(defaultY))")
    }
    print("Ranges X: \(formatRanges(dpi.rangesX))")
    if dpi.supportsYAxis {
        print("Ranges Y: \(formatRanges(dpi.rangesY))")
    }
    if let lod = dpi.lod {
        print("LOD: \(lod)")
    }
    if let mode = dpi.onboardMode {
        let raw = dpi.onboardModeRaw.map { HexFormat.hex8($0) } ?? "?"
        print("Onboard mode: \(mode.rawValue) (\(raw))")
    } else {
        print("Onboard mode: (not reported)")
    }
}

private func printOnboard(device: MouseDevice, onboard: OnboardConfiguration, dumpDir: String?) {
    let info = onboard.info
    print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
    print("Memory model: \(HexFormat.hex8(info.memoryModelID))")
    print("Profile format: \(HexFormat.hex8(info.profileFormatID)) (\(OnboardMemory.profileFormatName(info.profileFormatID)))")
    print("Macro format: \(HexFormat.hex8(info.macroFormatID))")
    print("Profile count: \(info.profileCount)")
    print("ROM profile count: \(info.romProfileCount)")
    print("Button count: \(info.buttonCount)")
    print("Sector count: \(info.sectorCount)")
    print("Sector size: \(info.sectorSize)")
    print("Mechanical layout: \(HexFormat.hex8(info.mechanicalLayout))")
    print("G-shift: \(info.hasGShift ? "yes" : "no")")
    print("DPI-shift: \(info.hasDPIShift ? "yes" : "no")")
    print("Various info: \(HexFormat.hex8(info.variousInfo))")
    print("Corded: \(info.corded ? "yes" : "no")  Wireless: \(info.wireless ? "yes" : "no")")
    print("Onboard mode: \(onboard.mode.rawValue) (\(HexFormat.hex8(onboard.modeRaw)))")
    let index = onboard.profileIndex
    print("Current profile raw: \(HexFormat.hex8(index.rawUnknown)) \(HexFormat.hex8(index.rawIndex)) (sector \(HexFormat.hex16(index.sector)))")
    if let matched = index.matchedEntry,
       let entry = onboard.directory.first(where: { $0.index == matched }) {
        print("Current profile: directory entry \(matched) sector \(HexFormat.hex16(entry.sector))")
    } else {
        print("Current profile: sector \(HexFormat.hex16(index.sector)) does not match a directory entry")
    }
    print("Current DPI index: \(onboard.currentDPIIndex)")
    if onboard.directory.isEmpty {
        print("Directory: (none)")
    } else {
        let directorySector = onboard.sectors.first { $0.sector == OnboardMemory.userDirectorySector }
        let trust: String
        if onboard.directoryTrusted {
            trust = "trusted"
        } else if onboard.directoryFollowed {
            trust = "readable prefix, CRC not checked"
        } else if let directorySector, !directorySector.conflictOffsets.isEmpty {
            trust = "byte conflicts, CRC not trusted"
        } else {
            trust = "CRC mismatch, not followed"
        }
        print("Directory (\(trust)):")
        for entry in onboard.directory {
            let enabled = entry.enabled ? "enabled" : "disabled"
            print("  [\(entry.index)] sector \(HexFormat.hex16(entry.sector)) \(enabled) (byte \(HexFormat.hex8(entry.enabledByte)))")
        }
    }
    if onboard.profiles.isEmpty {
        print("Profile DPI: (none decoded)")
    }
    for profile in onboard.profiles {
        let sector = onboard.sectors.first { $0.sector == profile.sector }
        let crc = sector.map { crcText(for: $0) } ?? crcText(profile.crcMatches)
        print("Profile \(profile.directoryIndex) sector \(HexFormat.hex16(profile.sector)) CRC \(crc)")
        let slots = profile.slots.enumerated().map { "\($0.offset):\($0.element)" }.joined(separator: ", ")
        print("  DPI slots: \(slots)")
        print("  Default slot: \(slotText(profile.defaultSlot, slots: profile.slots))")
        print("  Shift slot: \(slotText(profile.shiftSlot, slots: profile.slots))")
        if index.matchedEntry == profile.directoryIndex {
            print("  Current slot: \(slotText(Int(onboard.currentDPIIndex), slots: profile.slots))")
        }
    }
    for sector in onboard.sectors where onboard.profiles.contains(where: { $0.sector == sector.sector }) == false {
        print("Sector \(HexFormat.hex16(sector.sector)): \(sector.data.count)/\(sector.sectorSize) bytes, CRC \(crcText(for: sector))")
        if !sector.data.isEmpty {
            print("  Prefix: \(HexFormat.spacedHex(Array(sector.data.prefix(16))))")
        }
    }
    for value in [800, 1600] {
        let hits = onboard.dpiHits.filter { $0.dpi == value }
        if !onboard.info.profileFormatSupported {
            print("DPI \(value): not decoded (profile format \(HexFormat.hex8(onboard.info.profileFormatID)))")
        } else if !onboard.directoryFollowed {
            print("DPI \(value): directory was not followed")
        } else if hits.isEmpty {
            print("DPI \(value): not in the profile sectors that were read")
        } else {
            let text = hits.map { hit in
                "profile \(hit.directoryIndex) sector \(HexFormat.hex16(hit.sector)) slot \(hit.slot) [\(hit.roles.joined(separator: ", "))]"
            }.joined(separator: "; ")
            print("DPI \(value): \(text)")
        }
        let patterns = onboard.byteHits.filter { $0.dpi == value }
        if patterns.isEmpty {
            print("DPI \(value) bytes: not found in the sectors that were read")
        } else {
            let text = patterns.map { hit in
                let order = hit.littleEndian ? "little-endian" : "big-endian"
                return "sector \(HexFormat.hex16(hit.sector)) offset \(hit.offset) \(order)"
            }.joined(separator: "; ")
            print("DPI \(value) bytes: \(text)")
        }
    }
    print("Memory reads: \(onboard.readsCompleted)/\(OnboardMemory.maxReads)")
    if let stop = onboard.readStop {
        print("Stopped before sector \(HexFormat.hex16(stop.sector)) offset \(stop.offset) (completed \(stop.completedReads) reads)")
    }
    if let note = onboard.note {
        print("Note: \(note)")
    }
    if let dumpDir {
        print("Dump: \(dumpDir)")
    }
}

private func slotText(_ slot: Int, slots: [Int]) -> String {
    if let dpi = slots.indices.contains(slot) ? slots[slot] : nil {
        return "\(slot) (\(dpi))"
    }
    return "\(slot) (outside the 5 decoded slots)"
}

private func crcText(_ matches: Bool?) -> String {
    switch matches {
    case true: return "ok"
    case false: return "mismatch"
    case nil: return "not checked"
    }
}

private func crcText(for sector: OnboardSectorRecord) -> String {
    if !sector.conflictOffsets.isEmpty {
        let offsets = sector.conflictOffsets.map(String.init).joined(separator: ", ")
        return "not trusted (conflicting bytes at \(offsets))"
    }
    return crcText(sector.crcMatches)
}

private func formatRanges(_ ranges: [DPIRangeSegment]) -> String {
    if ranges.isEmpty { return "(none)" }
    return ranges.map { segment in
        if segment.step == 0 || segment.start == segment.end {
            return String(segment.start)
        }
        return "\(segment.start)-\(segment.end) step \(segment.step)"
    }.joined(separator: ", ")
}

private enum LiveEndpoint {
    case logitech(DiscoveredLogitechDevice)
    case razer(RazerLiveDevice)
}

private func razerLogger(_ verbose: Bool) -> ((String) -> Void)? {
    guard verbose else { return nil }
    return { message in
        printStderr("[verbose] \(message)")
    }
}

private func makeRazerDriver(_ live: RazerLiveDevice, verbose: Bool) throws -> RazerMouseDriver {
    try live.makeDriver(verboseLog: razerLogger(verbose))
}

private func printBattery(device: MouseDevice, battery: BatteryState, json: Bool) throws {
    if json {
        print(try encodeJSON(BatteryReport(device: device, battery: battery)))
        return
    }
    print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
    if let percentage = battery.percentage {
        print("Battery: \(percentage)%")
    } else {
        print("Battery: (no percentage; level \(battery.level.rawValue))")
    }
    print("Level: \(battery.level.rawValue) (bits \(HexFormat.hex8(UInt8(battery.levelBits))))")
    print("Charging: \(battery.charging.rawValue)")
    print("External power: \(battery.externalPower ? "yes" : "no")")
    print("Read at: \(formatUTC(battery.readAt))")
    if device.vendor == .razer {
        print("Raw: \(battery.percentageRaw)/255")
    }
}

private func printStages(_ stages: DPIStageList?) {
    guard let stages, !stages.stages.isEmpty else {
        print("DPI stages: (not reported)")
        return
    }
    let text = stages.stages.map { stage in
        let value = stage.x == stage.y ? "\(stage.x)" : "\(stage.x)x\(stage.y)"
        if stage.index == stages.activeIndex {
            return "\(value) (current)"
        }
        return value
    }.joined(separator: ", ")
    print("DPI stages (read-only): \(text)")
}

private func runSelecting(
    deviceID: String?,
    verbose: Bool,
    body: (LiveEndpoint) throws -> Int32
) -> Int32 {
    if HIDDeviceEnumerator.findRazerCommandInterfaces().isEmpty {
        return runOnDevice(deviceID: deviceID, verbose: verbose) { found in
            try body(.logitech(found))
        }
    }
    do {
        let logger = razerLogger(verbose)
        var logitechOpened: [OpenedLogitechInterface] = []
        var logitechReport = LogitechDiscoveryReport(devices: [], sawTimeout: false)
        var failures: [String] = []
        do {
            let found = try discoverLogitechDevices(verbose: verbose)
            logitechReport = found.report
            logitechOpened = found.opened
            failures.append(contentsOf: found.report.failures)
        } catch let error as CLICommandError {
            switch error {
            case .deviceNotFound:
                break
            case let .openFailed(message):
                failures.append(message)
            case .noResponse, .ambiguousDevice:
                throw error
            }
        }
        defer { close(logitechOpened) }
        let razerReport = IOKitRazerSupply().openReport(verboseLog: logger)
        defer {
            for device in razerReport.devices {
                device.close()
            }
        }
        for failure in razerReport.failures {
            failures.append(failure.message)
        }

        var endpoints: [LiveEndpoint] = logitechReport.devices.map { .logitech($0) }
        var razerTimeout = false
        var timedOutIDs: Set<String> = []
        for device in razerReport.devices {
            do {
                let driver = try makeRazerDriver(device, verbose: verbose)
                _ = try driver.readFirmware()
                endpoints.append(.razer(device))
            } catch let error as RazerError {
                if case .timeout = error {
                    razerTimeout = true
                    timedOutIDs.insert(device.id)
                } else {
                    failures.append(error.localizedDescription)
                }
            } catch {
                failures.append(error.localizedDescription)
            }
        }

        if let deviceID, let failure = razerReport.failures.first(where: { $0.deviceID == deviceID }) {
            throw CLICommandError.openFailed(failure.message)
        }

        let ids = endpoints.map { endpoint -> String in
            switch endpoint {
            case let .logitech(found):
                return found.device.id
            case let .razer(device):
                return device.id
            }
        }
        if ids.isEmpty {
            if logitechReport.sawTimeout || razerTimeout {
                throw CLICommandError.noResponse(
                    "No device responded. The mouse may be asleep; move it and retry."
                )
            }
            if !failures.isEmpty {
                throw CLICommandError.openFailed(failures.joined(separator: "; "))
            }
            throw CLICommandError.deviceNotFound("No online mouse found.")
        }
        let index = try DeviceSelector.select(
            ids: ids,
            requestedID: deviceID,
            sawTimeout: logitechReport.sawTimeout || razerTimeout,
            failureMessage: failures.isEmpty ? nil : failures.joined(separator: "; "),
            timedOutIDs: timedOutIDs
        )
        return try body(endpoints[index])
    } catch {
        if let hidpp = error as? HIDPPError, case .deviceRejectedWrite = hidpp {
            printStderr(hidpp.localizedDescription)
            return CLIExitCode.deviceRejected
        }
        printStderr("Error: \(error.localizedDescription)")
        return CLIExitCode.code(for: error)
    }
}

private func runMixedDevices(json: Bool, verbose: Bool) -> Int32 {
    let logger = razerLogger(verbose)
    var logitechOpened: [OpenedLogitechInterface] = []
    var logitechReport = LogitechDiscoveryReport(devices: [], sawTimeout: false)
    var failures: [String] = []
    do {
        let found = try discoverLogitechDevices(verbose: verbose)
        logitechReport = found.report
        logitechOpened = found.opened
        failures.append(contentsOf: found.report.failures)
    } catch let error as CLICommandError {
        switch error {
        case .deviceNotFound:
            break
        case let .openFailed(message):
            failures.append(message)
        case .noResponse, .ambiguousDevice:
            printStderr("Error: \(error.localizedDescription)")
            return CLIExitCode.code(for: error)
        }
    } catch {
        failures.append(error.localizedDescription)
    }
    defer { close(logitechOpened) }
    let razerReport = IOKitRazerSupply().openReport(verboseLog: logger)
    defer {
        for device in razerReport.devices {
            device.close()
        }
    }
    for failure in razerReport.failures {
        failures.append(failure.message)
    }

    var devices = logitechReport.devices.map(\.device)
    var razerTimeout = false
    for live in razerReport.devices {
        do {
            let driver = try makeRazerDriver(live, verbose: verbose)
            _ = try driver.readFirmware()
            devices.append(RazerIdentity.mouseDevice(info: live.info, online: true))
        } catch let error as RazerError {
            if case .timeout = error {
                razerTimeout = true
            } else {
                failures.append(error.localizedDescription)
            }
        } catch {
            failures.append(error.localizedDescription)
        }
    }
    if devices.isEmpty {
        if logitechReport.sawTimeout || razerTimeout {
            printStderr("No device responded. The mouse may be asleep; move it and retry.")
            return 3
        }
        if !failures.isEmpty {
            printStderr(failures.joined(separator: "; "))
            return 1
        }
        print("No online mouse found.")
        return 2
    }
    if json {
        do {
            print(try encodeJSON(devices))
        } catch {
            printStderr("JSON encoding failed: \(error.localizedDescription)")
            return 1
        }
        return 0
    }
    print("Devices (\(devices.count)):")
    for (index, device) in devices.enumerated() {
        print("[\(index + 1)] \(device.id)")
        print("    vendor=\(device.vendor.rawValue)  model=\(device.modelName ?? "(unknown)")  "
            + "connection=\(device.connection.rawValue)  online=\(device.online)")
    }
    return 0
}

private func printRazerProbeJSON(_ envelope: RazerProbeEnvelope) -> Int32? {
    do {
        print(try encodeJSON(envelope))
        return nil
    } catch {
        printStderr("JSON encoding failed: \(error.localizedDescription)")
        return 1
    }
}

private func runProbeRazer(json: Bool, verbose: Bool) -> Int32 {
    let logger = razerLogger(verbose)
    let others = HIDDeviceEnumerator.razerProductIDs()
        .filter { $0 != RazerDeviceProfile.viperV4ProWireless }
        .map { String(format: "0x%04X", $0) }
    let opened = IOKitRazerSupply().openReport(verboseLog: logger)
    defer {
        for device in opened.devices {
            device.close()
        }
    }
    if opened.devices.isEmpty {
        if !opened.failures.isEmpty {
            let message = opened.failures.map(\.message).joined(separator: "; ")
            let first = opened.failures[0]
            let envelope = RazerProbeEnvelope(
                devices: [],
                status: RazerProbeEnvelope.statusOpenFailed,
                message: message,
                openReturnName: first.name,
                openReturnCode: HexFormat.hex32(first.code),
                otherProductIDs: others
            )
            if json {
                if let code = printRazerProbeJSON(envelope) { return code }
            } else {
                if !others.isEmpty {
                    print("Other Razer PIDs (not opened): \(others.joined(separator: ", "))")
                }
                print(message)
            }
            return 1
        }
        let envelope = RazerProbeEnvelope(
            devices: [],
            status: RazerProbeEnvelope.statusNotFound,
            message: "Razer Viper V4 Pro command interface: NOT FOUND",
            otherProductIDs: others
        )
        if json {
            if let code = printRazerProbeJSON(envelope) { return code }
        } else {
            if !others.isEmpty {
                print("Other Razer PIDs (not opened): \(others.joined(separator: ", "))")
            }
            print("Razer Viper V4 Pro command interface: NOT FOUND")
        }
        return 2
    }
    var readings: [RazerProbeEnvelope.Reading] = []
    var timedOut = false
    var timeoutMessage = "Razer device did not respond. The mouse may be asleep."
    for live in opened.devices {
        do {
            let driver = try makeRazerDriver(live, verbose: verbose)
            let firmware = try driver.readFirmware()
            let battery = try driver.readBattery()
            let dpi = try driver.readDPI()
            let stages = driver.readDPIStages()
            readings.append(RazerProbeEnvelope.Reading(
                device: RazerIdentity.mouseDevice(info: live.info, online: true),
                firmware: firmware,
                battery: battery,
                dpi: dpi,
                stages: stages,
                otherProductIDs: others
            ))
        } catch let error as RazerError {
            if case .timeout = error {
                timedOut = true
                timeoutMessage = error.localizedDescription
                printStderr(error.localizedDescription)
            } else {
                printStderr("Error: \(error.localizedDescription)")
                return CLIExitCode.code(for: error)
            }
        } catch {
            printStderr("Error: \(error.localizedDescription)")
            return CLIExitCode.code(for: error)
        }
    }
    if readings.isEmpty {
        if timedOut {
            let envelope = RazerProbeEnvelope(
                devices: [],
                status: RazerProbeEnvelope.statusTimeout,
                message: timeoutMessage,
                otherProductIDs: others
            )
            if json, let code = printRazerProbeJSON(envelope) { return code }
            return 3
        }
        return 1
    }
    let envelope = RazerProbeEnvelope(
        devices: readings,
        status: RazerProbeEnvelope.statusOK,
        otherProductIDs: others
    )
    if json {
        if let code = printRazerProbeJSON(envelope) { return code }
        return 0
    }
    print("=== Razer Viper V4 Pro (Read-Only) ===")
    for report in readings {
        let device = report.device
        print("Device: \(device.id) (\(device.modelName ?? "unknown"))")
        print("PID: \(String(format: "0x%04X", RazerDeviceProfile.viperV4ProWireless))")
        print("Firmware: \(report.firmware)")
        if let percentage = report.battery.percentage {
            print("Battery: \(percentage)% (raw \(report.battery.percentageRaw)/255)")
        } else {
            print("Battery: (no percentage)")
        }
        print("Charging: \(report.battery.charging.rawValue)")
        let y = report.dpi.currentY.map(String.init) ?? "?"
        print("DPI: \(report.dpi.currentX) x \(y)")
        printStages(report.stages)
    }
    if !others.isEmpty {
        print("Other Razer PIDs (not opened): \(others.joined(separator: ", "))")
    }
    return 0
}

// MARK: - Entry Point

do {
    let command = try CLIParser.parse(CommandLine.arguments)
    let code: Int32
    switch command {
    case .help:
        print(CLIParser.helpText)
        code = 0
    case let .list(includeAll, json, verbose):
        code = runList(includeAll: includeAll, json: json, verbose: verbose)
    case let .dumpDescriptors(outDir, includeAll, verbose):
        code = runDumpDescriptors(outDir: outDir, includeAll: includeAll, verbose: verbose)
    case let .probeLogitech(json, timeoutMs, verbose):
        code = runProbeLogitech(json: json, timeoutMs: timeoutMs, verbose: verbose)
    case let .probeRazer(json, verbose):
        code = runProbeRazer(json: json, verbose: verbose)
    case let .devices(json, verbose):
        code = runDevices(json: json, verbose: verbose)
    case let .battery(deviceID, json, verbose):
        code = runBattery(deviceID: deviceID, json: json, verbose: verbose)
    case let .dpiGet(deviceID, json, verbose):
        code = runDPIGet(deviceID: deviceID, json: json, verbose: verbose)
    case let .dpiSet(value, deviceID, dryRun, json, verbose):
        code = runDPISet(value: value, deviceID: deviceID, dryRun: dryRun, json: json, verbose: verbose)
    case let .dpiIndexGet(deviceID, json, verbose):
        code = runDPIIndexGet(deviceID: deviceID, json: json, verbose: verbose)
    case let .dpiIndexSet(index, deviceID, dryRun, json, verbose):
        code = runDPIIndexSet(index: index, deviceID: deviceID, dryRun: dryRun, json: json, verbose: verbose)
    case let .onboard(deviceID, dumpDir, json, verbose):
        code = runOnboard(deviceID: deviceID, dumpDir: dumpDir, json: json, verbose: verbose)
    }
    exit(code)
} catch {
    printStderr("Error: \(error.localizedDescription)")
    printStderr("")
    printStderr(CLIParser.helpText)
    exit(CLIExitCode.code(for: error))
}
