import Foundation
import IOKit

public enum LogitechReceiverKey {
    public static func make(serialNumber: String?, locationID: UInt32?) -> String {
        if let serial = serialNumber, !serial.isEmpty {
            let safe = String(serial.map { character in
                character.isLetter || character.isNumber ? character : "-"
            })
            return "sn:\(safe)"
        }
        return String(format: "loc:%08x", locationID ?? 0)
    }

    public static func make(_ info: HIDInterfaceInfo) -> String {
        make(serialNumber: info.serialNumber, locationID: info.locationID)
    }
}

public enum LogitechOpenFailure: Error, Equatable, LocalizedError {
    case noInterface
    case openFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noInterface:
            return "No Logitech 0xFF00 interface found."
        case let .openFailed(message):
            return message
        }
    }
}

/// One opened Logitech `0xFF00` interface. Close it on the thread that opened it.
public final class OpenedLogitechInterface: @unchecked Sendable {
    public let info: HIDInterfaceInfo
    let transport: IOKitHIDReportTransport

    init(info: HIDInterfaceInfo, transport: IOKitHIDReportTransport) {
        self.info = info
        self.transport = transport
    }

    public func close() {
        transport.close()
    }
}

public enum LogitechReceiverOpening {
    /// Opens every Logitech `0xFF00` interface. The verbose log receives the same
    /// sentences the CLI used to print, without the `[verbose]` prefix.
    public static func openAll(verboseLog: ((String) -> Void)?) throws -> [OpenedLogitechInterface] {
        let candidates = HIDDeviceEnumerator.findLogitechVendorInterfaces()
        if candidates.isEmpty {
            throw LogitechOpenFailure.noInterface
        }
        var opened: [OpenedLogitechInterface] = []
        var failures: [String] = []
        for candidate in candidates {
            let transport = IOKitHIDReportTransport(device: candidate)
            if transport.openResult == kIOReturnSuccess {
                opened.append(OpenedLogitechInterface(info: candidate.info, transport: transport))
                let info = candidate.info
                verboseLog?(
                    "Opened \(info.product ?? "Logitech") "
                        + "\(info.vendorIDHex):\(info.productIDHex) "
                        + "usage \(info.primaryUsagePageHex ?? "?"):\(info.primaryUsageHex ?? "?") "
                        + "location \(info.locationIDHex ?? "N/A")"
                )
            } else {
                transport.close()
                let name = IOReturnNames.name(for: transport.openResult)
                failures.append("\(candidate.info.product ?? "interface") open failed: \(name)")
                verboseLog?("Failed to open an interface: \(name)")
            }
        }
        if opened.isEmpty {
            throw LogitechOpenFailure.openFailed(failures.joined(separator: "; "))
        }
        return opened
    }

    public static func discover(
        opened: [OpenedLogitechInterface],
        verboseLog: ((String) -> Void)?
    ) -> LogitechDiscoveryReport {
        let interfaces = opened.map { item in
            (
                info: item.info,
                client: HIDPPClient(transport: item.transport, verboseLog: verboseLog)
            )
        }
        return LogitechDeviceDiscovery.discover(interfaces: interfaces)
    }

    public static func close(_ opened: [OpenedLogitechInterface]) {
        for item in opened {
            item.close()
        }
    }
}

/// A receiver the long-lived session can probe. HID calls stay on the session thread.
public final class SessionReceiver: @unchecked Sendable {
    public let key: String
    public let info: HIDInterfaceInfo
    public let client: HIDPPClient
    private let closeBody: @Sendable () -> Void

    public init(
        info: HIDInterfaceInfo,
        transport: HIDPPReportTransport,
        verboseLog: ((String) -> Void)? = nil,
        close: @escaping @Sendable () -> Void = {}
    ) {
        self.info = info
        self.key = LogitechReceiverKey.make(info)
        self.client = HIDPPClient(transport: transport, verboseLog: verboseLog)
        self.closeBody = close
    }

    init(opened: OpenedLogitechInterface, verboseLog: ((String) -> Void)?) {
        self.info = opened.info
        self.key = LogitechReceiverKey.make(opened.info)
        self.client = HIDPPClient(transport: opened.transport, verboseLog: verboseLog)
        let openedRef = opened
        self.closeBody = { openedRef.close() }
    }

    public func close() {
        closeBody()
    }
}
