import XCTest
@testable import RememBearCore

final class EventStoreTests: XCTestCase {
    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    func event(_ s: String) -> RecordedEvent {
        RecordedEvent(kind: .windowChanged, at: date(s), app: "Notes", bundleID: "com.apple.Notes", text: "x")
    }
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    let cut = ForgetCut(last: 3600, now: ISO8601DateFormatter().date(from: "2026-12-01T01:35:00Z")!)
    var clicked: TimeWindow { TimeWindow.containing(date("2026-12-01T01:35:00Z"), .tenMinutes) }

    // Appends still queued when Forget deletes the hour (the file not even
    // created yet, or created empty and not yet written) used to land just
    // after the delete.
    func testAppendsQueuedBeforeTheDeleteAreDeletedToo() throws {
        let queue = DispatchQueue(label: "test.store")
        let store = EventStore(folder: try folder(), queue: queue)
        queue.suspend()
        store.append(event("2026-12-01T01:30:05Z"))
        store.append(event("2026-12-01T01:00:00Z"))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { queue.resume() }
        store.deleteAll(cut)
        XCTAssertEqual(store.read(clicked), [])
        XCTAssertEqual(store.read(TimeWindow.containing(date("2026-12-01T01:00:00Z"), .tenMinutes)), [])
    }

    // A window read can take seconds (Vision on a big window), so one that
    // began before the click can finish after Forget has run.
    func testACaptureFromTheForgottenHourIsntWrittenBack() throws {
        let store = EventStore(folder: try folder())
        store.append(event("2026-12-01T01:30:05Z"))
        store.forget(cut)
        store.deleteAll(cut)
        store.append(event("2026-12-01T01:34:55Z"))  // read before the click, finished after
        store.append(event("2026-12-01T00:20:00Z"))  // before the hour: kept
        store.append(event("2026-12-01T01:35:30Z"))  // after the click: kept
        XCTAssertEqual(store.read(clicked).map(\.at), [date("2026-12-01T01:35:30Z")])
        XCTAssertEqual(store.read(TimeWindow.containing(date("2026-12-01T00:20:00Z"), .tenMinutes)).count, 1)
    }

    // Forget is remembered from the click, before its delete has run.
    func testForgettingDropsCapturesBeforeTheDeleteRuns() throws {
        let store = EventStore(folder: try folder())
        store.forget(cut)
        store.append(event("2026-12-01T01:10:00Z"))
        XCTAssertEqual(store.read(TimeWindow.containing(date("2026-12-01T01:10:00Z"), .tenMinutes)), [])
        XCTAssertTrue(store.segments().isEmpty)
    }
}
