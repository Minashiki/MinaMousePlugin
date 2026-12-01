import Foundation
import IOKit
import IOKit.hid

public protocol RazerDeviceSupplying: Sendable {
    func openDevices(verboseLog: ((String) -> Void)?) -> [RazerLiveDevice]
}

public struct RazerOpenFailure: Sendable, Equatable {
    public let code: Int32
    public let name: String
    public let deviceID: String

    public var message: String {
        "\(deviceID): Failed to open a Razer command interface: \(name) (\(HexFormat.hex32(code)))"
    }

    public init(code: IOReturn, name: String, deviceID: String) {
        self.code = code
        self.name = name
        self.deviceID = deviceID
    }
}

public struct RazerOpenReport: Sendable {
    public let devices: [RazerLiveDevice]
    public let failures: [RazerOpenFailure]

    public init(devices: [RazerLiveDevice], failures: [RazerOpenFailure]) {
        self.devices = devices
        self.failures = failures
    }
}

public final class RazerLiveDevice: @unchecked Sendable {
    public let info: HIDInterfaceInfo
    let transport: any RazerReportTransport

    public var id: String {
        RazerDeviceProfile.deviceID(locationID: info.locationID, productID: info.productID)
    }

    public init(info: HIDInterfaceInfo, transport: any RazerReportTransport) {
        self.info = info
        self.transport = transport
    }

    public func makeDriver(
        verboseLog: ((String) -> Void)? = nil,
        pause: @escaping @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) throws -> RazerMouseDriver {
        try RazerMouseDriver(
            transport: transport,
            productID: info.productID,
            verboseLog: verboseLog,
            pause: pause
        )
    }

    public func close() {
        transport.close()
    }
}

public enum RazerIdentity {
    public static func mouseDevice(info: HIDInterfaceInfo, online: Bool) -> MouseDevice {
        MouseDevice(
            id: RazerDeviceProfile.deviceID(locationID: info.locationID, productID: info.productID),
            vendor: .razer,
            modelName: info.product,
            connection: .receiver,
            online: online
        )
    }
}

public struct IOKitRazerSupply: RazerDeviceSupplying {
    public init() {}

    public func openReport(verboseLog: ((String) -> Void)?) -> RazerOpenReport {
        var opened: [RazerLiveDevice] = []
        var failures: [RazerOpenFailure] = []
        for candidate in HIDDeviceEnumerator.findRazerCommandInterfaces() {
            let transport = IOKitRazerFeatureTransport(device: candidate)
            let info = candidate.info
            if transport.openResult == kIOReturnSuccess {
                verboseLog?(
                    "Opened \(info.product ?? "Razer") "
                        + "\(info.vendorIDHex):\(info.productIDHex) "
                        + "usage \(info.primaryUsagePageHex ?? "?"):\(info.primaryUsageHex ?? "?") "
                        + "location \(info.locationIDHex ?? "N/A")"
                )
                opened.append(RazerLiveDevice(info: info, transport: transport))
            } else {
                let name = IOReturnNames.name(for: transport.openResult)
                let failure = RazerOpenFailure(
                    code: transport.openResult,
                    name: name,
                    deviceID: RazerDeviceProfile.deviceID(locationID: info.locationID, productID: info.productID)
                )
                verboseLog?(failure.message)
                failures.append(failure)
                transport.close()
            }
        }
        return RazerOpenReport(devices: opened, failures: failures)
    }

    public func openDevices(verboseLog: ((String) -> Void)?) -> [RazerLiveDevice] {
        openReport(verboseLog: verboseLog).devices
    }
}

enum RazerRemovalResolution: Equatable {
    /// Remove the device known by this id.
    case remove(String)
    /// The callback could not name an opened device. Re-enumerate.
    case refresh
}

enum RazerRemovalKey {
    /// Prefer the id recorded when the device was opened. A location or product
    /// id read in the removal callback is used only when both are present.
    /// Missing properties used to become `razer:loc:00000000:00e6`, which never
    /// matches the device the session opened.
    static func resolve(
        locationID: UInt32?,
        productID: UInt32?,
        matchedOpenedID: String?
    ) -> RazerRemovalResolution {
        if let matchedOpenedID {
            return .remove(matchedOpenedID)
        }
        guard let locationID, let productID else {
            return .refresh
        }
        return .remove(RazerDeviceProfile.deviceID(locationID: locationID, productID: productID))
    }
}

