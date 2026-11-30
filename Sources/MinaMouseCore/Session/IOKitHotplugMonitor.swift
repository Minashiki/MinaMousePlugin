import Foundation
import IOKit
import IOKit.hid

public protocol ReceiverSupplying: Sendable {
    func openReceivers(verboseLog: ((String) -> Void)?) throws -> [SessionReceiver]
}

public protocol HotplugListening: AnyObject, Sendable {
    func start(
        onInsert: @escaping @Sendable () -> Void,
        onRemove: @escaping @Sendable (String?) -> Void
    )
    func stop()
}

public struct IOKitReceiverSupply: ReceiverSupplying {
    public init() {}

    public func openReceivers(verboseLog: ((String) -> Void)?) throws -> [SessionReceiver] {
        do {
            let opened = try LogitechReceiverOpening.openAll(verboseLog: verboseLog)
            return opened.map { SessionReceiver(opened: $0, verboseLog: verboseLog) }
        } catch LogitechOpenFailure.noInterface {
            return []
        } catch LogitechOpenFailure.openFailed {
            return []
        }
    }
}

public final class IOKitLogitechHotplug: HotplugListening, @unchecked Sendable {
    private final class Context {
        var onInsert: @Sendable () -> Void = {}
        var onRemove: @Sendable (String?) -> Void = { _ in }
    }

    private let context = Context()
    private var manager: IOHIDManager?
    /// The run loop passed to `IOHIDManagerScheduleWithRunLoop`. `stop()` may
    /// run off that thread (including from `deinit`), so unschedule uses this
    /// reference instead of `CFRunLoopGetCurrent()`.
    private var scheduledRunLoop: CFRunLoop?
    private let lock = NSLock()

    public init() {}

    deinit {
        stop()
    }

    public func start(
        onInsert: @escaping @Sendable () -> Void,
        onRemove: @escaping @Sendable (String?) -> Void
    ) {
        context.onInsert = onInsert
        context.onRemove = onRemove
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey as String: 0x046D,
            kIOHIDPrimaryUsagePageKey as String: 0xFF00,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.matchCallback, pointer)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.removeCallback, pointer)
        guard let runLoop = CFRunLoopGetCurrent() else { return }
        IOHIDManagerScheduleWithRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        lock.lock()
        self.manager = manager
        self.scheduledRunLoop = runLoop
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let manager = self.manager
        let runLoop = self.scheduledRunLoop
        self.manager = nil
        self.scheduledRunLoop = nil
        lock.unlock()
        guard let manager else { return }
        if let runLoop {
            IOHIDManagerUnscheduleFromRunLoop(manager, runLoop, CFRunLoopMode.defaultMode.rawValue)
        }
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private static let matchCallback: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().onInsert()
    }

    private static let removeCallback: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        let key = LogitechReceiverKey.make(device: device)
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().onRemove(key)
    }
}

extension LogitechReceiverKey {
    static func make(device: IOHIDDevice) -> String {
        let serial = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String
        let location = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber
        return make(serialNumber: serial, locationID: location?.uint32Value)
    }
}
