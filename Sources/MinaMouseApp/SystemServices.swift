import Foundation
import MinaMouseAppModel
import ServiceManagement
@preconcurrency import UserNotifications

/// `SMAppService.mainApp` when the process is a real app bundle.
/// `swift run` has no bundle identifier; those launches never touch ServiceManagement.
struct SystemLoginItemController: LoginItemControlling {
    func status() -> LoginItemStatus {
        let hasBundle = Bundle.main.bundleIdentifier != nil
        guard hasBundle else {
            return LoginItemPolicy.status(hasBundleIdentifier: false, serviceStatus: .notRegistered)
        }
        let serviceStatus: LoginItemServiceStatus
        switch SMAppService.mainApp.status {
        case .enabled:
            serviceStatus = .enabled
        case .notRegistered:
            serviceStatus = .notRegistered
        case .requiresApproval:
            serviceStatus = .requiresApproval
        case .notFound:
            serviceStatus = .notFound
        @unknown default:
            serviceStatus = .unknown
        }
        return LoginItemPolicy.status(hasBundleIdentifier: true, serviceStatus: serviceStatus)
    }

    func setEnabled(_ on: Bool) throws {
        guard Bundle.main.bundleIdentifier != nil else { return }
        if !on, LoginItemPolicy.removalDecision(for: status()) == .skipUnregistered {
            return
        }
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch let error as NSError where Self.ignores(error, enabling: on) {
            return
        } catch let error as NSError {
            throw LoginItemActionError(
                message: LoginItemPolicy.failureMessage(
                    enabling: on,
                    description: error.localizedDescription,
                    domain: error.domain,
                    code: error.code
                )
            )
        }
    }

    fileprivate static func ignores(_ error: NSError, enabling: Bool) -> Bool {
        // `kSMErrorDomainFramework` is the string "kSMErrorDomainFramework".
        // The constant is deprecated since macOS 10.10, so the value is written out.
        LoginItemPolicy.isIgnorableError(
            domain: error.domain,
            code: error.code,
            enabling: enabling,
            appServiceDomain: SMAppServiceErrorDomain,
            frameworkDomain: "kSMErrorDomainFramework"
        )
    }
}

enum LoginItemRemoval {
    /// Runs before `NSApplication` starts.
    /// No bundle, or a service that was never registered, exits 0 without `unregister()`.
    static func unregisterMainApp() -> Int32 {
        guard Bundle.main.bundleIdentifier != nil else {
            writeStderr("未打包，跳过\n")
            return 0
        }
        switch LoginItemPolicy.removalDecision(for: SystemLoginItemController().status()) {
        case .skipUnregistered:
            writeStdout("未注册，跳过\n")
            return 0
        case .unregister:
            break
        }
        do {
            try SMAppService.mainApp.unregister()
            return 0
        } catch let error as NSError where SystemLoginItemController.ignores(error, enabling: false) {
            return 0
        } catch let error as NSError {
            writeStderr(
                "注销开机启动失败: \(error.localizedDescription)（\(error.domain) \(error.code)）\n"
            )
            return 1
        } catch {
            writeStderr("注销开机启动失败: \(error.localizedDescription)\n")
            return 1
        }
    }

    private static func writeStdout(_ message: String) {
        message.withCString { pointer in
            _ = fputs(pointer, stdout)
        }
    }

    private static func writeStderr(_ message: String) {
        message.withCString { pointer in
            _ = fputs(pointer, stderr)
        }
    }
}

/// Shows banners while the app is in the foreground.
/// `UNUserNotificationCenter.delegate` is weak, so `MinaMouseDelegate` retains this.
final class ForegroundNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

struct SystemLowBatteryNotifier: LowBatteryNotifying {
    func notify(deviceID: String, deviceName: String, percentage: Int, level: Int) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        if level == 5 {
            content.title = "鼠标电量即将耗尽"
            content.body = "\(deviceName) 剩余 \(percentage)%，请尽快充电。"
        } else {
            content.title = "鼠标电量低"
            content.body = "\(deviceName) 剩余 \(percentage)%，请及时充电。"
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "lowbattery.\(deviceID).\(level)",
            content: content,
            trigger: nil
        )
        LowBatteryAuthorizationQueue.shared.deliver(request)
    }
}

/// One authorization prompt at a time. Notifications that arrive while the
/// prompt is still open wait for that result instead of asking again.
private final class LowBatteryAuthorizationQueue: @unchecked Sendable {
    static let shared = LowBatteryAuthorizationQueue()

    private let lock = NSLock()
    private var waiting: [UNNotificationRequest] = []
    private var gate = LowBatteryAuthorizationGate()

    func deliver(_ request: UNNotificationRequest) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let authorization: LowBatteryAuthorization
            switch settings.authorizationStatus {
            case .authorized:
                authorization = .authorized
            case .provisional:
                authorization = .provisional
            case .denied:
                authorization = .denied
            case .notDetermined:
                authorization = .notDetermined
            @unknown default:
                authorization = .unknown
            }
            switch LowBatteryNotificationPolicy.delivery(for: authorization) {
            case .deliver:
                center.add(request)
            case .drop:
                break
            case .requestThenDeliver:
                self.askOnceThenDeliver(request, center: center)
            }
        }
    }

    private func askOnceThenDeliver(_ request: UNNotificationRequest, center: UNUserNotificationCenter) {
        lock.lock()
        waiting.append(request)
        let start = gate.enqueue()
        lock.unlock()
        guard start else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            self.finish(granted: granted, center: center)
        }
    }

    private func finish(granted: Bool, center: UNUserNotificationCenter) {
        lock.lock()
        let queued = waiting
        waiting.removeAll()
        _ = gate.finish()
        lock.unlock()
        guard granted else { return }
        for request in queued {
            center.add(request)
        }
    }
}
