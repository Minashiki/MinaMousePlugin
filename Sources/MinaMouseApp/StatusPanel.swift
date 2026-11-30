import AppKit
import MinaMouseAppModel
import Observation
import SwiftUI

/// Menu bar item plus a borderless, fully transparent panel.
///
/// SwiftUI's `MenuBarExtra` window gets a WindowServer-level material that the
/// app cannot replace (it is not in the window's view or layer tree), so the
/// panel's translucency could not be tuned. This controller owns the window
/// instead: the panel has a clear background and the SwiftUI content draws the
/// whole Liquid Glass surface.
@MainActor
final class StatusPanelController: NSObject, NSWindowDelegate {
    private let store: MouseStore
    private let statusItem: NSStatusItem
    private let panel: GlassPanel
    private let hosting: NSHostingView<MenuBarPanel>
    private var panelTop: CGFloat?
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?

    init(store: MouseStore) {
        self.store = store
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        hosting = NSHostingView(rootView: MenuBarPanel(store: store))
        // Size is set by this controller. Automatic sizing plus safe-area updates
        // on a borderless panel loop forever ("more Update Constraints in Window
        // passes than there are views").
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        panel = GlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()

        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // A plain container is the content view, and the hosting view fills it by
        // autoresizing. If the hosting view were the content view, its constraints
        // would drive the window frame, and frame changes would re-trigger its
        // safe-area update: an endless layout loop that AppKit aborts.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        container.wantsLayer = true
        container.layer?.backgroundColor = .clear
        container.autoresizesSubviews = true
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.contentView = container
        panel.delegate = self

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePanel)
            button.imagePosition = .imageLeading
            button.setAccessibilityTitle("MinaMouse")
        }
        trackMenuBarModel()
        trackPanelSize()
    }

    /// Refits the open panel when the device list changes (a device appears,
    /// disappears or reports an error, or the receiver comes and goes).
    private func trackPanelSize() {
        withObservationTracking {
            _ = store.receiverPresent
            _ = store.devices.map { ($0.id, $0.mode, $0.lastError) }
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refitIfVisible()
                self?.trackPanelSize()
            }
        }
    }

    private func refitIfVisible() {
        guard panel.isVisible, let panelTop else { return }
        let size = contentSize()
        guard abs(size.height - panel.frame.height) > 0.5 || abs(size.width - panel.frame.width) > 0.5 else { return }
        panel.setFrame(NSRect(x: panel.frame.minX, y: panelTop - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    // MARK: Status item label

    /// Re-applies the label whenever `store.menuBarModel` changes.
    private func trackMenuBarModel() {
        let model = withObservationTracking {
            store.menuBarModel
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackMenuBarModel() }
        }
        apply(model)
    }

    private func apply(_ model: MenuBarModel) {
        guard let button = statusItem.button else { return }
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = NSImage(systemSymbolName: model.iconName, accessibilityDescription: "MinaMouse")?
            .withSymbolConfiguration(symbolConfig)
        image?.isTemplate = true
        button.image = image

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let title = NSMutableAttributedString()
        func appendSymbol(_ name: String) {
            let small = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(small) else { return }
            symbol.isTemplate = true
            let attachment = NSTextAttachment()
            attachment.image = symbol
            title.append(NSAttributedString(attachment: attachment))
        }
        if model.percentageText != nil {
            title.append(NSAttributedString(string: " ", attributes: [.font: font]))
        }
        if model.showsChargingBolt {
            appendSymbol("bolt.fill")
        }
        if let text = model.percentageText {
            title.append(NSAttributedString(string: text, attributes: [.font: font]))
        }
        if model.showsLowBatteryMark {
            appendSymbol("exclamationmark")
        }
        button.attributedTitle = title
    }

    // MARK: Panel

    /// Measures with a fresh, off-window hosting controller each time. The
    /// visible hosting view uses autoresizing, so its fittingSize is zero; and a
    /// reused off-window controller reports the size from before the latest
    /// change (one step behind), because its view graph has not updated yet.
    private func contentSize() -> NSSize {
        let measurer = NSHostingController(rootView: MenuBarPanel(store: store))
        let measured = measurer.sizeThatFits(in: NSSize(width: 320, height: 2000))
        return NSSize(width: 320, height: max(ceil(measured.height), 120))
    }

    @objc private func togglePanel() {
        if panel.isVisible {
            closePanel()
        } else {
            showPanel()
        }
    }

    func showPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let size = contentSize()
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        var x = anchor.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let y = anchor.minY - size.height - 6
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panelTop = anchor.minY - 6
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        button.highlight(true)
        installMonitors()
        Task { await store.refresh() }
    }

    func closePanel() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        removeMonitors()
    }

    /// The status item's frame on screen, used to leave clicks on the icon to
    /// `togglePanel`.
    private var statusItemScreenFrame: NSRect {
        guard let button = statusItem.button, let window = button.window else { return .zero }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func installMonitors() {
        removeMonitors()
        // A click on the status item is handled by togglePanel alone, so the
        // monitors skip it. While the panel is open, that click also reaches
        // the global monitor (seen in testing on 2026-11-30); its close ran
        // before the button's action, which then saw a closed panel and
        // reopened it, so the icon could not close the panel.
        let iconFrame = statusItemScreenFrame
        // Clicks in other apps.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let onIcon = iconFrame.contains(NSEvent.mouseLocation)
            Task { @MainActor in
                if !onIcon { self?.closePanel() }
            }
        }
        // Clicks in this app's other windows (the main window). Clicks in the
        // panel stay.
        let panel = self.panel
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let onIcon = iconFrame.contains(NSEvent.mouseLocation)
            let inPanel = event.window === panel
            Task { @MainActor in
                if !onIcon && !inPanel { self?.closePanel() }
            }
            return event
        }
        // Escape closes the panel only when the key event is for the panel, so
        // Escape in the main window still reaches the main window.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53, event.window === panel { // Escape
                Task { @MainActor in self?.closePanel() }
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        for monitor in [outsideClickMonitor, localClickMonitor, keyMonitor] {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        outsideClickMonitor = nil
        localClickMonitor = nil
        keyMonitor = nil
    }

    // MARK: NSWindowDelegate

    /// Any path that closes the panel window also drops the event monitors.
    func windowWillClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
        removeMonitors()
    }
}

/// Borderless panels refuse key status by default; the panel needs it for
/// keyboard shortcuts (⌘O, ⌘Q) and Escape.
final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
