import Foundation
import IOKit
import IOKit.hid

public protocol HIDPPReportTransport {
    func sendAndReceive(
        requestBytes: [UInt8],
        timeoutMs: Int,
        verboseLog: ((String) -> Void)?,
        matcher: ([UInt8]) -> HIDPPMatchedResponse?
    ) throws -> HIDPPMatchedResponse
}

public enum IOReturnNames {
    public static func name(for code: IOReturn) -> String {
        switch code {
        case kIOReturnSuccess: return "kIOReturnSuccess"
        case kIOReturnError: return "kIOReturnError"
        case kIOReturnNoMemory: return "kIOReturnNoMemory"
        case kIOReturnNoResources: return "kIOReturnNoResources"
        case kIOReturnIPCError: return "kIOReturnIPCError"
        case kIOReturnNoDevice: return "kIOReturnNoDevice"
        case kIOReturnNotPrivileged: return "kIOReturnNotPrivileged"
        case kIOReturnBadArgument: return "kIOReturnBadArgument"
        case kIOReturnLockedRead: return "kIOReturnLockedRead"
        case kIOReturnLockedWrite: return "kIOReturnLockedWrite"
        case kIOReturnExclusiveAccess: return "kIOReturnExclusiveAccess"
        case kIOReturnBadMessageID: return "kIOReturnBadMessageID"
        case kIOReturnUnsupported: return "kIOReturnUnsupported"
        case kIOReturnVMError: return "kIOReturnVMError"
        case kIOReturnInternalError: return "kIOReturnInternalError"
        case kIOReturnIOError: return "kIOReturnIOError"
        case kIOReturnCannotLock: return "kIOReturnCannotLock"
        case kIOReturnNotOpen: return "kIOReturnNotOpen"
        case kIOReturnNotReadable: return "kIOReturnNotReadable"
        case kIOReturnNotWritable: return "kIOReturnNotWritable"
        case kIOReturnNotAligned: return "kIOReturnNotAligned"
        case kIOReturnBadMedia: return "kIOReturnBadMedia"
        case kIOReturnStillOpen: return "kIOReturnStillOpen"
        case kIOReturnRLDError: return "kIOReturnRLDError"
        case kIOReturnDMAError: return "kIOReturnDMAError"
        case kIOReturnBusy: return "kIOReturnBusy"
        case kIOReturnTimeout: return "kIOReturnTimeout"
        case kIOReturnOffline: return "kIOReturnOffline"
        case kIOReturnNotReady: return "kIOReturnNotReady"
        case kIOReturnNotAttached: return "kIOReturnNotAttached"
        case kIOReturnNoChannels: return "kIOReturnNoChannels"
        case kIOReturnNoSpace: return "kIOReturnNoSpace"
        case kIOReturnPortExists: return "kIOReturnPortExists"
        case kIOReturnCannotWire: return "kIOReturnCannotWire"
        case kIOReturnNoInterrupt: return "kIOReturnNoInterrupt"
        case kIOReturnNoFrames: return "kIOReturnNoFrames"
        case kIOReturnMessageTooLarge: return "kIOReturnMessageTooLarge"
        case kIOReturnNotPermitted: return "kIOReturnNotPermitted"
        case kIOReturnNoPower: return "kIOReturnNoPower"
        case kIOReturnNoMedia: return "kIOReturnNoMedia"
        case kIOReturnUnformattedMedia: return "kIOReturnUnformattedMedia"
        case kIOReturnUnsupportedMode: return "kIOReturnUnsupportedMode"
        case kIOReturnUnderrun: return "kIOReturnUnderrun"
        case kIOReturnOverrun: return "kIOReturnOverrun"
        case kIOReturnDeviceError: return "kIOReturnDeviceError"
        case kIOReturnNoCompletion: return "kIOReturnNoCompletion"
        case kIOReturnAborted: return "kIOReturnAborted"
        case kIOReturnNoBandwidth: return "kIOReturnNoBandwidth"
        case kIOReturnNotResponding: return "kIOReturnNotResponding"
        case kIOReturnIsoTooOld: return "kIOReturnIsoTooOld"
        case kIOReturnIsoTooNew: return "kIOReturnIsoTooNew"
        case kIOReturnNotFound: return "kIOReturnNotFound"
        default: return HexFormat.hex32(code)
        }
    }
}

private final class InputReportCollector {
    var reports: [[UInt8]] = []
}

private let hidInputReportCallback: IOHIDReportCallback = { context, result, _, type, reportID, report, reportLength in
    guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput, reportLength > 0, let context else {
        return
    }
    let collector = Unmanaged<InputReportCollector>.fromOpaque(context).takeUnretainedValue()
    let buffer = UnsafeBufferPointer(start: report, count: reportLength)
    var bytes = Array(buffer)
    // Ensure reportID is preserved if IOKit delivered payload without leading reportID or with it.
    if !bytes.isEmpty && bytes[0] != UInt8(truncatingIfNeeded: reportID) && reportID != 0 {
        bytes.insert(UInt8(truncatingIfNeeded: reportID), at: 0)
    }
    collector.reports.append(bytes)
}