public final class IOKitRazerHotplug: HotplugListening, @unchecked Sendable {
    private final class Context {
        var onInsert: @Sendable () -> Void = {}
        var onRemove: @Sendable (String?) -> Void = { _ in }
        private let registryLock = NSLock()
        private var opened: [(device: IOHIDDevice, id: String)] = []

        func noteOpened(device: IOHIDDevice, id: String) {
            registryLock.lock()
            opened.removeAll { $0.id == id }
            opened.append((device, id))
            registryLock.unlock()
        }

        func noteClosed(id: String) {
            registryLock.lock()
            opened.removeAll { $0.id == id }
            registryLock.unlock()
        }

        func matchedID(for device: IOHIDDevice) -> String? {
            registryLock.lock()
            defer { registryLock.unlock() }
            return opened.first { CFEqual($0.device, device) }?.id
        }
    }

    private let context = Context()
    private var manager: IOHIDManager?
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
            kIOHIDVendorIDKey: RazerDeviceProfile.vendorID,
            kIOHIDProductIDKey: RazerDeviceProfile.viperV4ProWireless,
            kIOHIDPrimaryUsagePageKey: RazerDeviceProfile.commandUsagePage,
            kIOHIDPrimaryUsageKey: RazerDeviceProfile.commandUsage,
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

    func noteOpened(device: IOHIDDevice, id: String) {
        context.noteOpened(device: device, id: id)
    }

    func noteClosed(id: String) {
        context.noteClosed(id: id)
    }

    private static let matchCallback: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().onInsert()
    }

    private static let removeCallback: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        let box = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber
        let location = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber
        switch RazerRemovalKey.resolve(
            locationID: location?.uint32Value,
            productID: product?.uint32Value,
            matchedOpenedID: box.matchedID(for: device)
        ) {
        case let .remove(id):
            box.onRemove(id)
        case .refresh:
            box.onRemove(nil)
        }
    }
}

/// Owns the open Viper V4 Pro command interface. HID calls run on `HIDRunLoopThread`.
public final class RazerDeviceSession: MouseDeviceSession, @unchecked Sendable {
    private let supply: any RazerDeviceSupplying
    private let hotplug: any HotplugListening
    private let executor: HIDRunLoopThread
    private let log: ((String) -> Void)?
    private let cadence: SessionCadence
    private let now: @Sendable () -> Date
    private let pause: @Sendable (Int) -> Void

    private let updates: AsyncStream<SessionSnapshot>
    private let updateContinuation: AsyncStream<SessionSnapshot>.Continuation

    private var opened: [RazerLiveDevice] = []
    private var devices: [TrackedDevice] = []
    private var receiverPresent = false
    private var acceptHotplug = false
    private var refreshing = false
    private var refreshAgain = false
    private var loop: Task<Void, Never>?
    private var started = false
    private var didShutdown = false
    private let shutdownLock = NSLock()

    public init(
        supply: any RazerDeviceSupplying,
        hotplug: any HotplugListening,
        executor: HIDRunLoopThread = HIDRunLoopThread(),
        cadence: SessionCadence = SessionCadence(),
        log: ((String) -> Void)? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        pause: @escaping @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) {
        self.supply = supply
        self.hotplug = hotplug
        self.executor = executor
        self.cadence = cadence
        self.log = log
        self.now = now
        self.pause = pause
        let pair = AsyncStream<SessionSnapshot>.makeStream()
        self.updates = pair.stream
        self.updateContinuation = pair.continuation
    }

    deinit {
        loop?.cancel()
        executor.stop()
        updateContinuation.finish()
    }

    public var snapshots: AsyncStream<SessionSnapshot> { updates }

