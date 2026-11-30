import Foundation
import Observation

public enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable
}

/// The `SMAppService.Status` values the app knows about.
/// `.notFound` is a real status, not "there is no bundle".
public enum LoginItemServiceStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
    case unknown
}

public enum LoginItemRemovalDecision: Equatable, Sendable {
    /// `.disabled` (including a service status of `.notFound`) or `.unavailable`.
    case skipUnregistered
    case unregister
}

public enum LoginItemPolicy {
    /// `kSMErrorAlreadyRegistered` in SMErrors.h.
    public static let alreadyRegisteredCode = 12
    /// `kSMErrorJobNotFound` in SMErrors.h.
    public static let jobNotFoundCode = 6

    /// `.unavailable` is only for a process that is not an app bundle.
    /// With a bundle, `.notFound` is `.disabled`, so the switch can register.
    public static func status(
        hasBundleIdentifier: Bool,
        serviceStatus: LoginItemServiceStatus
    ) -> LoginItemStatus {
        guard hasBundleIdentifier else { return .unavailable }
        switch serviceStatus {
        case .enabled:
            return .enabled
        case .notRegistered, .notFound, .unknown:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        }
    }

    /// `.enabled` and `.requiresApproval` must be unregistered.
    /// `.disabled` and `.unavailable` are skipped, and `unregister()` is not called.
    public static func removalDecision(for status: LoginItemStatus) -> LoginItemRemovalDecision {
        switch status {
        case .enabled, .requiresApproval:
            return .unregister
        case .disabled, .unavailable:
            return .skipUnregistered
        }
    }

    /// Red caption under the switch. Example: 「开启失败：<描述>（<domain> <code>）」.
    public static func failureMessage(
        enabling: Bool,
        description: String,
        domain: String,
        code: Int
    ) -> String {
        let action = enabling ? "开启失败" : "关闭失败"
        return "\(action)：\(description)（\(domain) \(code)）"
    }

    /// Codes 12 and 6 are ignored only for `SMAppServiceErrorDomain` or
    /// `kSMErrorDomainFramework`. The same code in any other domain is thrown.
    public static func isIgnorableError(
        domain: String,
        code: Int,
        enabling: Bool,
        appServiceDomain: String,
        frameworkDomain: String
    ) -> Bool {
        guard domain == appServiceDomain || domain == frameworkDomain else { return false }
        if enabling {
            return code == alreadyRegisteredCode
        }
        return code == jobNotFoundCode
    }
}

public struct LoginItemActionError: LocalizedError, Equatable, Sendable {
    public var message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public protocol LoginItemControlling: Sendable {
    func status() -> LoginItemStatus
    func setEnabled(_ on: Bool) throws
}

/// The sidebar switch. Every read goes back to the controller; nothing is
/// written to UserDefaults.
@MainActor
@Observable
public final class LoginItemModel {
    public private(set) var status: LoginItemStatus
    public private(set) var errorMessage: String?
    private let controller: any LoginItemControlling

    public init(controller: any LoginItemControlling) {
        self.controller = controller
        self.status = controller.status()
    }

    public func refresh() {
        status = controller.status()
    }

    public func setEnabled(_ on: Bool) {
        do {
            try controller.setEnabled(on)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}

public enum AppLaunchArguments {
    public static func requestsLoginItemRemoval(_ arguments: [String]) -> Bool {
        arguments.contains("--unregister-login-item")
    }
}
