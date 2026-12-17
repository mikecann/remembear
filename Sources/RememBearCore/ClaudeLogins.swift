import CryptoKit
import Foundation

/// Which Claude login (`CLAUDE_CONFIG_DIR`) a summary runs on. The main one
/// first, then the fallbacks in order. A login that answers "you've hit your
/// limit" (or is rate limited or signed out) rests for a while, so one login
/// running dry stops summaries for a minute at most instead of until its
/// weekly reset (12 Nov 2026: the default login ran out and summaries stopped
/// for 19 hours).
public struct ClaudeLogins: Sendable {
    /// nil is the default login (~/.claude).
    public private(set) var order: [String?] = []
    private var blockedUntil: [String: Date] = [:]

    /// How long a login with a problem is left alone before it's tried
    /// again. Short enough to notice a 5-hour reset, long enough not to spend
    /// a call on it every pass.
    public static let backoff: TimeInterval = 60 * 60

    public init(main: String?, fallbacks: [String]) {
        configure(main: main, fallbacks: fallbacks)
    }

    /// Rereads the settings (each pass, so a `defaults write` applies without
    /// a restart), keeping any rest a login is already on.
    public mutating func configure(main: String?, fallbacks: [String]) {
        var seen = Set<String>()
        order = ([main] + fallbacks.map { Optional($0) }).filter { seen.insert($0 ?? "").inserted }
    }

    /// Logins to try now, best first. Empty when every one is resting: the
    /// caller fails the window without launching anything, and it's retried
    /// on its usual schedule.
    public func candidates(now: Date) -> [String?] {
        order.filter { (blockedUntil[$0 ?? ""] ?? .distantPast) <= now }
    }

    public mutating func rest(_ login: String?, now: Date) {
        blockedUntil[login ?? ""] = now.addingTimeInterval(Self.backoff)
    }

    public mutating func succeeded(_ login: String?) {
        blockedUntil[login ?? ""] = nil
    }

    /// A failure that's about the login rather than the prompt or Claude as
    /// a whole, so another login may well work: out of usage ("You've hit
    /// your weekly limit · resets ...", "Claude AI usage limit reached|<epoch>"),
    /// rate limited, signed out, or a sign-in past its time limit ("Failed to
    /// authenticate: this login reached its time limit", 14 Nov 2026).
    /// Overloaded and timeouts aren't: another login wouldn't help.
    public static func isLoginProblem(_ message: String) -> Bool { loginProblem(message) != nil }

    /// Which of those it is, in fixed words that can go in the log without
    /// the rest of the message.
    public static func loginProblem(_ message: String) -> String? {
        let m = message.lowercased()
        if m.contains("hit your") && m.contains("limit") { return "hit your limit" }
        let signals = ["usage limit", "rate limit", "rate_limit", "not logged in", "please run /login", "invalid api key",
                       "authentication_error", "oauth token has expired", "credit balance is too low",
                       "failed to authenticate", "this login reached its time limit", "has been revoked"]
        return signals.first { m.contains($0) }
    }

    /// The name of the file in a login's folder where Threadbear used to keep
    /// its year-long `claude setup-token` token. A Claude sign-in ends after
    /// about 28 days and can't be renewed; the token lasts a year.
    public static let yearTokenFile = "threadbear-token.json"

    /// Where Threadbear's runner has kept year-long tokens since 16 Dec 2026,
    /// one `claude-year-<key>.json` per login (see `yearTokenKey`). It moved
    /// the older `yearTokenFile`s there and deleted them, and summaries
    /// stopped until RememBear looked there too.
    public static var threadbearSecrets: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Threadbear/secrets")
    }

    /// Mike's Convex login, which screen history must never go through, with
    /// or without a token: Token Stats' `claude-2`.
    public static var workLogins: [String] {
        [NSHomeDirectory() + "/Library/Application Support/Token Stats/Accounts/claude-2"]
    }

    /// Whether `folder` is one of `workLogins`, however it's written (a
    /// symlink, `..`, a trailing slash).
    public static func isWorkLogin(_ folder: String, workLogins: [String] = workLogins) -> Bool {
        let mine = resolved(folder)
        return workLogins.contains { resolved($0) == mine }
    }

    /// The name Threadbear gives a login's token file, from the login folder
    /// itself: SHA-256 of "<real path in NFC>:<device>:<inode>", as in
    /// Threadbear's `getYearTokenPath` (runner/src/year-token.ts) and
    /// desktop/core/src/claude_token.py. The device and inode mean a folder
    /// made again at the same path never gets the previous login's token.
    public static func yearTokenKey(folder: String) -> String? {
        var info = stat()
        guard stat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let real = realpath(folder, nil) else { return nil }
        defer { free(real) }
        let path = String(cString: real).precomposedStringWithCanonicalMapping
        return SHA256.hash(data: Data("\(path):\(info.st_dev):\(info.st_ino)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// The year-long token for the login in `folder`, if Threadbear made one:
    /// its file in `secrets`, or `yearTokenFile` in the login's folder where
    /// an older Threadbear left it. With both, the newer `madeAt` wins, as in
    /// Threadbear. A token can't say which account it's for, so this only
    /// ever takes the one filed under this login's own key, and never gives
    /// one to a work login.
    public static func yearToken(forLogin folder: String, secrets: URL = threadbearSecrets,
                                 workLogins: [String] = workLogins) -> String? {
        guard !isWorkLogin(folder, workLogins: workLogins) else { return nil }
        var files: [String] = []
        if let key = yearTokenKey(folder: folder) { files.append(secrets.appendingPathComponent("claude-year-\(key).json").path) }
        files.append(URL(fileURLWithPath: folder).appendingPathComponent(yearTokenFile).path)
        var best: (token: String, madeAt: Date)?
        for file in files {
            guard let found = parseYearToken(readOwnFile(file)) else { continue }
            if best == nil || found.madeAt > best!.madeAt { best = found }
        }
        return best?.token
    }

    /// The token in a year-long token file, if it holds one.
    public static func yearToken(_ data: Data?) -> String? { parseYearToken(data)?.token }

    private static func parseYearToken(_ data: Data?) -> (token: String, madeAt: Date)? {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = (json["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              token.allSatisfy({ $0.isASCII && !$0.isWhitespace && !($0.asciiValue.map { $0 < 0x20 || $0 == 0x7F } ?? true) })
        else { return nil }
        let made = json["madeAt"] as? String
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let madeAt = made.flatMap { ISO8601DateFormatter().date(from: $0) ?? withFraction.date(from: $0) } ?? .distantPast
        return (token, madeAt)
    }

    /// A small file of this user's, read only if it's a plain file with one
    /// name: not a symlink or a hard link that could pass another file off
    /// as this login's token.
    private static func readOwnFile(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_size <= 16384 else { return nil }
        return try? handle.readToEnd()
    }

    private static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return (path as NSString).standardizingPath }
        defer { free(real) }
        return String(cString: real)
    }

    /// Screen history must never go through a work account (Mike's Convex
    /// login), whatever the settings say. Takes the login's own record of
    /// which account it is; a login that can't say who it is isn't used.
    public static func isPersonalAccount(email: String?) -> Bool {
        guard let email = email?.lowercased(), email.contains("@") else { return false }
        return !email.hasSuffix("@convex.dev")
    }
}