    public func start(polling: Bool = true) async {
        guard claimStart() else { return }
        do {
            try await executor.run { self.startOnThread() }
        } catch {
            return
        }
        guard polling else { return }
        let task = Task { [weak self] in
            while let self, !Task.isCancelled {
                let interval = await self.currentInterval()
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    break
                }
                if Task.isCancelled { break }
                await self.pollOnce()
            }
        }
        if !claimLoop(task) {
            task.cancel()
        }
    }

    private func claimStart() -> Bool {
        shutdownLock.lock()
        defer { shutdownLock.unlock() }
        if didShutdown || started { return false }
        started = true
        return true
    }

    private func claimLoop(_ task: Task<Void, Never>) -> Bool {
        shutdownLock.lock()
        defer { shutdownLock.unlock() }
        if didShutdown { return false }
        loop = task
        return true
    }

    public func shutdown() {
        shutdownLock.lock()
        if didShutdown {
            shutdownLock.unlock()
            return
        }
        didShutdown = true
        let task = loop
        loop = nil
        shutdownLock.unlock()
        task?.cancel()
        let hotplug = self.hotplug
        let receivers = self
        executor.enqueue {
            receivers.shutdownOnThreadKeeping(hotplug)
        }
        executor.stop()
        updateContinuation.finish()
    }

    public func refresh() async {
        do {
            try await executor.run { self.refreshOnThread(now: self.now()) }
        } catch {
            return
        }
    }

    public func pollOnce() async {
        do {
            try await executor.run { self.pollOnThread(now: self.now()) }
        } catch {
            return
        }
    }

    public func currentSnapshot() async -> SessionSnapshot {
        do {
            return try await executor.run { self.makeSnapshot() }
        } catch {
            return makeSnapshot()
        }
    }

    public func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult {
        throw RazerError.unsupportedOperation("档位切换")
    }

    public func setDPI(deviceID: String, value: Int) async throws -> DPISetResult {
        try await executor.runThrowing {
            try self.setDPIOnThread(deviceID: deviceID, value: value)
        }
    }

    private func currentInterval() async -> Duration {
        let snapshot = await currentSnapshot()
        if snapshot.devices.contains(where: { $0.link == .online }) {
            return cadence.onlineBatteryInterval
        }
        if snapshot.receiverPresent {
            return cadence.idleDiscoveryInterval
        }
        return cadence.onlineBatteryInterval
    }

    private func startOnThread() {
        hotplug.start(
            onInsert: { [weak self] in self?.enqueueHotplugRefresh() },
            onRemove: { [weak self] key in self?.enqueueHotplugRemoval(key) }
        )
        refreshOnThread(now: now())
        acceptHotplug = true
    }

    private func shutdownOnThreadKeeping(_ hotplug: any HotplugListening) {
        acceptHotplug = false
        hotplug.stop()
        closeOpened()
    }

    private func enqueueHotplugRefresh() {
        executor.enqueue { [weak self] in
            guard let self, self.acceptHotplug else { return }
            self.refreshOnThread(now: self.now())
        }
    }

    private func enqueueHotplugRemoval(_ key: String?) {
        executor.enqueue { [weak self] in
            guard let self, self.acceptHotplug else { return }
            self.removeOnThread(key: key)
        }
    }

    private func refreshOnThread(now: Date) {
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        performRefresh(now: now)
        refreshing = false
        if refreshAgain {
            refreshAgain = false
            refreshOnThread(now: self.now())
        }
    }

    private func performRefresh(now: Date) {
        let previous = devices
        closeOpened()
        let found = supply.openDevices(verboseLog: log)
        opened = found
        trackOpened(found)
        receiverPresent = !found.isEmpty
        if found.isEmpty {
            devices = previous.map { device in
                var copy = device
                copy.link = .offline
                return copy
            }
            publish()
            return
        }
        var next: [TrackedDevice] = []
        for device in found {
            var tracked = previous.first { $0.id == device.id } ?? TrackedDevice(
                id: device.id,
                devIdx: 0,
                receiverKey: device.id,
                modelName: device.info.product,
                manufacturer: device.info.manufacturer ?? "Razer",
                connection: .receiver,
                link: .offline,
                vendor: .razer
            )
            tracked.receiverKey = device.id
            tracked.vendor = .razer
            tracked.modelName = device.info.product ?? tracked.modelName
            tracked.manufacturer = device.info.manufacturer ?? tracked.manufacturer
            tracked.connection = .receiver
            apply(&tracked, device: device, now: now)
            next.append(tracked)
        }
        devices = next
        publish()
    }

    private func pollOnThread(now: Date) {
        let online = devices.filter { $0.link == .online }
        if online.isEmpty {
            if receiverPresent {
                refreshOnThread(now: now)
            }
            return
        }
        for id in online.map(\.id) {
            guard let device = opened.first(where: { $0.id == id }),
                  let index = devices.firstIndex(where: { $0.id == id }) else {
                continue
            }
            do {
                let driver = try makeDriver(device)
                let battery = try driver.readBattery(at: now)
                devices[index].battery = battery
                devices[index].lastUpdate = now
                devices[index].link = .online
                devices[index].lastError = nil
            } catch let error as RazerError {
                if case .timeout = error {
                    devices[index].link = .sleeping
                } else {
                    devices[index].lastError = error.localizedDescription
                }
            } catch {
                devices[index].lastError = error.localizedDescription
            }
        }
        publish()
    }

    private func apply(_ tracked: inout TrackedDevice, device: RazerLiveDevice, now: Date) {
        do {
            let driver = try makeDriver(device)
            tracked.protocolVersion = try driver.readFirmware()
            tracked.battery = try driver.readBattery(at: now)
            tracked.dpi = try driver.readDPI()
            tracked.dpiStages = driver.readDPIStages()
            tracked.link = .online
            tracked.lastUpdate = now
            tracked.lastError = nil
        } catch let error as RazerError {
            if case .timeout = error {
                tracked.link = .sleeping
            } else {
                tracked.link = .offline
                tracked.lastError = error.localizedDescription
            }
        } catch {
            tracked.link = .offline
            tracked.lastError = error.localizedDescription
        }
    }

    private func setDPIOnThread(deviceID: String, value: Int) throws -> DPISetResult {
        guard let device = opened.first(where: { $0.id == deviceID }),
              let index = devices.firstIndex(where: { $0.id == deviceID }),
              devices[index].link == .online else {
            throw SessionError.deviceUnavailable
        }
        let driver = try makeDriver(device)
        do {
            log?("WRITE dpi \(value)")
            let result = try driver.setDPI(value, permit: true)
            apply(&devices[index], device: device, now: now())
            publish()
            return result
        } catch let error as RazerError {
            if case .timeout = error {
                devices[index].link = .sleeping
                publish()
            }
            throw error
        }
    }

    private func makeDriver(_ device: RazerLiveDevice) throws -> RazerMouseDriver {
        try device.makeDriver(verboseLog: log, pause: pause)
    }

    /// A key that names an opened device closes that device. Any other key,
    /// including nil, is not trusted: the removal callback cannot read location
    /// or product id while the interface is open, and the placeholder id does
    /// not match. Re-enumeration then marks the mouse offline if it is gone.
    private func removeOnThread(key: String?) {
        if let key, removalKeyMatches(key) {
            for index in devices.indices where devices[index].id == key || devices[index].receiverKey == key {
                devices[index].link = .offline
            }
            for device in opened where device.id == key {
                untrack(device)
                device.close()
            }
            opened.removeAll { $0.id == key }
            receiverPresent = !opened.isEmpty
            publish()
            return
        }
        refreshOnThread(now: now())
    }

    private func removalKeyMatches(_ key: String) -> Bool {
        opened.contains { $0.id == key } || devices.contains { $0.id == key || $0.receiverKey == key }
    }

    private func trackOpened(_ devices: [RazerLiveDevice]) {
        guard let hotplug = hotplug as? IOKitRazerHotplug else { return }
        for device in devices {
            guard let transport = device.transport as? IOKitRazerFeatureTransport else { continue }
            hotplug.noteOpened(device: transport.hidDevice, id: device.id)
        }
    }

    private func untrack(_ device: RazerLiveDevice) {
        guard let hotplug = hotplug as? IOKitRazerHotplug else { return }
        hotplug.noteClosed(id: device.id)
    }

    private func closeOpened() {
        for device in opened {
            untrack(device)
            device.close()
        }
        opened = []
    }

    private func publish() {
        updateContinuation.yield(makeSnapshot())
    }

    private func makeSnapshot() -> SessionSnapshot {
        SessionSnapshot(devices: devices, receiverPresent: receiverPresent)
    }
}
