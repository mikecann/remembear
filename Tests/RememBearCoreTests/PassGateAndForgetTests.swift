import XCTest
@testable import RememBearCore

final class PassGateAndForgetTests: XCTestCase {
    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    func ten(_ s: String) -> TimeWindow { TimeWindow.containing(date(s), .tenMinutes) }

    // 1 Dec 2026: after an outage each catch-up pass took about 2.5 minutes,
    // every minute's kick queued another full pass, and a Forget the Last Hour
    // would have waited behind about 40 of them.
    func testKicksDuringAPassAddUpToOneMorePass() {
        var gate = PassGate()
        XCTAssertTrue(gate.kick())
        // Three kicks while that pass runs start nothing...
        XCTAssertFalse(gate.kick())
        XCTAssertFalse(gate.kick())
        XCTAssertFalse(gate.kick())
        // ...but the catch-up still carries straight on, once.
        XCTAssertTrue(gate.passEnded())
        XCTAssertFalse(gate.passEnded())
        // Idle again: the next kick starts a pass.
        XCTAssertTrue(gate.kick())
    }

    func testAPassWithNoKicksMeanwhileIsTheLast() {
        var gate = PassGate()
        XCTAssertTrue(gate.kick())
        XCTAssertFalse(gate.passEnded())
        XCTAssertTrue(gate.kick())
        XCTAssertFalse(gate.kick())
        XCTAssertTrue(gate.passEnded())
        XCTAssertFalse(gate.passEnded())
    }

    // Forget can run a pass after the click; what was recorded after the
    // click is kept.
    func testForgetClearsTheHourUpToTheClickOnly() {
        let cut = ForgetCut(last: 3600, now: date("2026-12-01T01:35:00Z"))
        XCTAssertFalse(cut.overlaps(ten("2026-12-01T00:25:00Z")))  // ended 00:30, before the hour
        XCTAssertTrue(cut.overlaps(ten("2026-12-01T00:35:00Z")))   // 00:30 to 00:40
        XCTAssertTrue(cut.overlaps(ten("2026-12-01T01:35:00Z")))   // the window clicked in
        XCTAssertFalse(cut.overlaps(ten("2026-12-01T01:45:00Z")))  // recorded after the click
        XCTAssertTrue(cut.overlaps(TimeWindow.containing(date("2026-12-01T01:00:00Z"), .sixHours)))
        XCTAssertFalse(cut.overlaps(TimeWindow.containing(date("2026-12-01T07:00:00Z"), .sixHours)))
    }

    // A capture still being embedded when Forget ran (the embedder takes
    // about 7 s to start) mustn't be written back to search.sqlite.
    func testForgetCoversCapturesInsideTheHour() {
        let cut = ForgetCut(last: 3600, now: date("2026-12-01T01:35:00Z"))
        XCTAssertTrue(cut.covers(date("2026-12-01T01:34:55Z")))
        XCTAssertTrue(cut.covers(date("2026-12-01T00:35:00Z")))
        XCTAssertFalse(cut.covers(date("2026-12-01T00:34:59Z")))
        XCTAssertFalse(cut.covers(date("2026-12-01T01:35:01Z")))
    }
}
