import Foundation
import IOKit
import IOKit.hid

/// One SetReport + one GetReport. Busy retries live in `RazerTransactor`, which
/// calls this again. Tests substitute a mock that implements the same method.
public protocol RazerReportTransport: Sendable {
    func exchange(request: [UInt8], verboseLog: ((String) -> Void)?) throws -> [UInt8]
    func close()
}

/// Feature-report transport for the Razer command interface (`0x000C:0x0001`).
///
/// This is the only file that uses `kIOHIDReportTypeFeature`. `IOHIDDeviceSetReport`
/// and `IOHIDDeviceGetReport` each have one call site here. The device is opened
/// with `kIOHIDOptionsTypeNone` (not seized). `IOHIDRequestAccess` is not called.
public final class IOKitRazerFeatureTransport: RazerReportTransport, @unchecked Sendable {
    private let enumeratedDevice: EnumeratedHIDDevice
    private let pause: @Sendable (Int) -> Void
    private var isOpen = false
    private var scheduledRunLoop: CFRunLoop?
    public let openResult: IOReturn

    /// The device opened by this transport. Removal matching compares it with
    /// `CFEqual` because a removal callback cannot read location or product id
    /// once the interface is open.
    var hidDevice: IOHIDDevice { enumeratedDevice.device }

    public init(
        device: EnumeratedHIDDevice,
        pause: @escaping @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) {
        self.enumeratedDevice = device
        self.pause = pause
        guard RazerDeviceProfile.matchesCommandInterface(device.info) else {
            self.openResult = kIOReturnBadArgument
            return
        }
        let result = IOHIDDeviceOpen(device.device, IOOptionBits(kIOHIDOptionsTypeNone))
        self.openResult = result
        guard result == kIOReturnSuccess else { return }
        self.isOpen = true
        if let runLoop = CFRunLoopGetCurrent() {
            IOHIDDeviceScheduleWithRunLoop(device.device, runLoop, CFRunLoopMode.defaultMode.rawValue)
            self.scheduledRunLoop = runLoop
        }
    }

    deinit {
        close()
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

    public func exchange(request: [UInt8], verboseLog: ((String) -> Void)?) throws -> [UInt8] {
        guard isOpen else {
            throw RazerError.transportFailure(
                "Device not open: \(HexFormat.hex32(openResult)) (\(IOReturnNames.name(for: openResult)))"
            )
        }
        guard request.count == RazerDeviceProfile.reportLength else {
            throw RazerError.badLength(request.count)
        }
        verboseLog?("TX: \(RazerHex.display(request))")

        let sendResult = request.withUnsafeBufferPointer { pointer -> IOReturn in
            guard let base = pointer.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(
                enumeratedDevice.device,
                kIOHIDReportTypeFeature,
                0,
                base,
                request.count
            )
        }
        guard sendResult == kIOReturnSuccess else {
            throw RazerError.transportFailure(
                "IOHIDDeviceSetReport failed: \(HexFormat.hex32(sendResult)) (\(IOReturnNames.name(for: sendResult)))"
            )
        }

        pause(50)

        var response = [UInt8](repeating: 0, count: RazerDeviceProfile.reportLength)
        var length = CFIndex(response.count)
        let getResult = response.withUnsafeMutableBufferPointer { pointer -> IOReturn in
            guard let base = pointer.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceGetReport(
                enumeratedDevice.device,
                kIOHIDReportTypeFeature,
                0,
                base,
                &length
            )
        }
        guard getResult == kIOReturnSuccess else {
            if getResult == kIOReturnTimeout || getResult == kIOReturnNotResponding {
                throw RazerError.timeout
            }
            throw RazerError.transportFailure(
                "IOHIDDeviceGetReport failed: \(HexFormat.hex32(getResult)) (\(IOReturnNames.name(for: getResult)))"
            )
        }
        guard length == RazerDeviceProfile.reportLength else {
            throw RazerError.badLength(Int(length))
        }
        verboseLog?("RX: \(RazerHex.display(response))")
        return response
    }
}
