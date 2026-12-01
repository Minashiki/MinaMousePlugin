import Foundation
import MinaMouseCore
import Observation

@MainActor
@Observable
public final class MouseStore {
    public private(set) var devices: [TrackedDevice] = []
    public private(set) var receiverPresent = false
    public private(set) var isWriting = false
    public private(set) var dpiDraft: [String: Int] = [:]
    private var dpiDragging: Set<String> = []
    public var selectedDeviceID: String? {
        didSet { persistSelection() }
    }

    private let session: any MouseDeviceSession
    private let defaults: any KeyValueStore
    private let lowBatteryNotifier: any LowBatteryNotifying
    private var lowBatteryAlerts = LowBatteryAlerts()
    private var verified: [String: [Int: Int]] = [:]
    private var localErrors: [String: String] = [:]
    private var didStart = false
    private var listenTask: Task<Void, Never>?
    private var didLoadSelection = false
    /// `lastUpdate` observed for each device at the previous `apply`.
    private var appliedUpdates: [String: Date] = [:]

    private static let slotsKey = "MinaMouse.verifiedSlots"
    private static let selectionKey = "MinaMouse.selectedDeviceID"

    public init(
        session: any MouseDeviceSession,
        defaults: any KeyValueStore,
        lowBatteryNotifier: any LowBatteryNotifying = SilentLowBatteryNotifier()
    ) {
        self.session = session
        self.defaults = defaults
        self.lowBatteryNotifier = lowBatteryNotifier
        self.verified = Self.loadSlots(from: defaults)
        self.selectedDeviceID = defaults.string(forKey: Self.selectionKey)
        self.didLoadSelection = true
    }

    isolated deinit {
        listenTask?.cancel()
        session.shutdown()
    }

    public var menuBarModel: MenuBarModel {
        BatteryAppearance.menuBar(menuBarInput)
    }

    public var selectedDevice: TrackedDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    public func verifiedDPI(deviceID: String, slot: Int) -> Int? {
        verified[deviceID]?[slot]
    }

    public func slotHelp(deviceID: String, slot: Int) -> String {
        DeviceCopy.slotHelp(verifiedDPI: verifiedDPI(deviceID: deviceID, slot: slot), slot: slot)
    }

