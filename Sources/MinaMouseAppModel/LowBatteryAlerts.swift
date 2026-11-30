import Foundation
import MinaMouseCore

/// One low-battery notification the state machine decided to send.
public struct LowBatteryDecision: Equatable, Sendable {
    public var deviceID: String
    public var percentage: Int
    /// `15` or `5`.
    public var level: Int

    public init(deviceID: String, percentage: Int, level: Int) {
        self.deviceID = deviceID
        self.percentage = percentage
        self.level = level
    }
}

/// Remembers, per device, which low-battery alerts have already fired during
/// the current discharge. The record lives only in memory.
public struct LowBatteryAlerts: Sendable {
    public struct Sample: Equatable, Sendable {
        public var deviceID: String
        public var link: DeviceLinkState
        public var percentage: Int?
        public var charging: Bool

        public init(deviceID: String, link: DeviceLinkState, percentage: Int?, charging: Bool) {
            self.deviceID = deviceID
            self.link = link
            self.percentage = percentage
            self.charging = charging
        }
    }

    private struct Record: Sendable {
        var didAlert15 = false
        var didAlert5 = false
    }

    private var records: [String: Record] = [:]

    public init() {}

    /// Returns the alerts to send for this round of samples.
    /// A device that is asleep, offline, or has no percentage is left untouched.
    /// Charging, or a charge at or above 25%, clears that device's record.
    /// A reading that is already at or below 5% sends only the 5% alert and
    /// marks 15% as already sent, so the two alerts are not stacked.
    public mutating func evaluate(_ samples: [Sample]) -> [LowBatteryDecision] {
        var decisions: [LowBatteryDecision] = []
        for sample in samples {
            if let decision = evaluateOne(sample) {
                decisions.append(decision)
            }
        }
        return decisions
    }

    private mutating func evaluateOne(_ sample: Sample) -> LowBatteryDecision? {
        guard sample.link == .online else { return nil }
        guard let percentage = sample.percentage else { return nil }
        if sample.charging || percentage >= 25 {
            records[sample.deviceID] = nil
            return nil
        }
        var record = records[sample.deviceID] ?? Record()
        defer { records[sample.deviceID] = record }
        if percentage <= 5 {
            guard !record.didAlert5 else { return nil }
            record.didAlert5 = true
            record.didAlert15 = true
            return LowBatteryDecision(deviceID: sample.deviceID, percentage: percentage, level: 5)
        }
        if percentage <= 15 {
            guard !record.didAlert15 else { return nil }
            record.didAlert15 = true
            return LowBatteryDecision(deviceID: sample.deviceID, percentage: percentage, level: 15)
        }
        return nil
    }
}

public enum LowBatteryAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case unknown
}

public enum LowBatteryDelivery: Equatable, Sendable {
    /// Permission is already granted. Post the notification.
    case deliver
    /// Ask once. Post this notification only if the user allows it.
    case requestThenDeliver
    /// Denied, or a status that is not permission. Do not ask again.
    case drop
}

public enum LowBatteryNotificationPolicy {
    public static func delivery(for authorization: LowBatteryAuthorization) -> LowBatteryDelivery {
        switch authorization {
        case .authorized, .provisional:
            return .deliver
        case .notDetermined:
            return .requestThenDeliver
        case .denied, .unknown:
            return .drop
        }
    }
}

/// One authorization prompt at a time. Later notifications wait for that result.
public struct LowBatteryAuthorizationGate: Equatable, Sendable {
    public private(set) var waiting = 0
    public private(set) var requesting = false

    public init() {}

    /// Records one waiting notification. The return value is true only for the
    /// call that should present the system prompt.
    public mutating func enqueue() -> Bool {
        waiting += 1
        if requesting {
            return false
        }
        requesting = true
        return true
    }

    /// Closes the prompt and returns how many notifications were waiting.
    public mutating func finish() -> Int {
        let count = waiting
        waiting = 0
        requesting = false
        return count
    }
}

public protocol LowBatteryNotifying: Sendable {
    /// `deviceID` is part of the notification identifier (`lowbattery.<id>.<level>`).
    func notify(deviceID: String, deviceName: String, percentage: Int, level: Int)
}

public struct SilentLowBatteryNotifier: LowBatteryNotifying {
    public init() {}

    public func notify(deviceID: String, deviceName: String, percentage: Int, level: Int) {}
}
