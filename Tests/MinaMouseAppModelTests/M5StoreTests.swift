import Foundation
import Testing
@testable import MinaMouseAppModel
@testable import MinaMouseCore

@MainActor
@Suite("M5 store shows Logitech and Razer together")
struct M5StoreTests {
    @Test("罗技板载显示档位，雷蛇显示滑块，低电量通知对雷蛇生效")
    func mixedListSliderAndLowBattery() async throws {
        let onboard = TrackedDevice(
            id: "logi:onboard",
            devIdx: 1,
            receiverKey: "logi",
            modelName: "PRO X 2",
            manufacturer: "Logitech",
            connection: .receiver,
            link: .online,
            battery: battery(90),
            dpiIndex: DPIIndexState(mode: .onboard, modeRaw: 0x01, index: 1, dpi: 1600, dpiY: 1600),
            vendor: .logitech
        )
        let host = TrackedDevice(
            id: "logi:host",
            devIdx: 2,
            receiverKey: "logi",
            modelName: "PRO X 2",
            manufacturer: "Logitech",
            connection: .receiver,
            link: .online,
            battery: battery(80),
            dpi: DPIState(
                currentX: 800,
                currentY: 800,
                defaultX: 800,
                defaultY: 800,
                rangesX: [DPIRangeSegment(start: 100, end: 44_000, step: 50)],
                rangesY: [],
                lod: nil,
                supportsYAxis: true,
                supportsLOD: false,
                onboardMode: .host,
                onboardModeRaw: 0x02
            ),
            vendor: .logitech
        )
        let razer = TrackedDevice(
            id: "razer:loc:00000001:00e6",
            devIdx: 0,
            receiverKey: "razer:loc:00000001:00e6",
            modelName: "Razer Viper V4 Pro",
            manufacturer: "Razer",
            connection: .receiver,
            link: .online,
            battery: battery(12),
            dpi: RazerReportCodec.dpiState(x: 800, y: 800),
            vendor: .razer,
            dpiStages: DPIStageList(
                activeIndex: 1,
                stages: [DPIStage(index: 1, x: 800, y: 800), DPIStage(index: 2, x: 1600, y: 1600)]
            )
        )
        let notifier = StoreNotifier()
        let store = MouseStore(
            session: SnapshotSession(snapshot: SessionSnapshot(
                devices: [onboard, host, razer],
                receiverPresent: true
            )),
            defaults: MemoryKeyValueStore(),
            lowBatteryNotifier: notifier
        )
        await store.start(polling: false)

        #expect(store.devices.map(\.id) == [onboard.id, host.id, razer.id])
        #expect(store.devices[0].dpiControl == .slots)
        #expect(store.devices[1].dpiControl == .slider)
        #expect(store.devices[2].dpiControl == .slider)
        #expect(store.devices[2].dpi?.onboardMode == nil)
        #expect(DeviceCopy.stageLine(try #require(store.devices[2].dpiStages)) == "档位 800（当前）、1600，只读")
        #expect(DeviceCopy.razerDPIFooter == "临时设置，关机后恢复。")
        #expect(!DeviceCopy.razerDPIFooter.contains("板载"))
        #expect(!DeviceCopy.razerDPIFooter.contains("主机"))
        #expect(DeviceCopy.connectionLabel(.receiver) == "Lightspeed 接收器")
        #expect(DeviceCopy.connectionLabel(.receiver, vendor: .razer) == "接收器")
        #expect(DeviceCopy.protocolLabel("4.2") == "HID++ 4.2")
        #expect(DeviceCopy.protocolLabel("1.2", vendor: .razer) == "固件 1.2")

        #expect(notifier.events.count == 1)
        #expect(notifier.events[0].deviceID == razer.id)
        #expect(notifier.events[0].deviceName == "Razer Viper V4 Pro")
        #expect(notifier.events[0].percentage == 12)
        #expect(notifier.events[0].level == 15)

        store.select(razer.id)
        #expect(store.menuBarModel.percentageText == "12%")
        #expect(store.menuBarModel.iconName == "computermouse.fill")
    }

