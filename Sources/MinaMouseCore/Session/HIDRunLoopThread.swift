import CoreFoundation
import Foundation

public enum HIDRunLoopError: Error, Equatable, Sendable {
    /// `stop()` already ran, so the job was discarded instead of being queued.
    case stopped
}

private final class HIDRunLoopBox: @unchecked Sendable {
    let lock = NSLock()
    var jobs: [() -> Void] = []
    var stopped = false
    var didStop = false
    /// True while the outer `hidRunLoopPerform` is draining `jobs`.
    /// Nested source callbacks on `.defaultMode` must not run another job.
    var isPerforming = false
    var runLoop: CFRunLoop?
    var source: CFRunLoopSource?
    let ready = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
}

private func hidRunLoopPerform(_ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    let box = Unmanaged<HIDRunLoopBox>.fromOpaque(info).takeUnretainedValue()
    box.lock.lock()
    if box.isPerforming {
        box.lock.unlock()
        return
    }
    box.isPerforming = true
    while true {
        if box.jobs.isEmpty {
            box.isPerforming = false
            box.lock.unlock()
            return
        }
        let job = box.jobs.removeFirst()
        box.lock.unlock()
        job()
        box.lock.lock()
    }
}

/// One thread with its own run loop. IOKit HID open, I/O, and hotplug callbacks
/// all run here, so a blocking read never lands on the main thread.
///
/// Jobs are strictly serial. A job may spin `.defaultMode` while it waits for a
/// report; that can deliver IOHID callbacks, but it must not start the next job.
public final class HIDRunLoopThread: @unchecked Sendable {
    private let box = HIDRunLoopBox()
    private var thread: Thread?

    public init() {}

    /// Queues `job` on the HID thread.
    /// Returns false when the thread is already stopped; the job is discarded
    /// and the thread is not started again.
    @discardableResult
    public func enqueue(_ job: @escaping () -> Void) -> Bool {
        box.lock.lock()
        if box.stopped || box.didStop {
            box.lock.unlock()
            return false
        }
        if thread == nil {
            box.lock.unlock()
            ensureStarted()
            box.lock.lock()
            if box.stopped || box.didStop || thread == nil {
                box.lock.unlock()
                return false
            }
        }
        box.jobs.append(job)
        let shouldSignal = !box.isPerforming
        box.lock.unlock()
        if shouldSignal {
            signal()
        }
        return true
    }

    /// Runs `body` on the HID thread.
    ///
    /// Throws `HIDRunLoopError.stopped` when `stop()` has already completed.
    /// The call used to wait forever in that case. Throwing keeps every `T`
    /// free of a made-up default and lets the caller finish immediately.
    public func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let queued = enqueue {
                continuation.resume(returning: body())
            }
            if !queued {
                continuation.resume(throwing: HIDRunLoopError.stopped)
            }
        }
    }

    public func runThrowing<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let queued = enqueue {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            if !queued {
                continuation.resume(throwing: HIDRunLoopError.stopped)
            }
        }
    }

    /// Wakes the thread, lets queued jobs finish, then joins it.
    /// `thread` is cleared under `box.lock` so a concurrent `enqueue` cannot
    /// observe a nil thread and start a replacement.
    public func stop() {
        box.lock.lock()
        if box.didStop || thread == nil {
            box.didStop = true
            box.stopped = true
            thread = nil
            box.lock.unlock()
            return
        }
        box.didStop = true
        box.stopped = true
        thread = nil
        box.lock.unlock()
        signal()
        box.done.wait()
    }

    private func ensureStarted() {
        box.lock.lock()
        if thread != nil || box.stopped || box.didStop {
            box.lock.unlock()
            return
        }
        let box = self.box
        let thread = Thread {
            HIDRunLoopThread.threadMain(box)
        }
        thread.name = "MinaMouse HID"
        thread.qualityOfService = .userInitiated
        self.thread = thread
        box.lock.unlock()
        thread.start()
        box.ready.wait()
    }

    private func signal() {
        box.lock.lock()
        let source = box.source
        let runLoop = box.runLoop
        box.lock.unlock()
        if let source, let runLoop {
            CFRunLoopSourceSignal(source)
            CFRunLoopWakeUp(runLoop)
        }
    }

    private static func threadMain(_ box: HIDRunLoopBox) {
        let runLoop = CFRunLoopGetCurrent()
        var context = CFRunLoopSourceContext()
        context.version = 0
        context.info = Unmanaged.passUnretained(box).toOpaque()
        context.retain = nil
        context.release = nil
        context.copyDescription = nil
        context.equal = nil
        context.hash = nil
        context.schedule = nil
        context.cancel = nil
        context.perform = hidRunLoopPerform
        guard let source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context) else {
            box.ready.signal()
            box.done.signal()
            return
        }
        CFRunLoopAddSource(runLoop, source, .defaultMode)
        box.lock.lock()
        box.runLoop = runLoop
        box.source = source
        box.lock.unlock()
        box.ready.signal()

        while true {
            box.lock.lock()
            let shouldStop = box.stopped && box.jobs.isEmpty
            box.lock.unlock()
            if shouldStop {
                break
            }
            CFRunLoopRunInMode(.defaultMode, 60, true)
        }

        CFRunLoopSourceInvalidate(source)
        box.done.signal()
    }
}