    public func start(polling: Bool = true) async {
        guard !didStart else { return }
        didStart = true
        let snapshots = session.snapshots
        listenTask = Task { @MainActor [weak self] in
            for await snapshot in snapshots {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
        await session.start(polling: polling)
        apply(await session.currentSnapshot())
    }

    public func refresh() async {
        await session.refresh()
        apply(await session.currentSnapshot())
    }

    public func poll() async {
        await session.pollOnce()
        apply(await session.currentSnapshot())
    }

    public func select(_ id: String?) {
        selectedDeviceID = id
    }

    public func displayedDPI(deviceID: String, fallback: Int) -> Int {
        dpiDraft[deviceID] ?? fallback
    }

    public func beginDPIDrag(deviceID: String) {
        dpiDragging.insert(deviceID)
    }

    public func updateDPIDraft(deviceID: String, value: Int, ranges: [DPIRangeSegment]) {
        var copy = dpiDraft
        copy[deviceID] = DPISnapping.snap(value, ranges: ranges)
        dpiDraft = copy
    }

    /// Returns the snapped value when a drag that started in this store ends.
    public func endDPIDrag(deviceID: String) -> Int? {
        guard dpiDragging.remove(deviceID) != nil else { return nil }
        return dpiDraft[deviceID]
    }

    public func selectDPISlot(_ index: Int) async {
        guard let id = selectedDeviceID ?? devices.first?.id else { return }
        await selectDPISlot(index, deviceID: id)
    }

    public func selectDPISlot(_ index: Int, deviceID: String) async {
        guard !isWriting else { return }
        guard let device = devices.first(where: { $0.id == deviceID }) else { return }
        guard device.dpiControl == .slots else {
            setLocalError(deviceID, device.vendor == .razer ? "这台鼠标不支持切换档位" : "只有板载模式可以切换档位")
            return
        }
        isWriting = true
        defer { isWriting = false }
        do {
            let result = try await session.setDPIIndex(deviceID: deviceID, index: index)
            localErrors[deviceID] = nil
            if let dpi = result.readbackDPI {
                remember(deviceID: deviceID, slot: index, dpi: dpi)
            }
        } catch {
            noteFailure(deviceID, error)
        }
        apply(await session.currentSnapshot())
    }

    public func setDPI(_ value: Int) async {
        guard let id = selectedDeviceID ?? devices.first?.id else { return }
        await setDPI(value, deviceID: id)
    }

    public func setDPI(_ value: Int, deviceID: String) async {
        guard !isWriting else { return }
        guard let device = devices.first(where: { $0.id == deviceID }) else { return }
        guard device.dpiControl == .slider else {
            setLocalError(deviceID, device.vendor == .razer ? "这台鼠标不能直接设置 DPI" : "当前是板载模式，不能直接设置 DPI")
            return
        }
        let snapped = DPISnapping.snap(value, ranges: device.dpi?.rangesX ?? [])
        isWriting = true
        defer { isWriting = false }
        do {
            _ = try await session.setDPI(deviceID: deviceID, value: snapped)
            localErrors[deviceID] = nil
        } catch {
            noteFailure(deviceID, error)
        }
        apply(await session.currentSnapshot())
    }

    private func noteFailure(_ deviceID: String, _ error: Error) {
        let snapshotError = devices.first { $0.id == deviceID }?.lastError
        if snapshotError == nil {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            localErrors[deviceID] = message
        }
    }

    private func setLocalError(_ deviceID: String, _ message: String) {
        localErrors[deviceID] = message
        if let index = devices.firstIndex(where: { $0.id == deviceID }) {
            devices[index].lastError = message
        }
    }

    private func apply(_ snapshot: SessionSnapshot) {
        for device in snapshot.devices {
            let previous = appliedUpdates[device.id]
            let advanced = device.lastUpdate.map { updated in
                guard let previous else { return true }
                return updated > previous
            } ?? false
            if device.link == .online, device.lastError == nil, advanced {
                localErrors[device.id] = nil
            }
        }
        var nextUpdates: [String: Date] = [:]
        for device in snapshot.devices {
            if let updated = device.lastUpdate {
                nextUpdates[device.id] = updated
            }
        }
        appliedUpdates = nextUpdates

        devices = snapshot.devices.map { device in
            var copy = device
            if let local = localErrors[copy.id] {
                copy.lastError = local
            }
            return copy
        }
        receiverPresent = snapshot.receiverPresent
        if selectedDeviceID == nil {
            selectedDeviceID = devices.first?.id
        } else if !devices.contains(where: { $0.id == selectedDeviceID }) {
            if let online = devices.first(where: { $0.link == .online }) {
                selectedDeviceID = online.id
            } else if let sleeping = devices.first(where: { $0.link == .sleeping }) {
                selectedDeviceID = sleeping.id
            }
        }
        var drafts = dpiDraft
        for device in devices where !dpiDragging.contains(device.id) {
            if let current = device.currentDPI {
                drafts[device.id] = current
            }
        }
        dpiDraft = drafts
        noteLowBattery()
    }

    private func noteLowBattery() {
        let samples = devices.map { device in
            LowBatteryAlerts.Sample(
                deviceID: device.id,
                link: device.link,
                percentage: device.battery?.percentage,
                charging: DeviceCopy.isCharging(device.battery?.charging)
            )
        }
        for decision in lowBatteryAlerts.evaluate(samples) {
            let device = devices.first { $0.id == decision.deviceID }
            lowBatteryNotifier.notify(
                deviceID: decision.deviceID,
                deviceName: Self.deviceName(device),
                percentage: decision.percentage,
                level: decision.level
            )
        }
    }

    private static func deviceName(_ device: TrackedDevice?) -> String {
        if let name = device?.modelName, !name.isEmpty {
            return name
        }
        return "鼠标"
    }

    private func remember(deviceID: String, slot: Int, dpi: Int) {
        var slots = verified[deviceID] ?? [:]
        slots[slot] = dpi
        verified[deviceID] = slots
        let table = SlotTable(entries: verified.mapValues { slots in
            Dictionary(uniqueKeysWithValues: slots.map { (String($0.key), $0.value) })
        })
        if let data = try? JSONEncoder().encode(table) {
            defaults.setData(data, forKey: Self.slotsKey)
        }
    }

    private func persistSelection() {
        guard didLoadSelection else { return }
        defaults.setString(selectedDeviceID, forKey: Self.selectionKey)
    }

    private static func loadSlots(from defaults: any KeyValueStore) -> [String: [Int: Int]] {
        guard let data = defaults.data(forKey: slotsKey),
              let table = try? JSONDecoder().decode(SlotTable.self, from: data) else {
            return [:]
        }
        var result: [String: [Int: Int]] = [:]
        for (deviceID, slots) in table.entries {
            var parsed: [Int: Int] = [:]
            for (key, dpi) in slots {
                if let slot = Int(key) {
                    parsed[slot] = dpi
                }
            }
            result[deviceID] = parsed
        }
        return result
    }

    private var menuBarInput: MenuBarInput? {
        let preferred = devices.first { $0.id == selectedDeviceID && $0.link != .offline }
            ?? devices.first { $0.link == .online }
            ?? devices.first { $0.link == .sleeping }
        guard let preferred else { return nil }
        return MenuBarInput(
            link: preferred.link,
            percentage: preferred.battery?.percentage,
            charging: preferred.link == .online && DeviceCopy.isCharging(preferred.battery?.charging)
        )
    }
}

private struct SlotTable: Codable {
    var entries: [String: [String: Int]]
}
