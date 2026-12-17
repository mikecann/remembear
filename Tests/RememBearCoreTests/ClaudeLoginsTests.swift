import XCTest
@testable import RememBearCore

final class ClaudeLoginsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testMainFirstThenFallbacksWithoutDuplicates() {
        let l = ClaudeLogins(main: nil, fallbacks: ["/a", "/b", "/a"])
        XCTAssertEqual(l.candidates(now: now), [nil, "/a", "/b"])
    }

    func testRestingLoginIsSkippedForAnHour() {
        var l = ClaudeLogins(main: nil, fallbacks: ["/a", "/b"])
        l.rest(nil, now: now)
        XCTAssertEqual(l.candidates(now: now), ["/a", "/b"])
        XCTAssertEqual(l.candidates(now: now.addingTimeInterval(ClaudeLogins.backoff + 1)), [nil, "/a", "/b"])
        l.succeeded(nil)
        XCTAssertEqual(l.candidates(now: now), [nil, "/a", "/b"])
    }

    func testAllRestingLaunchesNothing() {
        var l = ClaudeLogins(main: "/m", fallbacks: ["/a"])
        l.rest("/m", now: now)
        l.rest("/a", now: now)
        XCTAssertEqual(l.candidates(now: now), [])
    }

    func testReconfiguringKeepsRests() {
        var l = ClaudeLogins(main: nil, fallbacks: ["/a"])
        l.rest("/a", now: now)
        l.configure(main: nil, fallbacks: ["/a", "/b"])
        XCTAssertEqual(l.candidates(now: now), [nil, "/b"])
    }

    func testRecognisesLoginProblems() {
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: You've hit your weekly limit · resets Nov 18 at 5am (Australia/Perth)"))
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: You've hit your session limit · resets 3pm"))
        XCTAssertTrue(ClaudeLogins.isLoginProblem("Claude AI usage limit reached|1800000000"))
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: API Error: 429 Rate limit reached"))
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: Invalid API key · Please run /login"))
        XCTAssertFalse(ClaudeLogins.isLoginProblem("claude returned no result"))
        XCTAssertFalse(ClaudeLogins.isLoginProblem("claude error: API Error: 529 Overloaded"))
        XCTAssertFalse(ClaudeLogins.isLoginProblem("claude exited 15 without JSON: "))
    }

    func testWorkAccountsAreRefused() {
        XCTAssertFalse(ClaudeLogins.isPersonalAccount(email: "someone@Convex.dev"))
        XCTAssertTrue(ClaudeLogins.isPersonalAccount(email: "someone@gmail.com"))
        XCTAssertFalse(ClaudeLogins.isPersonalAccount(email: nil))
        XCTAssertFalse(ClaudeLogins.isPersonalAccount(email: ""))
    }

    // 14 Nov 2026: Claude Code sign-ins now end after about 28 days, and the
    // default login's "time limit" error didn't move summaries to the other
    // logins, so none were written for 11 days and unsummarised days aged out.
    func testASignInThatHasEndedIsALoginProblem() {
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again, or use `claude setup-token` and set CLAUDE_CODE_OAUTH_TOKEN for unattended jobs"))
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: Failed to authenticate. API Error: 401"))
        XCTAssertTrue(ClaudeLogins.isLoginProblem("claude error: API Error: 401 OAuth token has been revoked"))
        // A request that ran out of time isn't the login's fault.
        XCTAssertFalse(ClaudeLogins.isLoginProblem("claude error: the request reached its time limit"))
    }

    // Threadbear keeps a login's year-long `claude setup-token` token in
    // threadbear-token.json in the login's folder.
    func testReadsAYearLongToken() {
        let good = "sk-ant-oat01-" + String(repeating: "Ab3_-", count: 9)
        XCTAssertEqual(ClaudeLogins.yearToken(Data(#"{"madeAt":"2026-11-17T23:38:54Z","token":"\#(good)"}"#.utf8)), good)
        // Only Threadbear's shape of token counts, as in its findToken.
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"token":"sk-ant-oat01-abc"}"#.utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"token":"\#(good)\n"}"#.utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"token":" \#(good)"}"#.utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"madeAt":"2026-11-17T23:38:54Z"}"#.utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"token":"  "}"#.utf8)))
        // A token broken over lines can't go in a header, and the error that
        // gives wouldn't move summaries to another login.
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"token":"sk-ant-oat01-abc\ndef"}"#.utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(Data(#"{"token":"sk-ant oat01"}"#.utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(Data("not json".utf8)))
        XCTAssertNil(ClaudeLogins.yearToken(nil))
    }

    // Since 16 Dec 2026 Threadbear keeps each login's token in its secrets
    // folder, named by a hash of the login folder, and has moved the old
    // threadbear-token.json files there.
    private func makeLogins() throws -> (root: URL, secrets: URL, mine: String, other: String, work: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("remembear-logins-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let secrets = root.appendingPathComponent("secrets")
        let accounts = root.appendingPathComponent("Accounts")
        for dir in [secrets] + ["claude-1", "claude-2", "claude-3"].map({ accounts.appendingPathComponent($0) }) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return (root, secrets, accounts.appendingPathComponent("claude-1").path,
                accounts.appendingPathComponent("claude-3").path, accounts.appendingPathComponent("claude-2").path)
    }

    private let token1 = "sk-ant-oat01-" + String(repeating: "a", count: 48)
    private let token2 = "sk-ant-oat01-" + String(repeating: "b", count: 48)

    private func tokenFile(_ token: String, madeAt: String? = nil) -> Data {
        var json = ["token": token]
        json["madeAt"] = madeAt
        return try! JSONSerialization.data(withJSONObject: json)
    }

    private func secretFile(_ secrets: URL, for login: String) -> URL {
        secrets.appendingPathComponent("claude-year-\(ClaudeLogins.yearTokenKey(folder: login)!).json")
    }

    func testYearTokenKeyNamesTheFolder() throws {
        let l = try makeLogins()
        let key = try XCTUnwrap(ClaudeLogins.yearTokenKey(folder: l.mine))
        XCTAssertEqual(key.count, 64)
        XCTAssertTrue(key.allSatisfy { "0123456789abcdef".contains($0) })
        // The same folder however it's written; another folder differs.
        XCTAssertEqual(ClaudeLogins.yearTokenKey(folder: l.mine + "/../claude-1/"), key)
        XCTAssertNotEqual(ClaudeLogins.yearTokenKey(folder: l.other), key)
        XCTAssertNil(ClaudeLogins.yearTokenKey(folder: l.root.appendingPathComponent("missing").path))
    }

    // Vectors from Threadbear's formula in Python (claude_token.py), so a
    // change here that would stop matching its file names fails.
    func testYearTokenKeyIsThreadbearsFormula() {
        XCTAssertEqual(ClaudeLogins.yearTokenKey(realPath: "/Users/someone/Library/Application Support/Token Stats/Accounts/claude-1", device: 16777234, inode: 4321987),
                       "a301c68f9258377ea047fc155f74c8cf3496851ab9917533809345e4521e0925")
        // A decomposed accent is composed first (NFC).
        XCTAssertEqual(ClaudeLogins.yearTokenKey(realPath: "/tmp/Cafe\u{301}", device: 1, inode: 2),
                       "03dd2074b8fdc199e939381cca93f0da813632a90b622af9fcab752057c083b1")
    }

    func testOnlyAFullPathGetsAToken() throws {
        let l = try makeLogins()
        try tokenFile(token1).write(to: URL(fileURLWithPath: l.mine).appendingPathComponent(ClaudeLogins.yearTokenFile))
        let cwd = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(l.root.appendingPathComponent("Accounts").path)
        defer { FileManager.default.changeCurrentDirectoryPath(cwd) }
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: "claude-1", secrets: l.secrets, workLogins: [l.work]))
    }

    func testABadTokenNeverWinsOverAGoodOne() throws {
        let l = try makeLogins()
        try tokenFile(token1, madeAt: "2026-12-16T01:18:00Z").write(to: secretFile(l.secrets, for: l.mine))
        try tokenFile("placeholder", madeAt: "2026-12-17T00:00:00Z").write(to: URL(fileURLWithPath: l.mine).appendingPathComponent(ClaudeLogins.yearTokenFile))
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token1)
        // A day alone is still a date, as JavaScript reads it.
        try tokenFile(token2, madeAt: "2026-12-17").write(to: URL(fileURLWithPath: l.mine).appendingPathComponent(ClaudeLogins.yearTokenFile))
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token2)
    }

    func testReadsALoginsTokenFromThreadbearsSecrets() throws {
        let l = try makeLogins()
        try tokenFile(token1, madeAt: "2026-12-16T01:18:00.000Z").write(to: secretFile(l.secrets, for: l.mine))
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token1)
        // Another login has no token of its own and must not get this one.
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.other, secrets: l.secrets, workLogins: [l.work]))
    }

    func testNeverUsesATokenFiledUnderAnotherKey() throws {
        let l = try makeLogins()
        // A token filed under claude-3's key isn't claude-1's.
        try tokenFile(token1).write(to: secretFile(l.secrets, for: l.other))
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]))
        // Nor is a token for a folder that was deleted and made again at the
        // same path: it's a new login with a new inode.
        let old = secretFile(l.secrets, for: l.mine)
        try tokenFile(token2).write(to: old)
        let parked = l.root.appendingPathComponent("parked").path
        try FileManager.default.moveItem(atPath: l.mine, toPath: parked) // keeps the old inode in use
        try FileManager.default.createDirectory(atPath: l.mine, withIntermediateDirectories: true)
        XCTAssertNotEqual(secretFile(l.secrets, for: l.mine), old)
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]))
    }

    func testNeverGivesTheConvexLoginAToken() throws {
        let l = try makeLogins()
        try tokenFile(token1).write(to: secretFile(l.secrets, for: l.work))
        try tokenFile(token1).write(to: URL(fileURLWithPath: l.work).appendingPathComponent(ClaudeLogins.yearTokenFile))
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.work, secrets: l.secrets, workLogins: [l.work]))
        // However the folder is written, including through a symlink.
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.work + "/", secrets: l.secrets, workLogins: [l.work]))
        let link = l.root.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: l.work)
        XCTAssertTrue(ClaudeLogins.isWorkLogin(link, workLogins: [l.work]))
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: link, secrets: l.secrets, workLogins: [l.work]))
        XCTAssertFalse(ClaudeLogins.isWorkLogin(l.mine, workLogins: [l.work]))
        // In another case, whether or not the folder is there yet.
        XCTAssertTrue(ClaudeLogins.isWorkLogin(l.work.replacingOccurrences(of: "claude-2", with: "Claude-2"), workLogins: [l.work]))
        XCTAssertTrue(ClaudeLogins.isWorkLogin(l.root.appendingPathComponent("Missing/Claude-2").path,
                                               workLogins: [l.root.appendingPathComponent("Missing/claude-2").path]))
        // The real list names Token Stats' claude-2, and only that.
        let accounts = NSHomeDirectory() + "/Library/Application Support/Token Stats/Accounts"
        XCTAssertTrue(ClaudeLogins.isWorkLogin(accounts + "/claude-2"))
        XCTAssertFalse(ClaudeLogins.isWorkLogin(accounts + "/claude-1"))
        XCTAssertFalse(ClaudeLogins.isWorkLogin(NSHomeDirectory() + "/.claude"))
    }

    func testFallsBackToTheOldFileAndPrefersTheNewerToken() throws {
        let l = try makeLogins()
        let old = URL(fileURLWithPath: l.mine).appendingPathComponent(ClaudeLogins.yearTokenFile)
        try tokenFile(token2, madeAt: "2026-11-17T23:38:54Z").write(to: old)
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token2)
        let new = secretFile(l.secrets, for: l.mine)
        try tokenFile(token1, madeAt: "2026-12-16T01:18:00.123Z").write(to: new)
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token1)
        // An older Threadbear can still finish making a token in the old place.
        try tokenFile(token2, madeAt: "2026-12-17T00:00:00Z").write(to: old)
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token2)
        // With no dates, the secrets copy wins.
        try tokenFile(token2).write(to: old)
        try tokenFile(token1).write(to: new)
        XCTAssertEqual(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]), token1)
    }

    func testIgnoresATokenFileThatIsALink() throws {
        let l = try makeLogins()
        let elsewhere = l.root.appendingPathComponent("elsewhere.json")
        try tokenFile(token1).write(to: elsewhere)
        let target = secretFile(l.secrets, for: l.mine)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: elsewhere)
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]))
        try FileManager.default.removeItem(at: target)
        try FileManager.default.linkItem(at: elsewhere, to: target)
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]))
        // The same for the old file in the login's folder.
        let old = URL(fileURLWithPath: l.mine).appendingPathComponent(ClaudeLogins.yearTokenFile)
        try FileManager.default.createSymbolicLink(at: old, withDestinationURL: elsewhere)
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]))
        // And a file too big to be a token file.
        try FileManager.default.removeItem(at: target)
        try (tokenFile(token1).dropLast() + Data(#","pad":""#.utf8) + Data(repeating: 0x61, count: 20000) + Data(#""}"#.utf8)).write(to: target)
        XCTAssertNil(ClaudeLogins.yearToken(forLogin: l.mine, secrets: l.secrets, workLogins: [l.work]))
    }
}
