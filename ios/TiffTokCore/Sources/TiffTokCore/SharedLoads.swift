import Foundation

/// Runs at most one load per key and lets every caller wait on it (task 28).
///
/// The episode screen's Clips and Full episode both need the same original video, and before
/// this each screen opened it on its own: switching tabs cancelled one download and started
/// another from 0%. Here a caller joins the load already running for its key, and cancelling a
/// caller only ends its own wait: the load keeps going for the others and for the file cache.
/// `restart` (Try again) cancels the running load and starts a fresh one; callers waiting on the
/// old one move to the new one.
public final class SharedLoads<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    public typealias Progress = @Sendable (Double) -> Void
    public typealias Loader = @Sendable (Key, @escaping Progress) async throws -> Value

    private struct Waiter {
        let continuation: CheckedContinuation<Value, Error>
        let progress: Progress?
    }

    private final class Load {
        let generation: Int
        var task: Task<Void, Never>?
        var waiters: [Int: Waiter] = [:]
        /// The newest progress report, so a caller that joins late starts from it.
        var latest: Double?
        init(generation: Int) { self.generation = generation }
    }

    private let lock = NSLock()
    private let loader: Loader
    private var loads: [Key: Load] = [:]
    private var nextWaiter = 0
    private var nextGeneration = 0

    public init(loader: @escaping Loader) {
        self.loader = loader
    }

    /// Joins the load for `key`, starting it if none is running. `progress` (0...1, any thread)
    /// gets the load's reports while this caller waits.
    public func value(for key: Key, progress: Progress? = nil) async throws -> Value {
        lock.lock()
        nextWaiter += 1
        let id = nextWaiter
        lock.unlock()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Value, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                let load = loads[key] ?? start(key)
                load.waiters[id] = Waiter(continuation: cont, progress: progress)
                let latest = load.latest
                lock.unlock()
                if let latest { progress?(latest) }
            }
        } onCancel: {
            drop(id, key: key)
        }
    }

    /// Cancels the running load for `key` and starts a new one for the callers still waiting.
    /// Does nothing when no load is running.
    public func restart(_ key: Key) {
        lock.lock()
        guard let old = loads[key] else {
            lock.unlock()
            return
        }
        loads[key] = nil
        let fresh = start(key)
        fresh.waiters = old.waiters
        old.waiters = [:]
        lock.unlock()
        old.task?.cancel()
    }

    /// True while a load for `key` runs.
    public func isRunning(_ key: Key) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return loads[key] != nil
    }

    /// Starts a load. Call with the lock held.
    private func start(_ key: Key) -> Load {
        nextGeneration += 1
        let load = Load(generation: nextGeneration)
        let generation = load.generation
        let loader = self.loader
        load.task = Task { [weak self] in
            let result: Result<Value, Error>
            do {
                let value = try await loader(key) { [weak self] p in
                    self?.report(p, key: key, generation: generation)
                }
                result = .success(value)
            } catch {
                result = .failure(error)
            }
            self?.finish(key: key, generation: generation, result: result)
        }
        loads[key] = load
        return load
    }

    private func report(_ value: Double, key: Key, generation: Int) {
        lock.lock()
        guard let load = loads[key], load.generation == generation else {
            lock.unlock()
            return
        }
        load.latest = value
        let listeners = load.waiters.values.compactMap(\.progress)
        lock.unlock()
        for listener in listeners { listener(value) }
    }

    private func finish(key: Key, generation: Int, result: Result<Value, Error>) {
        lock.lock()
        // A restarted load's old run finishes here too: its waiters already moved on.
        guard let load = loads[key], load.generation == generation else {
            lock.unlock()
            return
        }
        loads[key] = nil
        let waiters = Array(load.waiters.values)
        load.waiters = [:]
        lock.unlock()
        for waiter in waiters { waiter.continuation.resume(with: result) }
    }

    private func drop(_ id: Int, key: Key) {
        lock.lock()
        let waiter = loads[key]?.waiters.removeValue(forKey: id)
        lock.unlock()
        waiter?.continuation.resume(throwing: CancellationError())
    }
}
