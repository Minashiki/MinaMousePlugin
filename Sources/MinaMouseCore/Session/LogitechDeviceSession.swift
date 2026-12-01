import Foundation

public enum DeviceLinkState: String, Sendable, Equatable {
    case online
    case sleeping
    case offline
}

public struct TrackedDevice: Sendable, Equatable, Identifiable {
    public var id: String
    public var devIdx: UInt8
    public var receiverKey: String
    public var modelName: String?
    public var manufacturer: String
    public var connection: MouseConnection
    public var link: DeviceLinkState
    public var battery: BatteryState?
    public var dpi: DPIState?
    public var dpiIndex: DPIIndexState?
    public var protocolVersion: String?
    public var lastUpdate: Date?
    public var lastError: String?
    public var vendor: MouseVendor
    /// Read-only DPI stage list. Razer may report one. Logitech leaves it nil.
    public var dpiStages: DPIStageList?

    /// Onboard slot index wins over the adjustable-DPI mode byte.
    public var mode: OnboardMode? { dpiIndex?.mode ?? dpi?.onboardMode }

    /// Slot DPI wins over the adjustable-DPI reading.
    public var currentDPI: Int? { dpiIndex?.dpi ?? dpi?.currentX }

    /// What the DPI tile should show. Logitech onboard keeps the slot buttons
    /// and Logitech host keeps the slider. A Razer mouse has neither mode; it
    /// uses the slider whenever a DPI reading exists.
    public var dpiControl: DPIControl? {
        if vendor == .razer {
            return dpi == nil ? nil : .slider
        }
        switch mode {
        case .onboard:
            return .slots
        case .host:
            return .slider
        case .other, nil:
            return nil
        }
    }

    public enum DPIControl: Sendable, Equatable {
        case slots
        case slider
    }

    public init(
        id: String,
        devIdx: UInt8,
        receiverKey: String,
        modelName: String?,
        manufacturer: String,
        connection: MouseConnection,
        link: DeviceLinkState,
        battery: BatteryState? = nil,
        dpi: DPIState? = nil,
        dpiIndex: DPIIndexState? = nil,
        protocolVersion: String? = nil,
        lastUpdate: Date? = nil,
        lastError: String? = nil,
        vendor: MouseVendor = .logitech,
        dpiStages: DPIStageList? = nil
    ) {
        self.id = id
        self.devIdx = devIdx
        self.receiverKey = receiverKey
        self.modelName = modelName
        self.manufacturer = manufacturer
        self.connection = connection
        self.link = link
        self.battery = battery
        self.dpi = dpi
        self.dpiIndex = dpiIndex
        self.protocolVersion = protocolVersion
        self.lastUpdate = lastUpdate
        self.lastError = lastError
        self.vendor = vendor
        self.dpiStages = dpiStages
    }
}

public struct SessionSnapshot: Sendable, Equatable {
    public var devices: [TrackedDevice]
    public var receiverPresent: Bool

    public init(devices: [TrackedDevice], receiverPresent: Bool) {
        self.devices = devices
        self.receiverPresent = receiverPresent
    }
}

public struct SessionCadence: Sendable {
    public var onlineBatteryInterval: Duration
    public var idleDiscoveryInterval: Duration

    public init(
        onlineBatteryInterval: Duration = .seconds(60),
        idleDiscoveryInterval: Duration = .seconds(10)
    ) {
        self.onlineBatteryInterval = onlineBatteryInterval
        self.idleDiscoveryInterval = idleDiscoveryInterval
    }
}

public enum SessionError: Error, Equatable, Sendable, LocalizedError {
    case deviceUnavailable
    case notOnboard
    case notHost

    public var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "设备不在线"
        case .notOnboard:
            return "只有板载模式可以切换档位"
        case .notHost:
            return "只有主机模式可以直接设置 DPI"
        }
    }
}