public final class IOKitHIDReportTransport: HIDPPReportTransport {
    private let enumeratedDevice: EnumeratedHIDDevice
    private let reportBuffer: UnsafeMutablePointer<UInt8>
    private let reportBufferSize: Int
    private let collector = InputReportCollector()
    private var isOpen = false
    private var scheduledRunLoop: CFRunLoop?

    public let openResult: IOReturn

    public init(device: EnumeratedHIDDevice) {
        self.enumeratedDevice = device
        let maxInput = device.info.maxInputReportSize ?? 64
        self.reportBufferSize = max(maxInput, 64)
        self.reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: self.reportBufferSize)
        self.reportBuffer.initialize(repeating: 0, count: self.reportBufferSize)

        let rc = IOHIDDeviceOpen(device.device, IOOptionBits(kIOHIDOptionsTypeNone))
        if rc == kIOReturnSuccess {
            guard let runLoop = CFRunLoopGetCurrent() ?? CFRunLoopGetMain() else {
                IOHIDDeviceClose(device.device, IOOptionBits(kIOHIDOptionsTypeNone))
                self.openResult = kIOReturnError
                return
            }
            self.openResult = rc
            self.isOpen = true
            IOHIDDeviceScheduleWithRunLoop(device.device, runLoop, CFRunLoopMode.defaultMode.rawValue)
            self.scheduledRunLoop = runLoop
            let context = Unmanaged.passUnretained(collector).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(
                device.device,
                reportBuffer,
                reportBufferSize,
                hidInputReportCallback,
                context
            )
        } else {
            self.openResult = rc
        }
    }

    deinit {
        close()
        reportBuffer.deinitialize(count: reportBufferSize)
        reportBuffer.deallocate()
    }

    public func close() {
        if let runLoop = scheduledRunLoop {
            IOHIDDeviceUnscheduleFromRunLoop(
                enumeratedDevice.device,
                runLoop,
                CFRunLoopMode.defaultMode.rawValue
            )
            scheduledRunLoop = nil
        }
        if isOpen {
            IOHIDDeviceClose(enumeratedDevice.device, IOOptionBits(kIOHIDOptionsTypeNone))
            isOpen = false
        }
    }

    public func sendAndReceive(
        requestBytes: [UInt8],
        timeoutMs: Int,
        verboseLog: ((String) -> Void)?,
        matcher: ([UInt8]) -> HIDPPMatchedResponse?
    ) throws -> HIDPPMatchedResponse {
        guard isOpen else {
            throw HIDPPError.transportFailure(
                "Device not open: \(HexFormat.hex32(openResult)) (\(IOReturnNames.name(for: openResult)))"
            )
        }
        guard !requestBytes.isEmpty else {
            throw HIDPPError.malformedPacket("Empty request")
        }

        // Flush any stale queued reports prior to sending.
        _ = CFRunLoopRunInMode(.defaultMode, 0, true)
        if !collector.reports.isEmpty {
            for stale in collector.reports {
                verboseLog?("RX (ignored stale): \(HexFormat.spacedHex(stale))")
            }
            collector.reports.removeAll()
        }

        verboseLog?("TX: \(HexFormat.spacedHex(requestBytes))")

        let reportID = CFIndex(requestBytes[0])
        let sendResult = requestBytes.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let baseAddress = ptr.baseAddress else {
                return kIOReturnBadArgument
            }
            return IOHIDDeviceSetReport(
                enumeratedDevice.device,
                kIOHIDReportTypeOutput,
                reportID,
                baseAddress,
                requestBytes.count
            )
        }

        guard sendResult == kIOReturnSuccess else {
            throw HIDPPError.transportFailure(
                "IOHIDDeviceSetReport failed: \(HexFormat.hex32(sendResult)) (\(IOReturnNames.name(for: sendResult)))"
            )
        }

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while true {
            if !collector.reports.isEmpty {
                let batch = collector.reports
                collector.reports.removeAll()
                for packet in batch {
                    if let matched = matcher(packet) {
                        verboseLog?("RX (matched): \(HexFormat.spacedHex(packet))")
                        return matched
                    } else {
                        verboseLog?("RX (ignored): \(HexFormat.spacedHex(packet))")
                    }
                }
            }

            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw HIDPPError.timeout
            }

            let runResult = CFRunLoopRunInMode(.defaultMode, remaining, true)
            if runResult == .finished || runResult == .stopped {
                // Check one more time in case callback ran right before exit.
                if !collector.reports.isEmpty {
                    continue
                }
                if Date().timeIntervalSince(deadline) >= 0 {
                    throw HIDPPError.timeout
                }
            }
        }
    }
}
