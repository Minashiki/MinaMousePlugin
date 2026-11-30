import Foundation
import MinaMouseAppModel
import Testing
@testable import MinaMouseCore

@Suite("M4 low battery alerts")
struct LowBatteryAlertTests {
    @Test("Dropping from 40 to 15 alerts once, and 14 or 13 does not alert again")
    func dropTo15AlertsOnce() {
        var alerts = LowBatteryAlerts()
        #expect(alerts.evaluate([sample(percentage: 40)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 16)]).isEmpty)
        let first = alerts.evaluate([sample(percentage: 15)])
        #expect(first.map(\.level) == [15])
        #expect(first.map(\.percentage) == [15])
        #expect(alerts.evaluate([sample(percentage: 14)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 13)]).isEmpty)
        let critical = alerts.evaluate([sample(percentage: 5)])
        #expect(critical.map(\.level) == [5])
        #expect(critical.map(\.percentage) == [5])
        #expect(alerts.evaluate([sample(percentage: 5)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 4)]).isEmpty)
    }

    @Test("The first reading at 4 alerts only 5 and marks 15 as already sent")
    func firstReadingAlreadyCritical() {
        var alerts = LowBatteryAlerts()
        let decision = alerts.evaluate([sample(percentage: 4)])
        #expect(decision.map(\.level) == [5])
        #expect(decision.map(\.percentage) == [4])
        #expect(alerts.evaluate([sample(percentage: 10)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 4)]).isEmpty)
    }

    @Test("Charging does not alert, and the next discharge to 15 alerts again")
    func chargingClearsTheRecord() {
        var alerts = LowBatteryAlerts()
        #expect(alerts.evaluate([sample(percentage: 4, charging: true)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 15)]).map(\.level) == [15])
        #expect(alerts.evaluate([sample(percentage: 10, charging: true)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 15)]).map(\.level) == [15])
    }

    @Test("25 and above clears the record, and 24 does not")
    func twentyFiveClears() {
        var alerts = LowBatteryAlerts()
        #expect(alerts.evaluate([sample(percentage: 15)]).map(\.level) == [15])
        #expect(alerts.evaluate([sample(percentage: 24)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 15)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 25)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 15)]).map(\.level) == [15])
    }

    @Test("Sleep, offline, and an unknown percentage do nothing")
    func inactiveSamplesDoNothing() {
        var alerts = LowBatteryAlerts()
        #expect(alerts.evaluate([sample(link: .sleeping, percentage: 4)]).isEmpty)
        #expect(alerts.evaluate([sample(link: .offline, percentage: 4)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: nil)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 15)]).map(\.level) == [15])
        #expect(alerts.evaluate([sample(link: .sleeping, percentage: 4)]).isEmpty)
        #expect(alerts.evaluate([sample(link: .offline, percentage: 4)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: nil)]).isEmpty)
        #expect(alerts.evaluate([sample(percentage: 14)]).isEmpty)
    }

    @Test("Authorization is requested only while it is still not determined")
    func authorizationIsRequestedOnce() {
        #expect(LowBatteryNotificationPolicy.delivery(for: .notDetermined) == .requestThenDeliver)
        #expect(LowBatteryNotificationPolicy.delivery(for: .authorized) == .deliver)
        #expect(LowBatteryNotificationPolicy.delivery(for: .provisional) == .deliver)
        #expect(LowBatteryNotificationPolicy.delivery(for: .denied) == .drop)
        #expect(LowBatteryNotificationPolicy.delivery(for: .unknown) == .drop)

        var gate = LowBatteryAuthorizationGate()
        let first = gate.enqueue()
        let second = gate.enqueue()
        #expect(first)
        #expect(!second)
        #expect(gate.waiting == 2)
        #expect(gate.requesting)
        let finished = gate.finish()
        #expect(finished == 2)
        #expect(gate.waiting == 0)
        #expect(!gate.requesting)
        let third = gate.enqueue()
        #expect(third)
        #expect(gate.waiting == 1)
    }

