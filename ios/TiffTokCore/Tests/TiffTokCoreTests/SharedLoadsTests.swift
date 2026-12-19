import Foundation
import XCTest
@testable import TiffTokCore

/// A load the test finishes by hand, counting how often it was started.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<String, Error>] = []
    private var progress: [SharedLoads<String, String>.Progress] = []
    private(set) var starts = 0
    private(set) var cancels = 0

    func load(_ key: String, _ progress: @escaping SharedLoads<String, String>.Progress) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                lock.lock()
                starts += 1
                waiting.append(cont)
                self.progress.append(progress)
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            cancels += 1
            let first = waiting.isEmpty ? nil : waiting.removeFirst()
            lock.unlock()
            first?.resume(throwing: CancellationError())
        }
    }

    var started: Int {
        lock.lock()
        defer { lock.unlock() }
        return starts
    }

    var cancelled: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancels
    }

    func report(_ value: Double) {
        lock.lock()
        let last = progress.last
        lock.unlock()
        last?(value)
    }

    func finish(_ value: String) {
        lock.lock()
        let all = waiting
        waiting = []
        lock.unlock()
        for cont in all { cont.resume(returning: value) }
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var all: [Double] { lock.lock(); defer { lock.unlock() }; return values }
}

final class SharedLoadsTests: XCTestCase {
    private func waitUntil(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("timed out", file: file, line: line)
    }

    func testTwoCallersShareOneLoad() async throws {
        let gate = Gate()
        let loads = SharedLoads<String, String> { key, progress in try await gate.load(key, progress) }
        async let a = loads.value(for: "video")
        async let b = loads.value(for: "video")
        await waitUntil { gate.started == 1 }
        try? await Task.sleep(nanoseconds: 20_000_000)
        gate.finish("file")
        let (ra, rb) = try await (a, b)
        XCTAssertEqual(ra, "file")
        XCTAssertEqual(rb, "file")
        XCTAssertEqual(gate.started, 1)
        XCTAssertFalse(loads.isRunning("video"))
    }

    func testLeavingCallerDoesNotStopTheLoad() async throws {
        // Switching tabs: Clips stops waiting, Full episode joins, and the download carries on.
        let gate = Gate()
        let loads = SharedLoads<String, String> { key, progress in try await gate.load(key, progress) }
        let clips = Task { try await loads.value(for: "video") }
        await waitUntil { gate.started == 1 }
        clips.cancel()
        do {
            _ = try await clips.value
            XCTFail("the cancelled caller should stop waiting")
        } catch is CancellationError {}
        XCTAssertEqual(gate.cancelled, 0)
        XCTAssertTrue(loads.isRunning("video"))

        let seen = Box()
        let full = Task { try await loads.value(for: "video") { seen.add($0) } }
        try? await Task.sleep(nanoseconds: 20_000_000)
        gate.report(0.4)
        await waitUntil { seen.all.contains(0.4) }
        gate.finish("file")
        let result = try await full.value
        XCTAssertEqual(result, "file")
        XCTAssertEqual(gate.started, 1)
    }

    func testLateCallerGetsTheLatestProgressAtOnce() async throws {
        let gate = Gate()
        let loads = SharedLoads<String, String> { key, progress in try await gate.load(key, progress) }
        let first = Task { try await loads.value(for: "video") }
        await waitUntil { gate.started == 1 }
        gate.report(0.25)
        let seen = Box()
        let second = Task { try await loads.value(for: "video") { seen.add($0) } }
        await waitUntil { seen.all == [0.25] }
        gate.finish("file")
        _ = try await (first.value, second.value)
    }

    func testRestartMovesWaitersToANewLoad() async throws {
        let gate = Gate()
        let loads = SharedLoads<String, String> { key, progress in try await gate.load(key, progress) }
        let a = Task { try await loads.value(for: "video") }
        let b = Task { try await loads.value(for: "video") }
        await waitUntil { gate.started == 1 }
        try? await Task.sleep(nanoseconds: 20_000_000)
        loads.restart("video")
        await waitUntil { gate.started == 2 && gate.cancelled == 1 }
        gate.finish("fresh")
        let (ra, rb) = try await (a.value, b.value)
        XCTAssertEqual(ra, "fresh")
        XCTAssertEqual(rb, "fresh")
    }

    func testFailureReachesEveryCallerAndTheNextCallStartsAgain() async throws {
        struct Boom: Error {}
        let calls = Box()
        let loads = SharedLoads<String, String> { _, _ in
            calls.add(1)
            if calls.all.count == 1 { throw Boom() }
            return "file"
        }
        do {
            _ = try await loads.value(for: "video")
            XCTFail("should throw")
        } catch is Boom {}
        let second = try await loads.value(for: "video")
        XCTAssertEqual(second, "file")
        XCTAssertEqual(calls.all.count, 2)
    }

    func testDifferentKeysLoadSeparately() async throws {
        let loads = SharedLoads<String, String> { key, _ in key.uppercased() }
        async let a = loads.value(for: "a")
        async let b = loads.value(for: "b")
        let (ra, rb) = try await (a, b)
        XCTAssertEqual(ra, "A")
        XCTAssertEqual(rb, "B")
    }
}