/// Owns the open receiver and performs every HID call on `HIDRunLoopThread`.
public final class LogitechDeviceSession: MouseDeviceSession, @unchecked Sendable {
    private struct Binding {
        let client: HIDPPClient
        let devIdx: UInt8
        let mouse: MouseDevice
    }

    private let supply: any ReceiverSupplying
    private let hotplug: any HotplugListening
    private let executor: HIDRunLoopThread
    private let log: ((String) -> Void)?
    private let cadence: SessionCadence
    private let now: @Sendable () -> Date

    private let updates: AsyncStream<SessionSnapshot>
    private let updateContinuation: AsyncStream<SessionSnapshot>.Continuation

    private var receivers: [SessionReceiver] = []
    private var devices: [TrackedDevice] = []
    private var bindings: [String: Binding] = [:]
    private var receiverPresent = false
    private var acceptHotplug = false
    private var refreshing = false
    private var refreshAgain = false
    private var loop: Task<Void, Never>?
    private var started = false
    private var didShutdown = false
    private let shutdownLock = NSLock()

    public init(
        supply: any ReceiverSupplying,
        hotplug: any HotplugListening,
        executor: HIDRunLoopThread = HIDRunLoopThread(),
        cadence: SessionCadence = SessionCadence(),
        log: ((String) -> Void)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.supply = supply
        self.hotplug = hotplug
        self.executor = executor
        self.cadence = cadence
        self.log = log
        self.now = now
        let pair = AsyncStream<SessionSnapshot>.makeStream()
        self.updates = pair.stream
        self.updateContinuation = pair.continuation
    }

    deinit {
        // MouseStore.shutdown is the normal path. This covers a session released on its own.
        // weak self is already nil inside deinit, so only stop the thread here.
        loop?.cancel()
        executor.stop()
        updateContinuation.finish()
    }

    public var snapshots: AsyncStream<SessionSnapshot> { updates }

