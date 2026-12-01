import AppKit
import MinaMouseAppModel
import MinaMouseCore
import SwiftUI

struct MenuBarPanel: View {
    var store: MouseStore

    private var ambientTint: Color {
        store.visibleDevices.first.map { Palette.battery($0.batteryBand) } ?? .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.visibleDevices.isEmpty {
                emptyState
            } else {
                ForEach(store.visibleDevices) { device in
                    DevicePanelCard(store: store, device: device) {
                        openMain(selecting: device.id)
                    }
                }
            }
            footer
        }
        .padding(14)
        .frame(width: 320)
        // Ideal height only: the panel window is sized from this view, and the
        // Spacers in the tiles would otherwise take any height they are offered.
        .fixedSize(horizontal: false, vertical: true)
        .background {
            // Our own panel surface: ambient color fields under a clear Liquid
            // Glass sheet, with a light veil so text stays readable.
            ZStack {
                AmbientBackground(tint: ambientTint, scale: 0.9)
                Rectangle()
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.28))
            }
            .glassEffect(.clear, in: .rect(cornerRadius: 26))
        }
        .clipShape(.rect(cornerRadius: 26))
    }

    private var emptyState: some View {
        GlassTile(cornerRadius: 22, padding: 22) {
            VStack(spacing: 10) {
                Image(systemName: "computermouse")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary)
                Text("未发现鼠标")
                    .font(.headline)
                Text("插入接收器或打开鼠标")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var footer: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    openMain(selecting: nil)
                } label: {
                    Label("打开 MinaMouse", systemImage: "macwindow")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .keyboardShortcut("o", modifiers: .command)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .frame(width: 20)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .keyboardShortcut("q", modifiers: .command)
                .help("退出 MinaMouse")
            }
        }
    }

    private func openMain(selecting id: String?) {
        if let id {
            store.select(id)
        }
        MinaMouseDelegate.shared?.requestOpenMain()
    }
}

/// One device in the menu bar panel: header, battery and DPI tiles, slot picker.
private struct DevicePanelCard: View {
    var store: MouseStore
    var device: TrackedDevice
    var onAdjust: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            // Equal-height tiles: the row takes its ideal height and both tiles
            // stretch to it (same as the main window).
            HStack(spacing: 10) {
                batteryTile
                dpiTile
            }
            .fixedSize(horizontal: false, vertical: true)
            if device.dpiControl == .slots {
                DPISlotPicker(
                    selection: device.dpiIndex.map { Int($0.index) },
                    enabled: !store.isWriting && device.link == .online,
                    tooltips: (0..<5).map { store.slotHelp(deviceID: device.id, slot: $0) },
                    height: 30
                ) { index in
                    Task { await store.selectDPISlot(index, deviceID: device.id) }
                }
            } else if device.dpiControl == .slider {
                Button("调整 DPI…", action: onAdjust)
                    .buttonStyle(.glass)
                    .frame(maxWidth: .infinity)
                if device.vendor == .razer {
                    Text(DeviceCopy.razerDPIFooter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = device.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            DeviceGlyph(link: device.link, diameter: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(DeviceCopy.panelSubtitle(manufacturer: device.manufacturer, connection: device.connection))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            PresenceCapsule(link: device.link)
        }
    }

    private var batteryTile: some View {
        GlassTile(cornerRadius: 20, padding: 12, fillsHeight: true) {
            VStack(spacing: 8) {
                BatteryRing(
                    percentage: device.battery?.percentage,
                    band: device.batteryBand,
                    charging: device.isCharging,
                    diameter: 68,
                    lineWidth: 7
                )
                Text(DeviceCopy.batteryLine(
                    link: device.link,
                    charging: device.battery?.charging,
                    updatedAt: device.lastUpdate,
                    now: Date()
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var dpiTile: some View {
        GlassTile(cornerRadius: 20, padding: 12, fillsHeight: true) {
            VStack(spacing: 4) {
                Spacer(minLength: 0)
                Text(device.currentDPI.map(String.init) ?? "—")
                    .font(.figure(30))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.smooth, value: device.currentDPI)
                Text("DPI")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(slotCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 96)
        }
    }

    private var slotCaption: String {
        if device.vendor == .razer {
            return device.dpiControl == .slider ? "临时设置" : " "
        }
        switch device.mode {
        case .onboard:
            if let index = device.dpiIndex?.index {
                return "档位 \(Int(index) + 1) / 5"
            }
            return "板载模式"
        case .host:
            return "主机模式"
        default:
            return " "
        }
    }
}