    @Test("雷蛇 setDPI 写入会话，切换档位被拒绝")
    func razerSetDPIWritesAndSlotChangeIsRejected() async throws {
        let razer = TrackedDevice(
            id: "razer:loc:00000001:00e6",
            devIdx: 0,
            receiverKey: "razer:loc:00000001:00e6",
            modelName: "Razer Viper V4 Pro",
            manufacturer: "Razer",
            connection: .receiver,
            link: .online,
            dpi: RazerReportCodec.dpiState(x: 800, y: 800),
            vendor: .razer
        )
        let session = RecordingSession(snapshot: SessionSnapshot(
            devices: [razer],
            receiverPresent: true
        ))
        let store = MouseStore(session: session, defaults: MemoryKeyValueStore())
        await store.start(polling: false)
        await store.setDPI(1600, deviceID: razer.id)
        #expect(session.dpiCalls.count == 1)
        #expect(session.dpiCalls.first?.deviceID == razer.id)
        #expect(session.dpiCalls.first?.value == 1600)
        #expect(store.devices.first?.lastError == nil)

        await store.selectDPISlot(1, deviceID: razer.id)
        #expect(session.indexCalls.isEmpty)
        #expect(store.devices.first?.lastError == "这台鼠标不支持切换档位")
    }

    @Test("已保存的雷蛇选中项在启动后不会被改成罗技")
    func savedRazerSelectionSurvivesStartup() async {
        let logitech = TrackedDevice(
            id: "logi:test",
            devIdx: 1,
            receiverKey: "logi",
            modelName: "PRO X 2",
            manufacturer: "Logitech",
            connection: .receiver,
            link: .online,
            vendor: .logitech
        )
        let razer = TrackedDevice(
            id: "razer:loc:00000001:00e6",
            devIdx: 0,
            receiverKey: "razer:loc:00000001:00e6",
            modelName: "Razer Viper V4 Pro",
            manufacturer: "Razer",
            connection: .receiver,
            link: .online,
            vendor: .razer
        )
        let logitechSession = RecordingSession(snapshot: SessionSnapshot(devices: [logitech], receiverPresent: true))
        let razerSession = RecordingSession(
            snapshot: SessionSnapshot(devices: [razer], receiverPresent: true),
            startDelay: .milliseconds(80)
        )
        let composite = CompositeDeviceSession(children: [logitechSession, razerSession])
        let defaults = MemoryKeyValueStore()
        defaults.setString(razer.id, forKey: "MinaMouse.selectedDeviceID")
        let store = MouseStore(session: composite, defaults: defaults)
        await store.start(polling: false)
        #expect(store.devices.map(\.id) == [logitech.id, razer.id])
        #expect(store.selectedDeviceID == razer.id)
        #expect(defaults.string(forKey: "MinaMouse.selectedDeviceID") == razer.id)
    }

    @Test("滑块停在 6400，输入框仍接受设备全范围")
    func sliderCeilingLeavesTheDisplayedValueAlone() {
        let razer = RazerDeviceProfile.dpiRanges()
        #expect(DPISnapping.sliderBounds(razer) == 100...6_400)
        #expect(DPISnapping.sliderCeiling == 6_400)

        let limited = [DPIRangeSegment(start: 400, end: 3_200, step: 50)]
        #expect(DPISnapping.sliderBounds(limited) == 400...3_200)

        let host = [DPIRangeSegment(start: 100, end: 44_000, step: 50)]
        #expect(DPISnapping.sliderBounds(host) == 100...6_400)

        let offset = [DPIRangeSegment(start: 250, end: 50_000, step: 100)]
        let offsetBounds = DPISnapping.sliderBounds(offset)
        #expect(offsetBounds == 250...6_350)
        #expect((offsetBounds?.upperBound ?? 6_401) <= DPISnapping.sliderCeiling)

        let displayed = 10_000
        #expect(DPISnapping.sliderPosition(displayed, ranges: razer) == 6_400)
        #expect(displayed == 10_000)
        #expect(DPISnapping.snap(displayed, ranges: razer) == 10_000)
        #expect(DPISnapping.bounds(razer) == 100...50_000)
    }
}