    public func start(polling: Bool = true) async {
        if started {
            return
        }
        started = true
        do {
            try await executor.run {
                self.startOnThread()
            }
        } catch {
            return
        }
        guard polling else { return }
        loop = Task { [weak self] in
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
    }

    public func shutdown() {
        shutdownLock.lock()
        if didShutdown {
            shutdownLock.unlock()
            return
        }
        didShutdown = true
        shutdownLock.unlock()
        loop?.cancel()
        loop = nil
        let hotplug = self.hotplug
        let receivers = self
        executor.enqueue {
            receivers.shutdownOnThreadKeeping(hotplug)
        }
        executor.stop()
        updateContinuation.finish()
    }

    private func shutdownOnThreadKeeping(_ hotplug: any HotplugListening) {
        acceptHotplug = false
        hotplug.stop()
        closeReceivers()
    }

    public func refresh() async {
        do {
            try await runOnHID { self.refreshOnThread(now: self.now()) }
        } catch {
            return
        }
    }

    public func pollOnce() async {
        do {
            try await runOnHID { self.pollOnThread(now: self.now()) }
        } catch {
            return
        }
    }

    public func currentSnapshot() async -> SessionSnapshot {
        do {
            return try await runOnHID { self.makeSnapshot() }
        } catch {
            // The HID thread has already stopped, so nothing else mutates this snapshot.
            return makeSnapshot()
        }
    }

    public func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult {
        try await executor.runThrowing {
            try self.setDPIIndexOnThread(deviceID: deviceID, index: index)
        }
    }

    public func setDPI(deviceID: String, value: Int) async throws -> DPISetResult {
        try await executor.runThrowing {
            try self.setDPIOnThread(deviceID: deviceID, value: value)
        }
    }

    private func runOnHID<T: Sendable>(_ body: @escaping @Sendable () -> T) async throws -> T {
        try await executor.run(body)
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
            onInsert: { [weak self] in
                self?.enqueueHotplugRefresh()
            },
            onRemove: { [weak self] key in
                self?.enqueueHotplugRemoval(key)
            }
        )
        refreshOnThread(now: now())
        acceptHotplug = true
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
        closeReceivers()
        bindings.removeAll()
        let opened: [SessionReceiver]
        do {
            opened = try supply.openReceivers(verboseLog: log)
        } catch {
            receivers = []
            receiverPresent = false
            markAllOffline(previous)
            publish()
            return
        }
        receivers = opened
        receiverPresent = !opened.isEmpty
        if opened.isEmpty {
            markAllOffline(previous)
            publish()
            return
        }

        var next: [TrackedDevice] = []
        var seen = Set<String>()
        for receiver in opened {
            for devIdx in LogitechDeviceDiscovery.probeIndices {
                switch LogitechDeviceDiscovery.classifyDevIdx(
                    client: receiver.client,
                    info: receiver.info,
                    devIdx: devIdx
                ) {
                case let .online(device, protocolVersion):
                    var tracked = previous.first { $0.id == device.id } ?? TrackedDevice(
                        id: device.id,
                        devIdx: devIdx,
                        receiverKey: receiver.key,
                        modelName: device.modelName,
                        manufacturer: receiver.info.manufacturer ?? "Logitech",
                        connection: device.connection,
                        link: .online
                    )
                    tracked.devIdx = devIdx
                    tracked.receiverKey = receiver.key
                    tracked.modelName = device.modelName ?? tracked.modelName
                    tracked.manufacturer = receiver.info.manufacturer ?? tracked.manufacturer
                    tracked.connection = device.connection
                    tracked.protocolVersion = protocolVersion
                    let binding = Binding(client: receiver.client, devIdx: devIdx, mouse: device)
                    applyTelemetry(&tracked, binding: binding, now: now)
                    if tracked.link == .online {
                        bindings[tracked.id] = binding
                    }
                    seen.insert(tracked.id)
                    next.append(tracked)
                case .sleeping:
                    if var tracked = previous.first(where: { $0.receiverKey == receiver.key && $0.devIdx == devIdx }) {
                        tracked.link = .sleeping
                        seen.insert(tracked.id)
                        next.append(tracked)
                    }
                case .offline:
                    if var tracked = previous.first(where: { $0.receiverKey == receiver.key && $0.devIdx == devIdx }) {
                        tracked.link = .offline
                        seen.insert(tracked.id)
                        next.append(tracked)
                    }
                case .absent, .failed:
                    break
                }
            }
        }
        for var tracked in previous where !seen.contains(tracked.id) {
            tracked.link = .offline
            next.append(tracked)
        }
        devices = next
        publish()
    }

    private func pollOnThread(now: Date) {
        let onlineIDs = devices.filter { $0.link == .online }.map(\.id)
        if !onlineIDs.isEmpty {
            for id in onlineIDs {
                guard let binding = bindings[id], let index = devices.firstIndex(where: { $0.id == id }) else {
                    continue
                }
                let driver = LogitechMouseDriver(
                    client: binding.client,
                    devIdx: binding.devIdx,
                    device: binding.mouse
                )
                do {
                    let battery = try driver.readBattery(at: now)
                    devices[index].battery = battery
                    devices[index].lastUpdate = now
                    devices[index].link = .online
                    devices[index].lastError = nil
                } catch let error as HIDPPError {
                    if case .timeout = error {
                        devices[index].link = .sleeping
                    } else if Self.isUnknownDevice(error) {
                        devices[index].link = .offline
                        bindings[id] = nil
                    } else {
                        devices[index].lastError = error.localizedDescription
                    }
                } catch {
                    devices[index].lastError = error.localizedDescription
                }
            }
            publish()
            return
        }
        if receiverPresent {
            refreshOnThread(now: now)
        }
    }

