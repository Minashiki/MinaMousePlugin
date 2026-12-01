import AppKit
import MinaMouseAppModel
import MinaMouseCore
import SwiftUI

struct MainWindowView: View {
    var store: MouseStore
    var loginItems: LoginItemModel

    private var selection: Binding<String?> {
        Binding(
            get: { store.selectedDeviceID },
            set: { store.selectedDeviceID = $0 }
        )
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                Section("设备") {
                    ForEach(store.visibleDevices) { device in
                        sidebarRow(device)
                            .tag(device.id)
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                loginItemBar
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 210, max: 240)
        } detail: {
            // No receiver: empty state, same as the sidebar (see visibleDevices).
            if store.receiverPresent, let device = store.selectedDevice {
                DeviceDetail(store: store, device: device)
            } else {
                ZStack {
                    AmbientBackground(tint: .secondary)
                        .ignoresSafeArea()
                    ContentUnavailableView(
                        "未发现鼠标",
                        systemImage: "computermouse",
                        description: Text("插入接收器或打开鼠标后会自动出现")
                    )
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .help("刷新")
                .disabled(store.isWriting)
            }
        }
        .onAppear {
            loginItems.refresh()
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            for window in NSApp.windows {
                window.isRestorable = false
            }
            Task { await store.refresh() }
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private var loginItemBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(
                "开机时启动",
                isOn: Binding(
                    get: { loginItems.status == .enabled },
                    set: { loginItems.setEnabled($0) }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(loginItems.status == .unavailable)
            if loginItems.status == .requiresApproval {
                Text("需要在「系统设置 → 通用 → 登录项」中允许")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if loginItems.status == .unavailable {
                Text("打包成 app 后可用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = loginItems.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sidebarRow(_ device: TrackedDevice) -> some View {
        HStack(spacing: 8) {
            Label(device.displayName, systemImage: device.link == .online ? "computermouse.fill" : "computermouse")
                .lineLimit(1)
            Spacer(minLength: 4)
            if let percentage = device.battery?.percentage {
                Text("\(percentage)%")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(device.link == .online ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }
}

private struct DeviceDetail: View {
    var store: MouseStore
    var device: TrackedDevice

    var body: some View {
        ZStack {
            AmbientBackground(tint: Palette.battery(device.batteryBand))
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    HStack(alignment: .top, spacing: 16) {
                        batteryTile
                        dpiTile
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    infoTile
                }
                .padding(24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            DeviceGlyph(link: device.link, diameter: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(device.displayName)
                    .font(.figure(26))
                Text(DeviceCopy.panelSubtitle(manufacturer: device.manufacturer, connection: device.connection))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            PresenceCapsule(link: device.link)
        }
        .padding(.horizontal, 4)
    }

    // MARK: Battery

    private var batteryTile: some View {
        GlassTile(cornerRadius: 26, padding: 18, fillsHeight: true) {
            VStack(alignment: .leading, spacing: 14) {
                TileHeading(title: "电量", systemImage: batterySymbol)
                BatteryRing(
                    percentage: device.battery?.percentage,
                    band: device.batteryBand,
                    charging: device.isCharging,
                    diameter: 132,
                    lineWidth: 12
                )
                .frame(maxWidth: .infinity)
                Text(DeviceCopy.batteryLine(
                    link: device.link,
                    charging: device.battery?.charging,
                    updatedAt: device.lastUpdate,
                    now: Date()
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                HStack {
                    if let updated = device.lastUpdate {
                        Text("更新于 \(DeviceCopy.clock(updated))")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button {
                        Task { await store.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .disabled(store.isWriting)
                    .help("刷新")
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var batterySymbol: String {
        if device.isCharging { return "battery.100percent.bolt" }
        switch device.battery?.percentage ?? 0 {
        case 76...: return "battery.100percent"
        case 51...: return "battery.75percent"
        case 26...: return "battery.50percent"
        case 11...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    // MARK: DPI

    private var dpiTile: some View {
        GlassTile(cornerRadius: 26, padding: 18, fillsHeight: true) {
            VStack(alignment: .leading, spacing: 14) {
                TileHeading(title: "灵敏度", systemImage: "cursorarrow.motionlines")
                VStack(spacing: 2) {
                    Text(device.currentDPI.map(String.init) ?? "—")
                        .font(.figure(56))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.smooth, value: device.currentDPI)
                    Text("DPI")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

                if device.dpiControl == .slots {
                    DPISlotPicker(
                        selection: device.dpiIndex.map { Int($0.index) },
                        enabled: !store.isWriting && device.link == .online,
                        tooltips: (0..<5).map { store.slotHelp(deviceID: device.id, slot: $0) },
                        height: 34
                    ) { index in
                        Task { await store.selectDPISlot(index, deviceID: device.id) }
                    }
                } else if device.dpiControl == .slider,
                          let ranges = device.dpi?.rangesX,
                          let bounds = DPISnapping.sliderBounds(ranges),
                          bounds.lowerBound < bounds.upperBound {
                    HostDPIControl(
                        store: store,
                        deviceID: device.id,
                        ranges: ranges,
                        bounds: bounds,
                        enabled: !store.isWriting && device.link == .online
                    ) { value in
                        Task { await store.setDPI(value, deviceID: device.id) }
                    }
                    .id(device.id)
                    if let stages = device.dpiStages, !stages.stages.isEmpty {
                        Text(DeviceCopy.stageLine(stages))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)
                footnote
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var footnote: some View {
        if let error = device.lastError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if let footer = modeFooter {
            Text(footer)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The footer explains the control above it, so there is none while the
    /// mode is unknown and no control is shown.
    private var modeFooter: String? {
        if device.vendor == .razer {
            return device.dpiControl == .slider ? DeviceCopy.razerDPIFooter : nil
        }
        switch device.mode {
        case .onboard: return DeviceCopy.onboardFooter
        case .host: return DeviceCopy.hostFooter
        default: return nil
        }
    }

    // MARK: Info

    private var infoTile: some View {
        GlassTile(cornerRadius: 26, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                TileHeading(title: "设备信息", systemImage: "info.circle")
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                    infoRow("连接", DeviceCopy.connectionLabel(device.connection, vendor: device.vendor))
                    Divider()
                    infoRow("协议", DeviceCopy.protocolLabel(device.protocolVersion, vendor: device.vendor))
                    if device.vendor != .razer {
                        Divider()
                        infoRow("模式", DeviceCopy.modeLabel(device.mode))
                    }
                    Divider()
                    GridRow {
                        Text("设备 ID")
                            .foregroundStyle(.secondary)
                        Text(device.id)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
        }
    }
}

private struct HostDPIControl: View {
    var store: MouseStore
    var deviceID: String
    var ranges: [DPIRangeSegment]
    var bounds: ClosedRange<Int>
    var enabled: Bool
    var onCommit: (Int) -> Void

    /// What is typed in the field. `@State` is a macro the CLT toolchain cannot
    /// expand, so the State is stored directly and used through `wrappedValue`.
    private let typed = State(initialValue: "")
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let shown = store.displayedDPI(deviceID: deviceID, fallback: bounds.lowerBound)
        HStack(spacing: 12) {
            Slider(
                value: Binding(
                    get: { Double(DPISnapping.sliderPosition(shown, ranges: ranges)) },
                    set: { newValue in
                        store.updateDPIDraft(
                            deviceID: deviceID,
                            value: Int(newValue.rounded()),
                            ranges: ranges
                        )
                    }
                ),
                in: Double(bounds.lowerBound)...Double(bounds.upperBound),
                onEditingChanged: { editing in
                    if editing {
                        store.beginDPIDrag(deviceID: deviceID)
                    } else if let value = store.endDPIDrag(deviceID: deviceID) {
                        onCommit(value)
                    }
                }
            )
            .disabled(!enabled)
            // A plain string draft: while the field has focus it shows what is
            // typed, and polling does not overwrite it. Leaving the field never
            // writes; only Return does, with the value read at that moment.
            TextField(
                "DPI",
                text: Binding(
                    get: { fieldFocused ? typed.wrappedValue : String(shown) },
                    set: { typed.wrappedValue = $0 }
                )
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 72)
            .focused($fieldFocused)
            .onChange(of: fieldFocused) { _, focused in
                if focused {
                    typed.wrappedValue = String(store.displayedDPI(deviceID: deviceID, fallback: bounds.lowerBound))
                    store.beginDPIDrag(deviceID: deviceID)
                } else {
                    _ = store.endDPIDrag(deviceID: deviceID)
                }
            }
            .onSubmit(commitTyped)
            .disabled(!enabled)
        }
        .onDisappear {
            _ = store.endDPIDrag(deviceID: deviceID)
        }
    }

    private func commitTyped() {
        guard let value = Int(typed.wrappedValue.filter(\.isNumber)) else { return }
        let snapped = DPISnapping.snap(value, ranges: ranges)
        typed.wrappedValue = String(snapped)
        store.updateDPIDraft(deviceID: deviceID, value: snapped, ranges: ranges)
        _ = store.endDPIDrag(deviceID: deviceID)
        onCommit(snapped)
    }
}
