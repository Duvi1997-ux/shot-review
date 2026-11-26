import Foundation
import os

// MARK: - Time limits

/// Waits that never hang the caller: the work may keep running after the time-out, the caller moves on.
enum RenderPCAsync {
    enum Outcome<T: Sendable>: Sendable {
        case value(T)
        case failure(any Error)
        case timedOut
    }

    /// Runs `operation` in its own task and returns whichever comes first, it or the time-out. A late
    /// result is dropped and the operation is cancelled on time-out. Cancelling the caller counts as a time-out.
    static func race<T: Sendable>(
        timeout: Duration,
        _ operation: @escaping @Sendable () async throws -> T
    ) async -> Outcome<T> {
        let once = OnceBox<Outcome<T>>()
        let work = Task.detached {
            do { once.resume(.value(try await operation())) } catch { once.resume(.failure(error)) }
        }
        let timer = Task.detached {
            try? await Task.sleep(for: timeout)
            once.resume(.timedOut)
        }
        let outcome = await withTaskCancellationHandler {
            await once.wait()
        } onCancel: {
            once.resume(.timedOut)
        }
        timer.cancel()
        if case .timedOut = outcome { work.cancel() }
        return outcome
    }

    /// Runs blocking file I/O (SMB can hang when the network drops) on a GCD thread, so no Swift
    /// concurrency thread is ever stuck in it.
    static func blocking<T: Sendable>(
        timeout: Duration,
        _ operation: @escaping @Sendable () throws -> T
    ) async -> Outcome<T> {
        let once = OnceBox<Outcome<T>>()
        DispatchQueue.global(qos: .utility).async {
            do { once.resume(.value(try operation())) } catch { once.resume(.failure(error)) }
        }
        let timer = Task.detached {
            try? await Task.sleep(for: timeout)
            once.resume(.timedOut)
        }
        let outcome = await withTaskCancellationHandler {
            await once.wait()
        } onCancel: {
            once.resume(.timedOut)
        }
        timer.cancel()
        return outcome
    }
}

/// One value, delivered once, to one waiter (who may arrive before or after it).
final class OnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var value: T?
    private var waiter: CheckedContinuation<T, Never>?

    func resume(_ newValue: T) {
        let toResume: CheckedContinuation<T, Never>? = lock.withLock {
            guard value == nil else { return nil }
            value = newValue
            let w = waiter
            waiter = nil
            return w
        }
        toResume?.resume(returning: newValue)
    }

    func wait() async -> T {
        await withCheckedContinuation { continuation in
            let ready: T? = lock.withLock {
                if let value { return value }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

// MARK: - Run control

/// The handle the queue holds: `terminate()` stops the job (cancels it on the PC), `detach()` lets go.
final class RemoteRunControl: RenderRunningProcess, @unchecked Sendable {
    enum Stop { case terminate, detach }

    private let lock = OSAllocatedUnfairLock()
    private var stopRequest: Stop?
    private var packProcess: (any RenderRunningProcess)?
    private var napper: (token: Int, continuation: CheckedContinuation<Void, Never>, nudgeable: Bool)?
    private var nextToken = 0
    /// A nudge that came while nobody was napping: the next nap returns at once.
    private var nudged = false

    var stop: Stop? { lock.withLock { stopRequest } }

    func terminate() { request(.terminate) }
    func detach() { request(.detach) }

    private func request(_ stop: Stop) {
        let (pack, sleeper) = lock.withLock { () -> ((any RenderRunningProcess)?, CheckedContinuation<Void, Never>?) in
            if stopRequest == nil { stopRequest = stop }
            defer { packProcess = nil; napper = nil }
            return (packProcess, napper?.continuation)
        }
        // The pack helper is a local process: letting go of it means stopping it.
        pack?.terminate()
        sleeper?.resume()
    }

    func packStarted(_ process: any RenderRunningProcess) {
        let stopNow = lock.withLock {
            if stopRequest != nil { return true }
            packProcess = process
            return false
        }
        if stopNow { process.terminate() }
    }

    func packEnded() { lock.withLock { packProcess = nil } }

    /// Ends the current nap early (or the next one, when nobody is napping): something changed on the share.
    func nudge() {
        let sleeper: CheckedContinuation<Void, Never>? = lock.withLock {
            guard let napper, napper.nudgeable else {
                nudged = true
                return nil
            }
            self.napper = nil
            return napper.continuation
        }
        sleeper?.resume()
    }

    /// Forgets a nudge that came before now (a pass is starting anyway).
    func clearNudge() { lock.withLock { nudged = false } }

    /// Sleeps for `duration`, or less when the job is stopped (or, when `nudgeable`, nudged) meanwhile.
    func nap(_ duration: Duration, nudgeable: Bool = true) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let token: Int? = lock.withLock {
                guard stopRequest == nil, !(nudgeable && nudged) else {
                    if nudgeable { nudged = false }
                    return nil
                }
                nextToken += 1
                napper = (nextToken, continuation, nudgeable)
                return nextToken
            }
            guard let token else {
                continuation.resume()
                return
            }
            Task.detached { [weak self] in
                try? await Task.sleep(for: duration)
                self?.wake(token)
            }
        }
    }

    private func wake(_ token: Int) {
        let sleeper: CheckedContinuation<Void, Never>? = lock.withLock {
            guard let napper, napper.token == token else { return nil }
            self.napper = nil
            return napper.continuation
        }
        sleeper?.resume()
    }
}