private func battery(_ percentage: Int) -> BatteryState {
    BatteryState(
        percentage: percentage,
        percentageRaw: UInt8(percentage),
        level: percentage <= 15 ? .low : .good,
        levelBits: 0,
        charging: .discharging,
        externalPower: false,
        externalPowerRaw: 0,
        readAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

private final class RecordingSession: MouseDeviceSession, @unchecked Sendable {
    let snapshot: SessionSnapshot
    var startDelay: Duration
    private let updates: AsyncStream<SessionSnapshot>
    private let continuation: AsyncStream<SessionSnapshot>.Continuation
    private let lock = NSLock()
    private var storedDPI: [WriteCall] = []
    private var storedIndex: [WriteCall] = []

    init(snapshot: SessionSnapshot, startDelay: Duration = .zero) {
        self.snapshot = snapshot
        self.startDelay = startDelay
        let pair = AsyncStream<SessionSnapshot>.makeStream()
        updates = pair.stream
        continuation = pair.continuation
    }

    var dpiCalls: [WriteCall] {
        lock.lock()
        defer { lock.unlock() }
        return storedDPI
    }

    var indexCalls: [WriteCall] {
        lock.lock()
        defer { lock.unlock() }
        return storedIndex
    }

    private func recordDPI(deviceID: String, value: Int) {
        lock.lock()
        storedDPI.append(WriteCall(deviceID: deviceID, value: value))
        lock.unlock()
    }

    private func recordIndex(deviceID: String, value: Int) {
        lock.lock()
        storedIndex.append(WriteCall(deviceID: deviceID, value: value))
        lock.unlock()
    }

    var snapshots: AsyncStream<SessionSnapshot> { updates }

    func start(polling: Bool) async {
        if startDelay > .zero {
            try? await Task.sleep(for: startDelay)
        }
        continuation.yield(snapshot)
    }

    func shutdown() { continuation.finish() }
    func refresh() async { continuation.yield(snapshot) }
    func pollOnce() async { continuation.yield(snapshot) }
    func currentSnapshot() async -> SessionSnapshot { snapshot }

    func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult {
        recordIndex(deviceID: deviceID, value: index)
        throw RazerError.unsupportedOperation("档位切换")
    }

    func setDPI(deviceID: String, value: Int) async throws -> DPISetResult {
        recordDPI(deviceID: deviceID, value: value)
        return DPISetResult(
            previousX: 800,
            previousY: 800,
            requested: value,
            readbackX: value,
            readbackY: value,
            dryRun: false,
            requestBytes: []
        )
    }
}

private struct WriteCall: Equatable {
    var deviceID: String
    var value: Int
}

private final class SnapshotSession: MouseDeviceSession, @unchecked Sendable {
    let snapshot: SessionSnapshot
    private let updates: AsyncStream<SessionSnapshot>
    private let continuation: AsyncStream<SessionSnapshot>.Continuation

    init(snapshot: SessionSnapshot) {
        self.snapshot = snapshot
        let pair = AsyncStream<SessionSnapshot>.makeStream()
        updates = pair.stream
        continuation = pair.continuation
    }

    var snapshots: AsyncStream<SessionSnapshot> { updates }
    func start(polling: Bool) async { continuation.yield(snapshot) }
    func shutdown() { continuation.finish() }
    func refresh() async { continuation.yield(snapshot) }
    func pollOnce() async { continuation.yield(snapshot) }
    func currentSnapshot() async -> SessionSnapshot { snapshot }
    func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult {
        throw SessionError.notOnboard
    }
    func setDPI(deviceID: String, value: Int) async throws -> DPISetResult {
        throw SessionError.notHost
    }
}

private final class StoreNotifier: LowBatteryNotifying, @unchecked Sendable {
    struct Event: Equatable {
        var deviceID: String
        var deviceName: String
        var percentage: Int
        var level: Int
    }

    private let lock = NSLock()
    private var stored: [Event] = []

    var events: [Event] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func notify(deviceID: String, deviceName: String, percentage: Int, level: Int) {
        lock.lock()
        stored.append(Event(deviceID: deviceID, deviceName: deviceName, percentage: percentage, level: level))
        lock.unlock()
    }
}
