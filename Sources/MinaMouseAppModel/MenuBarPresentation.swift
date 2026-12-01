import Foundation
import MinaMouseCore

public enum BatteryBand: String, Sendable, Equatable {
    case green
    case yellow
    case red
    case none
}

public struct MenuBarInput: Sendable, Equatable {
    public var link: DeviceLinkState
    public var percentage: Int?
    public var charging: Bool

    public init(link: DeviceLinkState, percentage: Int?, charging: Bool) {
        self.link = link
        self.percentage = percentage
        self.charging = charging
    }
}

public struct MenuBarModel: Sendable, Equatable {
    public var iconName: String
    public var percentageText: String?
    public var showsChargingBolt: Bool
    public var showsLowBatteryMark: Bool
    public var batteryBand: BatteryBand

    public init(
        iconName: String,
        percentageText: String?,
        showsChargingBolt: Bool,
        showsLowBatteryMark: Bool,
        batteryBand: BatteryBand
    ) {
        self.iconName = iconName
        self.percentageText = percentageText
        self.showsChargingBolt = showsChargingBolt
        self.showsLowBatteryMark = showsLowBatteryMark
        self.batteryBand = batteryBand
    }
}

public enum BatteryAppearance {
    /// Charging is always green. Otherwise >30 green, 15...30 yellow, ≤15 red.
    public static func band(percentage: Int?, charging: Bool) -> BatteryBand {
        if charging {
            return .green
        }
        guard let percentage else { return .none }
        if percentage <= 15 { return .red }
        if percentage <= 30 { return .yellow }
        return .green
    }

    public static func menuBar(_ input: MenuBarInput?) -> MenuBarModel {
        guard let input else {
            return MenuBarModel(
                iconName: "computermouse",
                percentageText: nil,
                showsChargingBolt: false,
                showsLowBatteryMark: false,
                batteryBand: .none
            )
        }
        let text = input.percentage.map { "\($0)%" }
        let online = input.link == .online
        let charging = online && input.charging && input.percentage != nil
        return MenuBarModel(
            iconName: online ? "computermouse.fill" : "computermouse",
            percentageText: input.link == .offline ? nil : text,
            showsChargingBolt: charging,
            showsLowBatteryMark: input.link != .offline && (input.percentage ?? 101) <= 15 && input.percentage != nil,
            batteryBand: band(percentage: input.percentage, charging: charging)
        )
    }
}

public enum DPISnapping {
    /// Shared by the Razer slider and the Logitech host slider.
    public static let sliderCeiling = 6_400

    public static func bounds(_ ranges: [DPIRangeSegment]) -> ClosedRange<Int>? {
        guard let lower = ranges.map(\.start).min(), let upper = ranges.map(\.end).max(), lower <= upper else {
            return nil
        }
        return lower...upper
    }

    /// Slider range: the device minimum through `min(device maximum, sliderCeiling)`,
    /// landed on a legal step and never above the ceiling.
    public static func sliderBounds(_ ranges: [DPIRangeSegment]) -> ClosedRange<Int>? {
        guard let lower = ranges.map(\.start).min(),
              let deviceUpper = ranges.map(\.end).max(),
              lower <= deviceUpper else {
            return nil
        }
        let cap = min(deviceUpper, sliderCeiling)
        guard let upper = greatestOnStep(atMost: cap, ranges: ranges), lower <= upper else {
            return nil
        }
        return lower...upper
    }

