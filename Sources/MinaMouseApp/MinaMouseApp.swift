import AppKit
import MinaMouseAppModel
import MinaMouseCore
import SwiftUI
@preconcurrency import UserNotifications

struct LaunchOptions {
    /// Keeps the app's own keys in memory (testing). AppKit and SwiftUI still
    /// write their window state to the preferences plist.
    var ephemeralDefaults: Bool

    init(arguments: [String]) {
        ephemeralDefaults = arguments.contains("--ephemeral-defaults")
    }
}

@MainActor
final class MinaMouseDelegate: NSObject, NSApplicationDelegate {
    /// With `@NSApplicationDelegateAdaptor`, `NSApp.delegate` is SwiftUI's own
    /// wrapper, so `NSApp.delegate as? MinaMouseDelegate` is always nil. Views
    /// reach this instance through `shared` instead.
    static weak var shared: MinaMouseDelegate?

    var allowMainWindow = false
    private var statusPanel: StatusPanelController?
    /// Retains the foreground notification delegate. The center only keeps a weak reference.
    private let foregroundNotifications = ForegroundNotificationPresenter()

    override init() {
        super.init()
        MinaMouseDelegate.shared = self
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = foregroundNotifications
        }
        let store = MinaMouseRuntime.store
        let panel = StatusPanelController(store: store)
        statusPanel = panel
        Task { await store.start() }
        Task { @MainActor [weak self] in
            self?.closeUnrequestedWindows()
        }
    }

    /// A menu bar app keeps running when its panel or main window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Stops polling and hotplug and closes the receiver before the process exits.
    func applicationWillTerminate(_ notification: Notification) {
        MinaMouseRuntime.session.shutdown()
    }

    func closeStatusPanel() {
        statusPanel?.closePanel()
    }

    func closeUnrequestedWindows() {
        guard !allowMainWindow else { return }
        for window in NSApp.windows where Self.isMainWindow(window) {
            window.isRestorable = false
            window.close()
        }
        NSApp.setActivationPolicy(.accessory)
    }

    /// Opens the main window from the menu bar panel by triggering the app-menu
    /// command, which holds SwiftUI's `openWindow` (see `OpenMainCommand`).
    func requestOpenMain() {
        allowMainWindow = true
        statusPanel?.closePanel()
        NSApp.setActivationPolicy(.regular)
        if let (menu, index) = Self.findMenuItem(titled: OpenMainCommand.title, in: NSApp.mainMenu) {
            menu.performActionForItem(at: index)
        }
        NSApp.activate()
        for window in NSApp.windows {
            window.isRestorable = false
            if Self.isMainWindow(window) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    private static func findMenuItem(titled title: String, in menu: NSMenu?) -> (NSMenu, Int)? {
        guard let menu else { return nil }
        for (index, item) in menu.items.enumerated() {
            if item.title == title { return (menu, index) }
            if let found = findMenuItem(titled: title, in: item.submenu) { return found }
        }
        return nil
    }

    private static func isMainWindow(_ window: NSWindow) -> Bool {
        window.title == "MinaMouse" || window.identifier?.rawValue == "main"
    }
}

enum MinaMouseRuntime {
    @MainActor static let session = CompositeDeviceSession(children: [
        LogitechDeviceSession(
            supply: IOKitReceiverSupply(),
            hotplug: IOKitLogitechHotplug()
        ),
        RazerDeviceSession(
            supply: IOKitRazerSupply(),
            hotplug: IOKitRazerHotplug()
        ),
    ])

    @MainActor static let store: MouseStore = {
        let options = LaunchOptions(arguments: CommandLine.arguments)
        let defaults: any KeyValueStore = options.ephemeralDefaults
            ? MemoryKeyValueStore()
            : UserDefaultsKeyValueStore()
        return MouseStore(
            session: session,
            defaults: defaults,
            lowBatteryNotifier: SystemLowBatteryNotifier()
        )
    }()

    @MainActor static let loginItems = LoginItemModel(controller: SystemLoginItemController())
}

/// Entry point. `--unregister-login-item` has to run before `NSApplication`
/// exists, so it cannot be the SwiftUI `App` entry.
@main
enum MinaMouseMain {
    static func main() {
        if AppLaunchArguments.requestsLoginItemRemoval(CommandLine.arguments) {
            exit(LoginItemRemoval.unregisterMainApp())
        }
        MinaMouseApp.main()
    }
}

struct MinaMouseApp: App {
    @NSApplicationDelegateAdaptor(MinaMouseDelegate.self) private var delegate
    private var store: MouseStore { MinaMouseRuntime.store }

    var body: some Scene {
        // The menu bar item and its panel are AppKit (StatusPanelController),
        // so the panel surface can be fully transparent glass.
        Window("MinaMouse", id: "main") {
            MainWindowView(store: store, loginItems: MinaMouseRuntime.loginItems)
                .frame(minWidth: 680, minHeight: 560)
                // Translucent window: the desktop shows through a blur, with the
                // ambient color fields from DeviceDetail on top.
                .containerBackground(.ultraThinMaterial, for: .window)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 820, height: 640)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .appInfo) {
                OpenMainCommand()
            }
        }
    }
}

/// "打开 MinaMouse…" in the app menu. It is the one place that holds SwiftUI's
/// `openWindow` while no window is open; the menu bar panel triggers this menu
/// item through `MinaMouseDelegate.requestOpenMain()`.
struct OpenMainCommand: View {
    static let title = "打开 MinaMouse…"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(Self.title) {
            MinaMouseDelegate.shared?.closeStatusPanel()
            MinaMouseDelegate.shared?.allowMainWindow = true
            NSApp.setActivationPolicy(.regular)
            openWindow(id: "main")
            NSApp.activate()
        }
        .keyboardShortcut("o", modifiers: .command)
    }
}
