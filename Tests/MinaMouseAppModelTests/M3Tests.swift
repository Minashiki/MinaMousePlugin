import CoreFoundation
import Foundation
import MinaMouseAppModel
import Testing
@testable import MinaMouseCore

@MainActor
@Suite("M3 session, store, and menu bar")
struct M3Tests {
    @Test("Menu bar icon, text, and battery color thresholds")
    func testMenuBarPresentation() {
        let empty = BatteryAppearance.menuBar(nil)
        #expect(empty.iconName == "computermouse")
        #expect(empty.percentageText == nil)
        #expect(empty.showsChargingBolt == false)
        #expect(empty.showsLowBatteryMark == false)
        #expect(empty.batteryBand == .none)

        let online = BatteryAppearance.menuBar(MenuBarInput(link: .online, percentage: 96, charging: false))
        #expect(online.iconName == "computermouse.fill")
        #expect(online.percentageText == "96%")
        #expect(online.showsChargingBolt == false)
        #expect(online.showsLowBatteryMark == false)
        #expect(online.batteryBand == .green)

        let low = BatteryAppearance.menuBar(MenuBarInput(link: .online, percentage: 15, charging: false))
        #expect(low.showsLowBatteryMark == true)
        #expect(low.batteryBand == .red)
        #expect(BatteryAppearance.band(percentage: 16, charging: false) == .yellow)
        #expect(BatteryAppearance.band(percentage: 30, charging: false) == .yellow)
        #expect(BatteryAppearance.band(percentage: 31, charging: false) == .green)

        let charging = BatteryAppearance.menuBar(MenuBarInput(link: .online, percentage: 10, charging: true))
        #expect(charging.showsChargingBolt == true)
        #expect(charging.showsLowBatteryMark == true)
        #expect(charging.percentageText == "10%")
        #expect(charging.batteryBand == .green)

        let sleeping = BatteryAppearance.menuBar(MenuBarInput(link: .sleeping, percentage: 40, charging: true))
        #expect(sleeping.iconName == "computermouse")
        #expect(sleeping.percentageText == "40%")
        #expect(sleeping.showsChargingBolt == false)

        let offline = BatteryAppearance.menuBar(MenuBarInput(link: .offline, percentage: 40, charging: false))
        #expect(offline.iconName == "computermouse")
        #expect(offline.percentageText == nil)

        let past = Date(timeIntervalSince1970: 0)
        let now = Date(timeIntervalSince1970: 180)
        #expect(DeviceCopy.relative(from: past, now: now) == "3 分钟前")
        #expect(DeviceCopy.batteryLine(link: .sleeping, charging: .discharging, updatedAt: past, now: now) == "休眠中 · 3 分钟前")
        #expect(DeviceCopy.slotHelp(verifiedDPI: 1600, slot: 2) == "1600 DPI")
        #expect(DeviceCopy.slotHelp(verifiedDPI: nil, slot: 2) == "档位 3")
    }

    @Test("DPI values snap to the reported step")
    func testDPISnap() {
        let ranges = [DPIRangeSegment(start: 400, end: 3200, step: 50)]
        #expect(DPISnapping.snap(1630, ranges: ranges) == 1650)
        #expect(DPISnapping.snap(400, ranges: ranges) == 400)
        #expect(DPISnapping.snap(3200, ranges: ranges) == 3200)
        #expect(DPISnapping.snap(100, ranges: ranges) == 400)
    }