    private func applyTelemetry(_ tracked: inout TrackedDevice, binding: Binding, now: Date) {
        let driver = LogitechMouseDriver(
            client: binding.client,
            devIdx: binding.devIdx,
            device: binding.mouse
        )
        do {
            let battery = try driver.readBattery(at: now)
            let dpi = try driver.readDPI()
            let index = try? driver.readDPIIndex()
            tracked.battery = battery
            tracked.dpi = dpi
            tracked.dpiIndex = index
            tracked.link = .online
            tracked.lastUpdate = now
            tracked.lastError = nil
        } catch let error as HIDPPError {
            if case .timeout = error {
                tracked.link = .sleeping
            } else if Self.isUnknownDevice(error) {
                tracked.link = .offline
            } else {
                tracked.lastError = error.localizedDescription
            }
        } catch {
            tracked.lastError = error.localizedDescription
        }
    }

    private func setDPIIndexOnThread(deviceID: String, index: Int) throws -> DPIIndexSetResult {
        guard let binding = bindings[deviceID], let deviceIndex = devices.firstIndex(where: { $0.id == deviceID }) else {
            throw SessionError.deviceUnavailable
        }
        guard devices[deviceIndex].mode == .onboard else {
            throw SessionError.notOnboard
        }
        let driver = LogitechMouseDriver(client: binding.client, devIdx: binding.devIdx, device: binding.mouse)
        do {
            log?("WRITE dpi-index \(index)")
            let result = try driver.setDPIIndex(index)
            devices[deviceIndex].lastError = nil
            applyTelemetry(&devices[deviceIndex], binding: binding, now: now())
            publish()
            return result
        } catch let error as HIDPPError {
            if case .deviceRejectedWrite = error {
                devices[deviceIndex].lastError = error.localizedDescription
                publish()
            }
            throw error
        }
    }

    private func setDPIOnThread(deviceID: String, value: Int) throws -> DPISetResult {
        guard let binding = bindings[deviceID], let deviceIndex = devices.firstIndex(where: { $0.id == deviceID }) else {
            throw SessionError.deviceUnavailable
        }
        guard devices[deviceIndex].mode == .host else {
            throw SessionError.notHost
        }
        let driver = LogitechMouseDriver(client: binding.client, devIdx: binding.devIdx, device: binding.mouse)
        do {
            log?("WRITE dpi \(value)")
            let result = try driver.setDPI(value)
            devices[deviceIndex].lastError = nil
            applyTelemetry(&devices[deviceIndex], binding: binding, now: now())
            publish()
            return result
        } catch let error as HIDPPError {
            if case .deviceRejectedWrite = error {
                devices[deviceIndex].lastError = error.localizedDescription
                publish()
            }
            throw error
        }
    }

    private func removeOnThread(key: String?) {
        if let key {
            for index in devices.indices where devices[index].receiverKey == key {
                devices[index].link = .offline
                bindings[devices[index].id] = nil
            }
            for receiver in receivers where receiver.key == key {
                receiver.close()
            }
            receivers.removeAll { $0.key == key }
        } else {
            closeReceivers()
            bindings.removeAll()
            for index in devices.indices {
                devices[index].link = .offline
            }
        }
        receiverPresent = !receivers.isEmpty
        publish()
    }

    private func markAllOffline(_ previous: [TrackedDevice]) {
        devices = previous.map { device in
            var copy = device
            copy.link = .offline
            return copy
        }
    }

    private func closeReceivers() {
        for receiver in receivers {
            receiver.close()
        }
        receivers = []
    }

    private func publish() {
        updateContinuation.yield(makeSnapshot())
    }

    private func makeSnapshot() -> SessionSnapshot {
        SessionSnapshot(devices: devices, receiverPresent: receiverPresent)
    }

    private static func isUnknownDevice(_ error: HIDPPError) -> Bool {
        switch error {
        case let .hidpp10Error(code, _), let .hidpp20Error(code, _):
            return code == 0x08
        default:
            return false
        }
    }
}
