import XCTest
@testable import RememBearCore

final class ClaudeReplyTests: XCTestCase {
    func failure(out: String, err: String = "", status: Int32 = 0) -> ClaudeReply.Failure? {
        do {
            _ = try ClaudeReply.result(out: Data(out.utf8), err: Data(err.utf8), status: status)
            return nil
        } catch {
            return error as? ClaudeReply.Failure
        }
    }

    func testAReplyGivesItsResult() throws {
        let out = #"{"type":"result","subtype":"success","is_error":false,"result":"title: Mortgage"}"#
        XCTAssertEqual(try ClaudeReply.result(out: Data(out.utf8), err: Data(), status: 0), "title: Mortgage")
    }

    // Killed at the 300 s timeout after writing part of its JSON: stdout can
    // be the summary itself, and remembear.log keeps no activity content.
    func testAFailedRunLogsNoneOfClaudesOutput() throws {
        let f = try XCTUnwrap(failure(out: #"{"type":"result","result":"title: Reviewing a mortgage offer"#, err: "warning: slow network", status: 15))
        XCTAssertTrue(f.description.contains("mortgage"))  // still there for the menu's tooltip
        XCTAssertFalse(f.logged.contains("mortgage"))
        XCTAssertTrue(f.logged.contains("15"))
        XCTAssertTrue(f.logged.contains("warning: slow network"))
    }

    // An error reply's text comes from stdout too: the log says what kind of
    // problem it was, in fixed words.
    func testAnErrorReplyLogsOnlyWhatKindItWas() throws {
        let auth = try XCTUnwrap(failure(out: #"{"type":"result","subtype":"success","is_error":true,"result":"Failed to authenticate. API Error: 401 while writing: Reviewing a mortgage offer"}"#))
        XCTAssertTrue(ClaudeLogins.isLoginProblem(auth.description))
        XCTAssertEqual(auth.logged, "claude error: failed to authenticate")

        let busy = try XCTUnwrap(failure(out: #"{"type":"result","subtype":"success","is_error":true,"result":"API Error: 529 Overloaded while writing: Reviewing a mortgage offer"}"#))
        XCTAssertFalse(ClaudeLogins.isLoginProblem(busy.description))
        XCTAssertEqual(busy.logged, "claude error: API Error: 529")

        let other = try XCTUnwrap(failure(out: #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Reviewing a mortgage offer"}"#))
        XCTAssertEqual(other.logged, "claude error: error_during_execution")
    }

    func testAnErrorReplyThatSaysSuccessLogsAsUnknown() throws {
        let odd = try XCTUnwrap(failure(out: #"{"type":"result","subtype":"success","is_error":true,"result":"Prompt is too long"}"#))
        XCTAssertEqual(odd.logged, "claude error: unknown")
    }

    // The year-long token a call ran on never reaches the log or the menu,
    // even if something prints it.
    func testHidesTheTokenFromAFailure() throws {
        let token = "sk-ant-oat01-" + String(repeating: "z", count: 48)
        let failed: ClaudeReply.Failure? = {
            do { _ = try ClaudeReply.result(out: Data("partial \(token)".utf8), err: Data("+ export T=\(token)".utf8), status: 1, hiding: token); return nil }
            catch { return error as? ClaudeReply.Failure }
        }()
        let f = try XCTUnwrap(failed)
        XCTAssertFalse(f.description.contains("zzzz"))
        XCTAssertFalse(f.logged.contains("zzzz"))
        XCTAssertTrue(f.logged.contains("[token]"))
        // Escaped in JSON, it only shows once decoded.
        let escaped = token.replacingOccurrences(of: "sk-ant-", with: #"sk\u002dant-"#)
        let reply: ClaudeReply.Failure? = {
            do { _ = try ClaudeReply.result(out: Data(#"{"is_error":true,"subtype":"\#(escaped)"}"#.utf8), err: Data(), status: 1, hiding: token); return nil }
            catch { return error as? ClaudeReply.Failure }
        }()
        let r = try XCTUnwrap(reply)
        XCTAssertFalse(r.description.contains("zzzz"))
        XCTAssertFalse(r.logged.contains("zzzz"))
    }
}