    @Test("Two devices keep separate alert records")
    func devicesAreIndependent() {
        var alerts = LowBatteryAlerts()
        let first = alerts.evaluate([
            sample(id: "a", percentage: 15),
            sample(id: "b", percentage: 40),
        ])
        #expect(first.map(\.deviceID) == ["a"])
        #expect(first.map(\.level) == [15])
        let second = alerts.evaluate([
            sample(id: "a", percentage: 14),
            sample(id: "b", percentage: 5),
        ])
        #expect(second.map(\.deviceID) == ["b"])
        #expect(second.map(\.level) == [5])
        #expect(alerts.evaluate([
            sample(id: "a", percentage: 10, charging: true),
            sample(id: "b", percentage: 4),
        ]).isEmpty)
        #expect(alerts.evaluate([sample(id: "a", percentage: 15)]).map(\.level) == [15])
        #expect(alerts.evaluate([sample(id: "b", percentage: 4)]).isEmpty)
    }
}

@MainActor
@Suite("M4 store notification and login item")
struct M4StoreTests {
    @Test("A snapshot dropping from 20% to 15% notifies once and writes nothing")
    func notifiesOnceWithoutWrites() async throws {
        let rig = TestRig()
        rig.mouse.batteryDischarge = 20
        rig.mouse.onlyDevIdx = 0x01
        let notifier = RecordingLowBatteryNotifier()
        let store = MouseStore(
            session: rig.makeSession(),
            defaults: MemoryKeyValueStore(),
            lowBatteryNotifier: notifier
        )
        await store.start(polling: false)
        #expect(store.devices.count == 1)
        let device = try #require(store.devices.first)
        #expect(device.battery?.percentage == 20)
        #expect(device.modelName == "PRO X 2")
        #expect(notifier.events.isEmpty)

        rig.mouse.batteryDischarge = 15
        await store.refresh()
        let events = notifier.events
        #expect(events.count == 1)
        #expect(events[0].deviceName == "PRO X 2")
        #expect(events[0].percentage == 15)
        #expect(events[0].level == 15)
        #expect(events[0].deviceID == device.id)
        #expect(rig.mouse.writeCount() == 0)

        await store.refresh()
        #expect(notifier.events.count == 1)
        #expect(rig.mouse.writeCount() == 0)
    }

    @Test("Login item refresh, a successful switch, a failed switch, and unavailable")
    func loginItemModel() {
        let controller = FakeLoginItems(status: .disabled)
        let model = LoginItemModel(controller: controller)
        #expect(model.status == .disabled)
        #expect(model.errorMessage == nil)

        controller.current = .requiresApproval
        model.refresh()
        #expect(model.status == .requiresApproval)
        #expect(model.errorMessage == nil)

        model.setEnabled(true)
        #expect(controller.calls == [true])
        #expect(model.status == .enabled)
        #expect(model.errorMessage == nil)

        controller.failure = StubLoginError()
        model.setEnabled(false)
        #expect(model.errorMessage == "注册失败")
        #expect(model.status == .enabled)
        model.refresh()
        #expect(model.errorMessage == "注册失败")
        #expect(model.status == .enabled)

        controller.failure = nil
        model.setEnabled(false)
        #expect(model.status == .disabled)
        #expect(model.errorMessage == nil)

        let unavailable = LoginItemModel(controller: FakeLoginItems(status: .unavailable))
        unavailable.refresh()
        #expect(unavailable.status == .unavailable)
        unavailable.setEnabled(true)
        #expect(unavailable.status == .unavailable)
        #expect(unavailable.errorMessage == nil)
    }

    @Test("A notFound service maps to disabled, so the switch can turn on")
    func notFoundMapsToAnOperableSwitch() {
        #expect(LoginItemPolicy.status(hasBundleIdentifier: false, serviceStatus: .notFound) == .unavailable)
        #expect(LoginItemPolicy.status(hasBundleIdentifier: true, serviceStatus: .notFound) == .disabled)
        #expect(LoginItemPolicy.status(hasBundleIdentifier: true, serviceStatus: .notRegistered) == .disabled)
        #expect(LoginItemPolicy.status(hasBundleIdentifier: true, serviceStatus: .unknown) == .disabled)
        #expect(LoginItemPolicy.status(hasBundleIdentifier: true, serviceStatus: .enabled) == .enabled)
        #expect(LoginItemPolicy.status(hasBundleIdentifier: true, serviceStatus: .requiresApproval) == .requiresApproval)

        let controller = FakeLoginItems(status: .disabled)
        let model = LoginItemModel(controller: controller)
        #expect(model.status != .unavailable)
        model.setEnabled(true)
        #expect(controller.calls == [true])
        #expect(model.status == .enabled)
        #expect(model.errorMessage == nil)
    }

