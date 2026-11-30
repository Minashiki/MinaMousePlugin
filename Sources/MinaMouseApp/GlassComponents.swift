import AppKit
import MinaMouseAppModel
import MinaMouseCore
import SwiftUI

// Shared Liquid Glass building blocks for the menu bar panel and the main window.
// Only system colors and SF Symbols; light and dark appearance come from the system.

enum Palette {
    static func battery(_ band: BatteryBand) -> Color {
        switch band {
        case .green: return .green
        // The 15–30% band is named yellow in the model; it is drawn orange
        // because yellow is hard to read in light mode (user's choice, 2026-11-30).
        case .yellow: return .orange
        case .red: return .red
        case .none: return .secondary
        }
    }

    static func presence(_ link: DeviceLinkState) -> Color {
        switch link {
        case .online: return .green
        case .sleeping: return .orange
        case .offline: return .secondary
        }
    }
}

/// Rounded figures used for every large number.
extension Font {
    static func figure(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// Two soft, low-opacity color fields behind the content so the glass has
/// something to refract. They follow the battery color and the accent color.
struct AmbientBackground: View {
    var tint: Color
    var scale: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            let size = max(proxy.size.width, proxy.size.height) * 0.6 * scale
            ZStack {
                Circle()
                    .fill(tint.opacity(0.22))
                    .frame(width: size, height: size)
                    .blur(radius: size * 0.32)
                    .offset(x: -proxy.size.width * 0.28, y: -proxy.size.height * 0.30)
                Circle()
                    .fill(Color.accentColor.opacity(0.18))
                    .frame(width: size, height: size)
                    .blur(radius: size * 0.36)
                    .offset(x: proxy.size.width * 0.30, y: proxy.size.height * 0.32)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
        .animation(.smooth(duration: 0.8), value: tint)
    }
}

/// A rounded glass platter that groups related content.
struct GlassTile<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 16
    /// Stretch the glass to the height offered, so tiles side by side in a
    /// `fixedSize(vertical:)` row come out the same height.
    var fillsHeight = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}

/// Device glyph inside a tinted glass circle.
struct DeviceGlyph: View {
    var link: DeviceLinkState
    var diameter: CGFloat

    var body: some View {
        Image(systemName: link == .online ? "computermouse.fill" : "computermouse")
            .font(.system(size: diameter * 0.42, weight: .medium))
            .foregroundStyle(link == .online ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: diameter, height: diameter)
            .glassEffect(
                .regular.tint(link == .online ? Color.accentColor.opacity(0.18) : nil),
                in: .circle
            )
    }
}

/// "● 在线" capsule.
struct PresenceCapsule: View {
    var link: DeviceLinkState

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Palette.presence(link))
                .frame(width: 7, height: 7)
            Text(DeviceCopy.presence(link))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Circular battery gauge with rounded caps and the percentage in the middle.
struct BatteryRing: View {
    var percentage: Int?
    var band: BatteryBand
    var charging: Bool
    var diameter: CGFloat
    var lineWidth: CGFloat

    private var fraction: Double {
        Double(min(max(percentage ?? 0, 0), 100)) / 100
    }

    var body: some View {
        let color = Palette.battery(band)
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.35), radius: lineWidth * 0.6)
            VStack(spacing: 0) {
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: diameter * 0.13, weight: .bold))
                        .foregroundStyle(color)
                }
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(percentage.map(String.init) ?? "—")
                        .font(.figure(diameter * 0.27))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if percentage != nil {
                        Text("%")
                            .font(.figure(diameter * 0.13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(.smooth(duration: 0.6), value: percentage)
    }
}

/// Five glass capsules inside one glass container. The selected one is tinted,
/// and the tint animates when the selection changes (the capsules themselves
/// do not move). Tapping the selected capsule does nothing, so it never
/// triggers a device call.
struct DPISlotPicker: View {
    var selection: Int?
    var enabled: Bool
    var tooltips: [String]
    var height: CGFloat = 30
    var onSelect: (Int) -> Void

    @Namespace private var glassNamespace

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(0..<5, id: \.self) { index in
                    let selected = index == selection
                    Button {
                        guard !selected else { return }
                        onSelect(index)
                    } label: {
                        Text("\(index + 1)")
                            .font(.figure(14))
                            .monospacedDigit()
                            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                            .frame(maxWidth: .infinity, minHeight: height)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        selected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                        in: .capsule
                    )
                    .glassEffectID(index, in: glassNamespace)
                    .help(index < tooltips.count ? tooltips[index] : "档位 \(index + 1)")
                }
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .animation(.bouncy(duration: 0.35), value: selection)
    }
}

/// Small caption with an SF Symbol, used as a tile heading.
struct TileHeading: View {
    var title: String
    var systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
    }
}

extension MouseStore {
    /// Devices the panel and the main window show. Without a receiver there is
    /// nothing to talk to, so the empty state replaces the offline cards; with
    /// a receiver, a mouse that is off still shows as 离线.
    var visibleDevices: [TrackedDevice] {
        receiverPresent ? devices : []
    }
}

extension TrackedDevice {
    var isCharging: Bool { link == .online && DeviceCopy.isCharging(battery?.charging) }
    var batteryBand: BatteryBand {
        BatteryAppearance.band(percentage: battery?.percentage, charging: isCharging)
    }
    var displayName: String { modelName ?? "鼠标" }
}