    @Test("Discovery leaves the device online, and refresh or poll never writes")
    func testOnlineRefreshAndPollDoNotWrite() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let device = try #require(store.devices.first)
        #expect(device.link == .online)
        #expect(device.modelName == "PRO X 2")
        #expect(device.protocolVersion == "4.2")
        #expect(device.battery?.percentage == 96)
        #expect(device.dpi?.onboardMode == .onboard)
        #expect(rig.mouse.writeCount() == 0)
        await store.refresh()
        await store.poll()
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("A ping timeout becomes sleeping and keeps the previous reading")
    func testSleepKeepsReading() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let before = try #require(store.devices.first)
        let updated = try #require(before.lastUpdate)
        rig.mouse.phase = .timeout
        await store.refresh()
        let after = try #require(store.devices.first)
        #expect(after.link == .sleeping)
        #expect(after.battery?.percentage == before.battery?.percentage)
        #expect(after.lastUpdate == updated)
        #expect(after.dpi?.currentX == before.dpi?.currentX)
    }

    @Test("ERR_UNKNOWN_DEVICE marks the device offline")
    func testUnknownDeviceIsOffline() async {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        rig.mouse.phase = .unknown
        await store.refresh()
        #expect(store.devices.first?.link == .offline)
    }

    @Test("The receiver removal callback marks the device offline")
    func testReceiverRemoval() async {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        #expect(store.devices.first?.link == .online)
        rig.hotplug.simulateRemoval()
        let offline = await waitUntil(store) { $0.devices.first?.link == .offline }
        #expect(offline)
        #expect(store.receiverPresent == false)
    }

    @Test("selectDPISlot sends one fn12, stores the verified DPI, and ignores a second call")
    func testSelectDPISlot() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        await store.selectDPISlot(2)
        #expect(rig.mouse.writeCount(function: 12, feat: 0x0D) == 1)
        #expect(rig.mouse.writeCount(function: 6, feat: 0x09) == 0)
        let id = try #require(store.devices.first?.id)
        #expect(store.verifiedDPI(deviceID: id, slot: 2) == 1600)
        #expect(store.devices.first?.dpiIndex?.index == 2)

        rig.mouse.blockFN12 = true
        defer { rig.mouse.releaseFN12() }
        let first = Task { await store.selectDPISlot(3) }
        let entered = await waitUntil(store) { _ in rig.mouse.enteredFN12() >= 1 }
        #expect(entered)
        await store.selectDPISlot(4)
        rig.mouse.releaseFN12()
        await first.value
        #expect(rig.mouse.writeCount(function: 12, feat: 0x0D) == 2)
        #expect(store.verifiedDPI(deviceID: id, slot: 4) == nil)
    }

    @Test("Host setDPI snaps to a legal step; onboard setDPI sends nothing")
    func testSetDPIModeGate() async {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let before = rig.mouse.sentCount()
        await store.setDPI(1600)
        #expect(rig.mouse.sentCount() == before)
        #expect(store.devices.first?.lastError?.contains("板载") == true)

        rig.mouse.mode = 0x02
        await store.refresh()
        let marker = rig.mouse.sentCount()
        await store.setDPI(1630)
        let writes = rig.mouse.packets(after: marker, function: 6, feat: 0x09)
        #expect(writes.count == 1)
        #expect(writes.first?[5] == 0x06)
        #expect(writes.first?[6] == 0x72)
    }

    @Test("A rejected write is stored once and is not retried")
    func testDeviceRejectedWrite() async {
        let rig = TestRig()
        rig.mouse.rejectWrites = true
        let store = rig.makeStore()
        await store.start(polling: false)
        await store.selectDPISlot(2)
        #expect(rig.mouse.writeCount(function: 12, feat: 0x0D) == 1)
        #expect(store.devices.first?.lastError?.contains("设备拒绝") == true)
    }

    @Test("HID jobs stay serial while a default-mode source still fires", .timeLimit(.minutes(1)))
    func testHIDJobsStaySerialWhileDefaultModeSourceFires() async throws {
        let thread = HIDRunLoopThread()
        defer { thread.stop() }
        let log = RunLoopEventLog()
        try await thread.run {
            log.append("A-start")
            let runLoop = CFRunLoopGetCurrent()
            var context = CFRunLoopTimerContext()
            context.version = 0
            context.info = Unmanaged.passUnretained(log).toOpaque()
            let fire = CFAbsoluteTimeGetCurrent() + 0.15
            guard let timer = CFRunLoopTimerCreate(
                kCFAllocatorDefault,
                fire,
                0,
                0,
                0,
                hidSerialTimerFired,
                &context
            ) else {
                log.append("timer-missing")
                return
            }
            CFRunLoopAddTimer(runLoop, timer, .defaultMode)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(100)) {
                thread.enqueue {
                    log.append("B")
                }
            }
            let start = CFAbsoluteTimeGetCurrent()
            while CFAbsoluteTimeGetCurrent() - start < 0.3 {
                CFRunLoopRunInMode(.defaultMode, 0.05, true)
            }
            log.append("A-end")
            CFRunLoopTimerInvalidate(timer)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while log.snapshot() != ["A-start", "callback", "A-end", "B"], ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(log.snapshot() == ["A-start", "callback", "A-end", "B"])
    }

    @Test("A failed reading stores lastError, and the next successful reading clears it")
    func testSessionClearsLastErrorWhenReadsRecover() async throws {
        let mouse = ScriptedMouse()
        let session = LogitechDeviceSession(
            supply: FixedSupply(mouse: mouse, info: receiverInfo()),
            hotplug: ManualHotplug()
        )
        await session.start(polling: false)
        mouse.failBattery = true
        await session.refresh()
        let afterRefresh = await session.currentSnapshot()
        let refreshError = try #require(afterRefresh.devices.first?.lastError)
        #expect(refreshError.contains("0x04"))
        #expect(afterRefresh.devices.first?.link == .online)

        mouse.failBattery = false
        await session.refresh()
        let recovered = await session.currentSnapshot()
        #expect(recovered.devices.allSatisfy { $0.lastError == nil })

        mouse.failBattery = true
        await session.pollOnce()
        let afterPoll = await session.currentSnapshot()
        #expect(afterPoll.devices.first?.lastError?.contains("0x04") == true)
        #expect(afterPoll.devices.first?.link == .online)

        mouse.failBattery = false
        await session.pollOnce()
        let polled = await session.currentSnapshot()
        #expect(polled.devices.allSatisfy { $0.lastError == nil && $0.link == .online })
        #expect(mouse.writeCount() == 0)
    }

    @Test("Polling clears a read error and a later local error after a newer successful reading")
    func testPollClearsStoredError() async throws {
        let clock = ManualClock(Date(timeIntervalSince1970: 10_000))
        let rig = TestRig()
        let store = rig.makeStore(now: { clock.now() })
        await store.start(polling: false)
        #expect(store.devices.first?.lastError == nil)

        rig.mouse.failBattery = true
        await store.poll()
        #expect(store.devices.first?.lastError?.contains("0x04") == true)
        #expect(store.devices.first?.link == .online)

        rig.mouse.failBattery = false
        clock.advance(5)
        await store.poll()
        #expect(store.devices.allSatisfy { $0.lastError == nil })

        await store.setDPI(1600)
        #expect(store.devices.first?.lastError?.contains("板载") == true)
        clock.advance(5)
        await store.poll()
        #expect(store.devices.first?.lastError == nil)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("A read failure after a successful slot write keeps the new error")
    func testReadFailureAfterSlotWriteIsKept() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        rig.mouse.failBattery = true
        await store.selectDPISlot(2)
        #expect(rig.mouse.writeCount(function: 12, feat: 0x0D) == 1)
        #expect(rig.mouse.writeCount(function: 6, feat: 0x09) == 0)
        #expect(store.devices.first?.lastError?.contains("0x04") == true)
    }

    @Test("A saved device id that is not connected falls back to a live device")
    func testSavedSelectionFallsBackToALiveDevice() async throws {
        let defaults = MemoryKeyValueStore()
        defaults.setString("missing-device", forKey: "MinaMouse.selectedDeviceID")
        let rig = TestRig()
        let store = rig.makeStore(defaults: defaults)
        await store.start(polling: false)
        let selected = try #require(store.selectedDevice)
        #expect(selected.id != "missing-device")
        #expect(selected.link == .online)

        store.select("saved-offline-choice")
        rig.hotplug.simulateRemoval()
        let offline = await waitUntil(store) { $0.devices.allSatisfy { $0.link == .offline } }
        #expect(offline)
        #expect(store.receiverPresent == false)
        #expect(store.selectedDeviceID == "saved-offline-choice")
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("A missing saved id falls back to the first sleeping device")
    func testSavedSelectionFallsBackToSleepingDevice() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let sleepingID = try #require(store.devices.first?.id)
        store.select("missing-device")
        rig.mouse.phase = .timeout
        await store.refresh()
        #expect(store.selectedDevice?.id == sleepingID)
        #expect(store.selectedDevice?.link == .sleeping)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("A failed DPI-index read drops the old index and mode follows the DPI reading")
    func testDPIIndexReadFailureClearsStaleIndex() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let before = try #require(store.devices.first)
        #expect(before.dpiIndex != nil)
        #expect(before.mode == .onboard)
        #expect(before.currentDPI == before.dpiIndex?.dpi)

        rig.mouse.failDPIIndex = true
        rig.mouse.mode = 0x02
        await store.refresh()
        let after = try #require(store.devices.first)
        #expect(after.link == .online)
        #expect(after.dpiIndex == nil)
        #expect(after.dpi?.onboardMode == .host)
        #expect(after.mode == .host)
        #expect(after.currentDPI == after.dpi?.currentX)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("run finishes immediately after stop", .timeLimit(.minutes(1)))
    func testRunFinishesAfterStop() async throws {
        let thread = HIDRunLoopThread()
        let value = try await thread.run { 7 }
        #expect(value == 7)
        thread.stop()
        let clock = ContinuousClock()
        let started = clock.now
        do {
            _ = try await thread.run { 9 }
            Issue.record("run should throw after stop")
        } catch let error as HIDRunLoopError {
            #expect(error == .stopped)
        }
        #expect(started.duration(to: clock.now) < .seconds(1))

        let idle = HIDRunLoopThread()
        idle.stop()
        let idleStarted = clock.now
        do {
            _ = try await idle.run { 3 }
            Issue.record("run should throw when stop ran before the thread started")
        } catch let error as HIDRunLoopError {
            #expect(error == .stopped)
        }
        #expect(idleStarted.duration(to: clock.now) < .seconds(1))
    }

    @Test("Verified DPI slots load in a second store that shares the memory defaults")
    func testVerifiedSlotsRoundTrip() async throws {
        let defaults = MemoryKeyValueStore()
        let firstRig = TestRig()
        let first = firstRig.makeStore(defaults: defaults)
        await first.start(polling: false)
        await first.selectDPISlot(2)
        let id = try #require(first.devices.first?.id)
        #expect(first.verifiedDPI(deviceID: id, slot: 2) == 1600)
        #expect(firstRig.mouse.writeCount(function: 12, feat: 0x0D) == 1)

        let second = TestRig().makeStore(defaults: defaults)
        #expect(second.verifiedDPI(deviceID: id, slot: 2) == 1600)
        await second.start(polling: false)
        #expect(second.verifiedDPI(deviceID: id, slot: 2) == 1600)
        #expect(second.devices.first?.id == id)
    }

    @Test("Removing a receiver only takes matching devices offline")
    func testRemovalMatchesReceiverKey() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let device = try #require(store.devices.first)
        #expect(device.link == .online)
        let key = device.receiverKey

        rig.hotplug.simulateRemoval(key: "sn:OTHER")
        var stayedOnline = true
        for _ in 0..<10 {
            if store.devices.contains(where: { $0.link != .online }) || store.receiverPresent == false {
                stayedOnline = false
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(stayedOnline)
        #expect(store.receiverPresent == true)

        rig.hotplug.simulateRemoval(key: key)
        let offline = await waitUntil(store) { store in
            store.receiverPresent == false && store.devices.allSatisfy { $0.link == .offline }
        }
        #expect(offline)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("Polling sleeps on battery timeout, drops off on 0x08, and rediscovers while the receiver stays")
    func testPollLinkTransitions() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        #expect(store.devices.first?.link == .online)
        #expect(store.receiverPresent == true)

        rig.mouse.phase = .timeout
        await store.poll()
        #expect(store.devices.first?.link == .sleeping)
        #expect(store.receiverPresent == true)

        rig.mouse.phase = .online
        await store.poll()
        #expect(store.devices.first?.link == .online)

        rig.mouse.phase = .unknown
        await store.poll()
        #expect(store.devices.first?.link == .offline)
        #expect(store.receiverPresent == true)

        rig.mouse.phase = .online
        await store.poll()
        #expect(store.devices.first?.link == .online)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("DPI drag snaps, survives a snapshot, and end without begin returns nil")
    func testDPIDragStateMachine() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        let id = try #require(store.devices.first?.id)
        #expect(store.endDPIDrag(deviceID: id) == nil)

        let ranges = [DPIRangeSegment(start: 400, end: 3200, step: 50)]
        store.beginDPIDrag(deviceID: id)
        store.updateDPIDraft(deviceID: id, value: 1630, ranges: ranges)
        #expect(store.displayedDPI(deviceID: id, fallback: 0) == 1650)

        await store.refresh()
        #expect(store.displayedDPI(deviceID: id, fallback: 0) == 1650)
        #expect(store.endDPIDrag(deviceID: id) == 1650)
        #expect(store.endDPIDrag(deviceID: id) == nil)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("The menu bar uses a live device when the saved selection is missing")
    func testMenuBarUsesLiveDeviceWhenSelectionIsMissing() async throws {
        let rig = TestRig()
        let store = rig.makeStore()
        await store.start(polling: false)
        store.select("missing-device")
        let online = store.menuBarModel
        #expect(online.iconName == "computermouse.fill")
        #expect(online.percentageText == "96%")

        rig.mouse.phase = .timeout
        await store.refresh()
        let sleeping = store.menuBarModel
        #expect(sleeping.iconName == "computermouse")
        #expect(sleeping.percentageText == "96%")
        #expect(store.selectedDevice?.link == .sleeping)

        rig.mouse.phase = .unknown
        await store.refresh()
        let offline = store.menuBarModel
        #expect(offline.iconName == "computermouse")
        #expect(offline.percentageText == nil)
        #expect(rig.mouse.writeCount() == 0)
    }
}

@MainActor
private func waitUntil(_ store: MouseStore, _ body: @MainActor (MouseStore) -> Bool) async -> Bool {
    for _ in 0..<50 {
        if body(store) { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return false
}

final class ManualHotplug: HotplugListening, @unchecked Sendable {
    private let lock = NSLock()
    private var onRemove: (@Sendable (String?) -> Void)?

    func start(
        onInsert: @escaping @Sendable () -> Void,
        onRemove: @escaping @Sendable (String?) -> Void
    ) {
        lock.lock()
        self.onRemove = onRemove
        lock.unlock()
    }

    func stop() {}

    func simulateRemoval(key: String? = nil) {
        lock.lock()
        let callback = onRemove
        lock.unlock()
        callback?(key)
    }
}

private final class FixedSupply: ReceiverSupplying, @unchecked Sendable {
    let mouse: ScriptedMouse
    let info: HIDInterfaceInfo

    init(mouse: ScriptedMouse, info: HIDInterfaceInfo) {
        self.mouse = mouse
        self.info = info
    }

    func openReceivers(verboseLog: ((String) -> Void)?) throws -> [SessionReceiver] {
        [SessionReceiver(info: info, transport: mouse, verboseLog: verboseLog)]
    }
}

@MainActor
struct TestRig {
    let mouse = ScriptedMouse()
    let hotplug = ManualHotplug()

    func makeStore(
        defaults: any KeyValueStore = MemoryKeyValueStore(),
        now: @escaping @Sendable () -> Date = Date.init
    ) -> MouseStore {
        MouseStore(session: makeSession(now: now), defaults: defaults)
    }

    func makeSession(now: @escaping @Sendable () -> Date = Date.init) -> LogitechDeviceSession {
        LogitechDeviceSession(
            supply: FixedSupply(mouse: mouse, info: receiverInfo()),
            hotplug: hotplug,
            now: now
        )
    }
}

final class ScriptedMouse: HIDPPReportTransport, @unchecked Sendable {
    enum Phase: Sendable {
        case online
        case timeout
        case unknown
    }

    private let lock = NSLock()
    private var sent: [[UInt8]] = []
    private var _phase: Phase = .online
    private var _mode: UInt8 = 0x01
    private var dpiIndex: UInt8 = 0
    private var hostDPI = 1600
    private let dpiBySlot: [UInt8: Int] = [0: 800, 1: 1200, 2: 1600, 3: 2400, 4: 3200]
    private var _rejectWrites = false
    private var _failBattery = false
    private var _batteryDischarge: UInt8 = 96
    private var _batteryStatus: UInt8 = 0
    private var _onlyDevIdx: UInt8?
    private var _failDPIIndex = false
    private var _blockFN12 = false
    private var _enteredFN12 = 0
    private let gate = DispatchSemaphore(value: 0)

    var phase: Phase {
        get { lock.lock(); defer { lock.unlock() }; return _phase }
        set { lock.lock(); _phase = newValue; lock.unlock() }
    }

    var mode: UInt8 {
        get { lock.lock(); defer { lock.unlock() }; return _mode }
        set { lock.lock(); _mode = newValue; lock.unlock() }
    }

    var rejectWrites: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _rejectWrites }
        set { lock.lock(); _rejectWrites = newValue; lock.unlock() }
    }

    var failBattery: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _failBattery }
        set { lock.lock(); _failBattery = newValue; lock.unlock() }
    }

    /// Unified-battery discharge byte. 96 keeps the existing session tests.
    var batteryDischarge: UInt8 {
        get { lock.lock(); defer { lock.unlock() }; return _batteryDischarge }
        set { lock.lock(); _batteryDischarge = newValue; lock.unlock() }
    }

    /// Unified-battery charging byte. 0 is discharging.
    var batteryStatus: UInt8 {
        get { lock.lock(); defer { lock.unlock() }; return _batteryStatus }
        set { lock.lock(); _batteryStatus = newValue; lock.unlock() }
    }

    /// When set, every other devIdx answers `ERR_UNKNOWN_DEVICE` so the
    /// snapshot contains one mouse. Nil keeps the historical "every slot
    /// answers" behavior used by the session tests.
    var onlyDevIdx: UInt8? {
        get { lock.lock(); defer { lock.unlock() }; return _onlyDevIdx }
        set { lock.lock(); _onlyDevIdx = newValue; lock.unlock() }
    }

    var failDPIIndex: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _failDPIIndex }
        set { lock.lock(); _failDPIIndex = newValue; lock.unlock() }
    }

    var blockFN12: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _blockFN12 }
        set { lock.lock(); _blockFN12 = newValue; lock.unlock() }
    }

    func enteredFN12() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return _enteredFN12
    }

    func releaseFN12() {
        gate.signal()
    }

    func sentCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return sent.count
    }

    func writeCount(function: UInt8? = nil, feat: UInt8? = nil) -> Int {
        lock.lock()
        let packets = sent
        lock.unlock()
        return packets.filter { isWrite($0, function: function, feat: feat) }.count
    }

    func packets(after index: Int, function: UInt8, feat: UInt8) -> [[UInt8]] {
        lock.lock()
        let packets = sent
        lock.unlock()
        return packets.dropFirst(index).filter { isWrite($0, function: function, feat: feat) }
    }

    func sendAndReceive(
        requestBytes: [UInt8],
        timeoutMs: Int,
        verboseLog: ((String) -> Void)?,
        matcher: ([UInt8]) -> HIDPPMatchedResponse?
    ) throws -> HIDPPMatchedResponse {
        lock.lock()
        sent.append(requestBytes)
        let phase = _phase
        let mode = _mode
        let reject = _rejectWrites
        let failBattery = _failBattery
        let batteryDischarge = _batteryDischarge
        let batteryStatus = _batteryStatus
        let onlyDevIdx = _onlyDevIdx
        let failDPIIndex = _failDPIIndex
        let shouldBlock = _blockFN12 && requestBytes.count >= 4 && requestBytes[2] == 0x0D && (requestBytes[3] >> 4) == 12
        if shouldBlock {
            _enteredFN12 += 1
        }
        lock.unlock()
        verboseLog?("TX: \(HexFormat.spacedHex(requestBytes))")
        if shouldBlock {
            gate.wait()
        }
        if let onlyDevIdx, requestBytes.count > 1, requestBytes[1] != onlyDevIdx {
            let packet = errorPacket(requestBytes, code: 0x08, hidpp20: false)
            if let matched = matcher(packet) { return matched }
            throw HIDPPError.timeout
        }
        if phase == .timeout {
            throw HIDPPError.timeout
        }
        if phase == .unknown {
            let packet = errorPacket(requestBytes, code: 0x08, hidpp20: false)
            if let matched = matcher(packet) { return matched }
            throw HIDPPError.timeout
        }
        let replies = reply(
            to: requestBytes,
            mode: mode,
            reject: reject,
            failBattery: failBattery,
            failDPIIndex: failDPIIndex,
            batteryDischarge: batteryDischarge,
            batteryStatus: batteryStatus
        )
        for packet in replies {
            if let matched = matcher(packet) {
                verboseLog?("RX (matched): \(HexFormat.spacedHex(packet))")
                return matched
            }
        }
        throw HIDPPError.timeout
    }

    private func reply(
        to request: [UInt8],
        mode: UInt8,
        reject: Bool,
        failBattery: Bool,
        failDPIIndex: Bool,
        batteryDischarge: UInt8,
        batteryStatus: UInt8
    ) -> [[UInt8]] {
        guard request.count >= 7 else { return [] }
        let dev = request[1]
        let feat = request[2]
        let fn = request[3] >> 4
        let swid = request[3] & 0x0F
        if failBattery && feat == 0x05 && fn == 1 {
            return [errorPacket(request, code: 0x04, hidpp20: true)]
        }
        if failDPIIndex && feat == 0x0D && fn == 11 {
            return [errorPacket(request, code: 0x02, hidpp20: true)]
        }
        if feat == 0 && fn == 1 {
            return [shortSuccess(dev: dev, feat: 0, function: 1, swid: swid, p0: 0x04, p1: 0x02, p2: request[6])]
        }
        if feat == 0 && fn == 0 {
            let featureID = (UInt16(request[4]) << 8) | UInt16(request[5])
            return [shortSuccess(dev: dev, feat: 0, function: 0, swid: swid, p0: featureIndex(featureID), p1: 0, p2: 0)]
        }
        if feat == 0x03 && fn == 0 {
            return [shortSuccess(dev: dev, feat: feat, function: 0, swid: swid, p0: 7, p1: 0, p2: 0)]
        }
        if feat == 0x03 && fn == 1 {
            var payload = Array("PRO X 2".utf8)
            payload.append(0)
            return [longSuccess(dev: dev, feat: feat, function: 1, swid: swid, payload: payload)]
        }
        if feat == 0x05 && fn == 1 {
            return [longSuccess(dev: dev, feat: feat, function: 1, swid: swid, payload: [batteryDischarge, 0x04, batteryStatus, 0x00])]
        }
        if feat == 0x09 && fn == 1 {
            return [shortSuccess(dev: dev, feat: feat, function: 1, swid: swid, p0: 0, p1: 0, p2: 0)]
        }
        if feat == 0x09 && fn == 2 {
            let payload: [UInt8] = [request[4], request[5], request[6], 0x01, 0x90, 0xE0, 0x32, 0x0C, 0x80, 0x00, 0x00]
            return [longSuccess(dev: dev, feat: feat, function: 2, swid: swid, payload: payload)]
        }
        if feat == 0x09 && fn == 5 {
            let dpi = mode == 0x02 ? hostDPI : (dpiBySlot[dpiIndex] ?? 1600)
            return [longSuccess(dev: dev, feat: feat, function: 5, swid: swid, payload: dpiPayload(dpi))]
        }
        if feat == 0x09 && fn == 6 {
            let dpi = (Int(request[5]) << 8) | Int(request[6])
            lock.lock()
            hostDPI = dpi
            lock.unlock()
            return [longSuccess(dev: dev, feat: feat, function: 6, swid: swid, payload: Array(request.dropFirst(4)))]
        }
        if feat == 0x0D && fn == 2 {
            return [shortSuccess(dev: dev, feat: feat, function: 2, swid: swid, p0: mode, p1: 0, p2: 0)]
        }
        if feat == 0x0D && fn == 11 {
            let index = lockedIndex()
            return [shortSuccess(dev: dev, feat: feat, function: 11, swid: swid, p0: index, p1: 0, p2: 0)]
        }
        if feat == 0x0D && fn == 12 {
            if reject {
                return [errorPacket(request, code: 0x09, hidpp20: true)]
            }
            let index = request[4]
            lock.lock()
            dpiIndex = index
            lock.unlock()
            return [shortSuccess(dev: dev, feat: feat, function: 12, swid: swid, p0: index, p1: 0, p2: 0)]
        }
        return []
    }

    private func lockedIndex() -> UInt8 {
        lock.lock()
        defer { lock.unlock() }
        return dpiIndex
    }

    private func featureIndex(_ id: UInt16) -> UInt8 {
        switch id {
        case 0x0005: return 0x03
        case 0x1004: return 0x05
        case 0x2202: return 0x09
        case 0x8100: return 0x0D
        default: return 0
        }
    }

    private func dpiPayload(_ dpi: Int) -> [UInt8] {
        let hi = UInt8((dpi >> 8) & 0xFF)
        let lo = UInt8(dpi & 0xFF)
        return [0x00, hi, lo, hi, lo, 0, 0, 0, 0, 0]
    }

    private func isWrite(_ packet: [UInt8], function: UInt8?, feat: UInt8?) -> Bool {
        guard packet.count >= 4 else { return false }
        let packetFeat = packet[2]
        let packetFn = packet[3] >> 4
        let matchesFeat = feat == nil || packetFeat == feat
        let matchesFn = function == nil || packetFn == function
        let isKnownWrite = (packetFeat == 0x0D && packetFn == 12) || (packetFeat == 0x09 && packetFn == 6)
        return isKnownWrite && matchesFeat && matchesFn
    }

    private func errorPacket(_ request: [UInt8], code: UInt8, hidpp20: Bool) -> [UInt8] {
        let dev = request.count > 1 ? request[1] : 0
        let feat = request.count > 2 ? request[2] : 0
        let fnSwid = request.count > 3 ? request[3] : 0
        if hidpp20 {
            return [0x10, dev, 0xFF, feat, fnSwid, code, 0x00]
        }
        return [0x10, dev, 0x8F, feat, fnSwid, code, 0x00]
    }

    private func shortSuccess(dev: UInt8, feat: UInt8, function: UInt8, swid: UInt8, p0: UInt8, p1: UInt8, p2: UInt8) -> [UInt8] {
        [0x10, dev, feat, ((function & 0x0F) << 4) | (swid & 0x0F), p0, p1, p2]
    }

    private func longSuccess(dev: UInt8, feat: UInt8, function: UInt8, swid: UInt8, payload: [UInt8]) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = dev
        packet[2] = feat
        packet[3] = ((function & 0x0F) << 4) | (swid & 0x0F)
        for (offset, byte) in payload.prefix(16).enumerated() {
            packet[4 + offset] = byte
        }
        return packet
    }
}

private func receiverInfo() -> HIDInterfaceInfo {
    HIDInterfaceInfo(
        vendorID: 0x046D,
        productID: 0xC54D,
        manufacturer: "Logitech",
        product: "USB Receiver",
        transport: "USB",
        locationID: 0x00130000,
        primaryUsagePage: 0xFF00,
        primaryUsage: 1,
        deviceUsagePairs: [HIDUsagePair(usagePage: 0xFF00, usage: 1)],
        maxInputReportSize: 20,
        maxOutputReportSize: 20,
        maxFeatureReportSize: 1,
        serialNumber: "PROX2"
    )
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date) {
        current = date
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private final class RunLoopEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ item: String) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private func hidSerialTimerFired(_ timer: CFRunLoopTimer?, _ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    Unmanaged<RunLoopEventLog>.fromOpaque(info).takeUnretainedValue().append("callback")
}