    @Test("A failed registration reports the error domain and code")
    func registrationFailureIncludesDomainAndCode() {
        let message = LoginItemPolicy.failureMessage(
            enabling: true,
            description: "未能完成该操作。Operation not permitted",
            domain: "NSCocoaErrorDomain",
            code: 4097
        )
        #expect(message == "开启失败：未能完成该操作。Operation not permitted（NSCocoaErrorDomain 4097）")
        #expect(message.contains("NSCocoaErrorDomain"))
        #expect(message.contains("4097"))

        let controller = FakeLoginItems(status: .disabled)
        controller.failure = StubLoginError(text: message)
        let model = LoginItemModel(controller: controller)
        model.setEnabled(true)
        let shown = model.errorMessage ?? ""
        #expect(shown.contains("NSCocoaErrorDomain"))
        #expect(shown.contains("4097"))
        #expect(shown.hasPrefix("开启失败："))
        #expect(model.status == .disabled)
    }

    @Test("Unregister only for enabled or requiresApproval; disabled and unavailable are skipped")
    func removalDecisionSkipsUnregistered() {
        #expect(LoginItemPolicy.removalDecision(for: .enabled) == .unregister)
        #expect(LoginItemPolicy.removalDecision(for: .requiresApproval) == .unregister)
        #expect(LoginItemPolicy.removalDecision(for: .disabled) == .skipUnregistered)
        #expect(LoginItemPolicy.removalDecision(for: .unavailable) == .skipUnregistered)
    }

    @Test("Codes 12 and 6 are ignored only for ServiceManagement domains")
    func ignorableErrorsRequireTheServiceDomain() {
        let service = "SMAppServiceErrorDomain"
        let framework = "com.apple.ServiceManagement"
        let other = "NSPOSIXErrorDomain"
        #expect(
            LoginItemPolicy.isIgnorableError(
                domain: service,
                code: LoginItemPolicy.alreadyRegisteredCode,
                enabling: true,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
        #expect(
            LoginItemPolicy.isIgnorableError(
                domain: framework,
                code: LoginItemPolicy.jobNotFoundCode,
                enabling: false,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
        #expect(
            !LoginItemPolicy.isIgnorableError(
                domain: other,
                code: 12,
                enabling: true,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
        #expect(
            !LoginItemPolicy.isIgnorableError(
                domain: other,
                code: 6,
                enabling: false,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
        #expect(
            !LoginItemPolicy.isIgnorableError(
                domain: service,
                code: 1,
                enabling: false,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
        #expect(
            !LoginItemPolicy.isIgnorableError(
                domain: service,
                code: 12,
                enabling: false,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
        #expect(
            !LoginItemPolicy.isIgnorableError(
                domain: service,
                code: 6,
                enabling: true,
                appServiceDomain: service,
                frameworkDomain: framework
            )
        )
    }

    @Test("--unregister-login-item is recognized without calling ServiceManagement")
    func unregisterArgument() {
        #expect(AppLaunchArguments.requestsLoginItemRemoval(["MinaMouse", "--unregister-login-item"]))
        #expect(AppLaunchArguments.requestsLoginItemRemoval(["--unregister-login-item"]))
        #expect(!AppLaunchArguments.requestsLoginItemRemoval(["MinaMouse"]))
        #expect(!AppLaunchArguments.requestsLoginItemRemoval(["MinaMouse", "--ephemeral-defaults"]))
        #expect(!AppLaunchArguments.requestsLoginItemRemoval(["MinaMouse", "--unregister-login-items"]))
    }
}

private func sample(
    id: String = "mouse-1",
    link: DeviceLinkState = .online,
    percentage: Int?,
    charging: Bool = false
) -> LowBatteryAlerts.Sample {
    LowBatteryAlerts.Sample(deviceID: id, link: link, percentage: percentage, charging: charging)
}

private struct StubLoginError: LocalizedError {
    var text = "注册失败"
    var errorDescription: String? { text }
}

private final class FakeLoginItems: LoginItemControlling, @unchecked Sendable {
    var current: LoginItemStatus
    var failure: Error?
    var calls: [Bool] = []

    init(status: LoginItemStatus) {
        current = status
    }

    func status() -> LoginItemStatus { current }

    func setEnabled(_ on: Bool) throws {
        calls.append(on)
        if let failure { throw failure }
        if current == .unavailable { return }
        current = on ? .enabled : .disabled
    }
}

private final class RecordingLowBatteryNotifier: LowBatteryNotifying, @unchecked Sendable {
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
