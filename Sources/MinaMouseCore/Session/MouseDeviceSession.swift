import Foundation

/// A vendor session the app can poll, refresh, and write through.
/// `MouseStore` depends on this, not on a Logitech or Razer class.
public protocol MouseDeviceSession: AnyObject, Sendable {
    var snapshots: AsyncStream<SessionSnapshot> { get }
    func start(polling: Bool) async
    func shutdown()
    func refresh() async
    func pollOnce() async
    func currentSnapshot() async -> SessionSnapshot
    func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult
    func setDPI(deviceID: String, value: Int) async throws -> DPISetResult
}

/// Publishes one device list. A vendor whose receiver is unplugged contributes
/// nothing, so unplugging one mouse does not hide the other.
public final class CompositeDeviceSession: MouseDeviceSession, @unchecked Sendable {
    private let children: [any MouseDeviceSession]
    private let updates: AsyncStream<SessionSnapshot>
    private let updateContinuation: AsyncStream<SessionSnapshot>.Continuation
    private let lock = NSLock()
    private var latest: [SessionSnapshot]
    private var listeners: [Task<Void, Never>] = []
    private var started = false
    private var didShutdown = false
    /// False until every child has finished `start()` and filled `latest`.
    private var publishing = false

    public init(children: [any MouseDeviceSession]) {
        self.children = children
        self.latest = Array(
            repeating: SessionSnapshot(devices: [], receiverPresent: false),
            count: children.count
        )
        let pair = AsyncStream<SessionSnapshot>.makeStream()
        self.updates = pair.stream
        self.updateContinuation = pair.continuation
    }

    deinit {
        shutdown()
    }

    public var snapshots: AsyncStream<SessionSnapshot> { updates }

    public func start(polling: Bool = true) async {
        guard beginStart() else { return }
        await withTaskGroup(of: Optional<(Int, SessionSnapshot)>.self) { group in
            for index in children.indices {
                group.addTask { [weak self] in
                    guard let self else { return nil }
                    return await self.startChild(index, polling: polling)
                }
            }
            for await item in group {
                if let (index, snapshot) = item {
                    self.remember(index, snapshot)
                }
            }
        }
        publishInitial()
    }

    private func startChild(_ index: Int, polling: Bool) async -> (Int, SessionSnapshot)? {
        guard continueStarting() else { return nil }
        let child = children[index]
        let stream = child.snapshots
        let task = Task { [weak self] in
            for await snapshot in stream {
                self?.note(index, snapshot)
            }
        }
        guard recordListener(task) else {
            task.cancel()
            return nil
        }
        guard continueStarting() else {
            task.cancel()
            return nil
        }
        await child.start(polling: polling)
        return (index, await child.currentSnapshot())
    }

    /// NSLock is unavailable directly inside an async function.
    private func beginStart() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if started || didShutdown { return false }
        started = true
        return true
    }

    private func continueStarting() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !didShutdown
    }

    /// Returns false when the session is already shut down, and does not keep the task.
    private func recordListener(_ task: Task<Void, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if didShutdown { return false }
        listeners.append(task)
        return true
    }

    public func shutdown() {
        lock.lock()
        if didShutdown {
            lock.unlock()
            return
        }
        didShutdown = true
        let tasks = listeners
        listeners = []
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
        for child in children {
            child.shutdown()
        }
        updateContinuation.finish()
    }

    public func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for child in children {
                group.addTask {
                    await child.refresh()
                }
            }
        }
    }

    public func pollOnce() async {
        await withTaskGroup(of: Void.self) { group in
            for child in children {
                group.addTask {
                    await child.pollOnce()
                }
            }
        }
    }

    public func currentSnapshot() async -> SessionSnapshot {
        var snapshots: [SessionSnapshot] = []
        for child in children {
            snapshots.append(await child.currentSnapshot())
        }
        return Self.merge(snapshots)
    }

    public func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult {
        guard let child = await child(for: deviceID) else {
            throw SessionError.deviceUnavailable
        }
        return try await child.setDPIIndex(deviceID: deviceID, index: index)
    }

    public func setDPI(deviceID: String, value: Int) async throws -> DPISetResult {
        guard let child = await child(for: deviceID) else {
            throw SessionError.deviceUnavailable
        }
        return try await child.setDPI(deviceID: deviceID, value: value)
    }

    private func child(for deviceID: String) async -> (any MouseDeviceSession)? {
        for child in children {
            let snapshot = await child.currentSnapshot()
            if snapshot.devices.contains(where: { $0.id == deviceID }) {
                return child
            }
        }
        return nil
    }

    private func remember(_ index: Int, _ snapshot: SessionSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        guard !didShutdown, index < latest.count else { return }
        latest[index] = snapshot
    }

    private func publishInitial() {
        lock.lock()
        let shutdown = didShutdown
        if !shutdown {
            publishing = true
        }
        let merged = Self.merge(latest)
        lock.unlock()
        if !shutdown {
            updateContinuation.yield(merged)
        }
    }

    private func note(_ index: Int, _ snapshot: SessionSnapshot) {
        lock.lock()
        if didShutdown || index >= latest.count {
            lock.unlock()
            return
        }
        latest[index] = snapshot
        let shouldYield = publishing
        let merged = Self.merge(latest)
        lock.unlock()
        if shouldYield {
            updateContinuation.yield(merged)
        }
    }

    private static func merge(_ snapshots: [SessionSnapshot]) -> SessionSnapshot {
        var devices: [TrackedDevice] = []
        var present = false
        for snapshot in snapshots where snapshot.receiverPresent {
            present = true
            devices.append(contentsOf: snapshot.devices)
        }
        return SessionSnapshot(devices: devices, receiverPresent: present)
    }
}
