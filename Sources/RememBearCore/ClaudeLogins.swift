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
    /// symlink, `..`, a trailing slash, another case, /System/Volumes/Data):
    /// the same folder on disk, or the same path in any case if either isn't
    /// there.
    public static func isWorkLogin(_ folder: String, workLogins: [String] = workLogins) -> Bool {
        let mine = identity(folder)
        return workLogins.contains { work in
            let theirs = identity(work)
            if let a = mine.node, let b = theirs.node { return a == b }
            return mine.path.caseInsensitiveCompare(theirs.path) == .orderedSame
        }
    }

    /// The name Threadbear gives a login's token file, from the login folder
    /// itself: SHA-256 of "<real path in NFC>:<device>:<inode>", as in
    /// Threadbear's `getYearTokenPath` (runner/src/year-token.ts) and
    /// desktop/core/src/claude_token.py. The device and inode mean a folder
    /// made again at the same path never gets the previous login's token.
    public static func yearTokenKey(folder: String) -> String? {
        guard let real = realPath(folder) else { return nil }
        var info = stat()
        guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return yearTokenKey(realPath: real, device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }

    public static func yearTokenKey(realPath: String, device: Int64, inode: UInt64) -> String {
        SHA256.hash(data: Data("\(realPath.precomposedStringWithCanonicalMapping):\(device):\(inode)".utf8))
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
        guard folder.hasPrefix("/"), !isWorkLogin(folder, workLogins: workLogins) else { return nil }
        var files: [String] = []
        let key = yearTokenKey(folder: folder)
        if let key { files.append(secrets.appendingPathComponent("claude-year-\(key).json").path) }
        files.append(URL(fileURLWithPath: folder).appendingPathComponent(yearTokenFile).path)
        // Threadbear writes the new file before deleting the old one, so a
        // lookup in the middle of a move finds it on a second look.
        if key != nil { files.append(files[0]) }
        var best: (token: String, madeAt: Date)?
        for (n, file) in files.enumerated() where n < 2 || best == nil {
            guard let found = parseYearToken(readOwnFile(file)) else { continue }
            if best == nil || found.madeAt > best!.madeAt { best = found }
        }
        return best?.token
    }

    /// The token in a year-long token file, if it holds one.
    public static func yearToken(_ data: Data?) -> String? { parseYearToken(data)?.token }

    /// Threadbear's own test of a token (`findToken` in year-token.ts):
    /// anything else in the file is ignored, so it can't win over a good one.
    private static let tokenShape = try! NSRegularExpression(pattern: #"\Ask-ant-oat01-[A-Za-z0-9_-]{40,}\z"#)

    private static func parseYearToken(_ data: Data?) -> (token: String, madeAt: Date)? {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String,
              tokenShape.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)) != nil
        else { return nil }
        return (token, (json["madeAt"] as? String).flatMap(date) ?? .distantPast)
    }

    /// An ISO 8601 date as JavaScript's `Date.parse` takes it from either
    /// writer: with or without fractions of a second, or a day alone.
    private static func date(_ text: String) -> Date? {
        let options: [ISO8601DateFormatter.Options] = [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]]
        for option in options {
            let f = ISO8601DateFormatter()
            f.formatOptions = option
            if let d = f.date(from: text) { return d }
        }
        return nil
    }

    /// A small file of this user's, read only if it's a plain file with one
    /// name: not a symlink or a hard link that could pass another file off
    /// as this login's token. Threadbear replaces the file by renaming a new
    /// one over it, so a file that lost its name as it was opened is opened
    /// again.
    private static func readOwnFile(_ path: String, tries: Int = 3) -> Data? {
        for _ in 0..<tries {
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_size <= 16384 else { return nil }
            if info.st_nlink == 0 { continue }
            guard info.st_nlink == 1 else { return nil }
            return try? handle.read(upToCount: 16384)
        }
        return nil
    }

    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    private static func identity(_ path: String) -> (path: String, node: [UInt64]?) {
        var info = stat()
        let node = stat(path, &info) == 0 ? [UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)] : nil
        return (realPath(path) ?? (path as NSString).standardizingPath, node)
    }

    /// Screen history must never go through a work account (Mike's Convex
    /// login), whatever the settings say. Takes the login's own record of
    /// which account it is; a login that can't say who it is isn't used.
    public static func isPersonalAccount(email: String?) -> Bool {
        guard let email = email?.lowercased(), email.contains("@") else { return false }
        return !email.hasSuffix("@convex.dev")
    }
}