    /// Thumb position. A DPI above the slider ceiling stays at the right end.
    /// This does not change the value the label and the text field show.
    public static func sliderPosition(_ value: Int, ranges: [DPIRangeSegment]) -> Int {
        guard let bounds = sliderBounds(ranges) else { return value }
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    private static func greatestOnStep(atMost cap: Int, ranges: [DPIRangeSegment]) -> Int? {
        var best: Int?
        for segment in ranges {
            if cap < segment.start { continue }
            let candidate: Int
            if segment.step <= 0 || segment.start == segment.end {
                candidate = segment.start
            } else if cap >= segment.end {
                let span = segment.end - segment.start
                candidate = segment.start + (span / segment.step) * segment.step
            } else {
                let steps = (cap - segment.start) / segment.step
                candidate = segment.start + steps * segment.step
            }
            if candidate <= cap, best == nil || candidate > best! {
                best = candidate
            }
        }
        return best
    }

    /// Nearest legal value. A step of 0 is a single point. Ties round away from zero.
    public static func snap(_ value: Int, ranges: [DPIRangeSegment]) -> Int {
        var best: (point: Int, distance: Int)?
        for segment in ranges {
            let point = snapped(value, segment: segment)
            let distance = abs(point - value)
            if best == nil || distance < best!.distance {
                best = (point, distance)
            }
        }
        return best?.point ?? value
    }

    private static func snapped(_ value: Int, segment: DPIRangeSegment) -> Int {
        if segment.step <= 0 || segment.start == segment.end {
            return segment.start
        }
        if value <= segment.start { return segment.start }
        if value >= segment.end {
            let span = segment.end - segment.start
            let aligned = segment.start + (span / segment.step) * segment.step
            return aligned
        }
        let steps = (Double(value - segment.start) / Double(segment.step)).rounded()
        var snapped = segment.start + Int(steps) * segment.step
        if snapped > segment.end { snapped = segment.end }
        if snapped < segment.start { snapped = segment.start }
        return snapped
    }
}

public enum DeviceCopy {
    public static func isCharging(_ status: ChargingStatus?) -> Bool {
        switch status {
        case .charging, .slowCharging, .almostFull:
            return true
        default:
            return false
        }
    }

    public static func presence(_ link: DeviceLinkState) -> String {
        switch link {
        case .online: return "在线"
        case .sleeping: return "休眠"
        case .offline: return "离线"
        }
    }

    public static func wirelessWord(_ connection: MouseConnection) -> String {
        switch connection {
        case .receiver: return "无线"
        case .wired: return "有线"
        case .bluetooth: return "蓝牙"
        }
    }

    public static func connectionLabel(_ connection: MouseConnection, vendor: MouseVendor = .logitech) -> String {
        switch (vendor, connection) {
        case (.logitech, .receiver):
            return "Lightspeed 接收器"
        case (.razer, .receiver):
            return "接收器"
        case (_, .wired):
            return "有线"
        case (_, .bluetooth):
            return "蓝牙"
        }
    }

    public static func modeLabel(_ mode: OnboardMode?) -> String {
        switch mode {
        case .onboard: return "板载"
        case .host: return "主机"
        case .other: return "其他"
        case nil: return "未知"
        }
    }

    public static func protocolLabel(_ version: String?, vendor: MouseVendor = .logitech) -> String {
        switch vendor {
        case .logitech:
            guard let version, !version.isEmpty else { return "HID++" }
            return "HID++ \(version)"
        case .razer:
            guard let version, !version.isEmpty else { return "固件" }
            return "固件 \(version)"
        }
    }

    public static func panelSubtitle(manufacturer: String, connection: MouseConnection) -> String {
        "\(manufacturer) · \(wirelessWord(connection))"
    }

    public static func relative(from date: Date, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        return "\(minutes / 60) 小时前"
    }

    public static func batteryLine(
        link: DeviceLinkState,
        charging: ChargingStatus?,
        updatedAt: Date?,
        now: Date
    ) -> String {
        if link == .sleeping {
            if let updatedAt {
                return "休眠中 · \(relative(from: updatedAt, now: now))"
            }
            return "休眠中"
        }
        if link == .offline {
            return "离线"
        }
        switch charging {
        case .discharging: return "放电中"
        case .charging, .slowCharging, .almostFull: return "充电中"
        case .full: return "已充满"
        case .batteryError, .overheating: return "电池异常"
        case .unknown, nil: return "未知"
        }
    }

    public static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    public static func slotHelp(verifiedDPI: Int?, slot: Int) -> String {
        if let verifiedDPI {
            return "\(verifiedDPI) DPI"
        }
        return "档位 \(slot + 1)"
    }

    public static let onboardFooter = "鼠标使用板载配置，可在 5 个档位间切换，设置会保存在鼠标上。"
    public static let hostFooter = "拖动后松开即生效。"
    public static let razerDPIFooter = "临时设置，关机后恢复。"

    public static func stageLine(_ list: DPIStageList) -> String {
        let parts = list.stages.map { stage -> String in
            let value = stage.x == stage.y ? "\(stage.x)" : "\(stage.x)×\(stage.y)"
            if stage.index == list.activeIndex {
                return "\(value)（当前）"
            }
            return value
        }
        return "档位 \(parts.joined(separator: "、"))，只读"
    }
}
