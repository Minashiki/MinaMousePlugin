import Foundation
import IOKit
import IOKit.hid
import MinaMouseCore

private func printStderr(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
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
    }
    exit(code)
} catch {
    printStderr("Error: \(error.localizedDescription)")
    printStderr("")
    printStderr(CLIParser.helpText)
    exit(64)
}
