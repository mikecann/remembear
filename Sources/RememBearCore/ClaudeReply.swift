import Foundation

/// What `claude -p --output-format json` sent back: the summary, or why not.
public enum ClaudeReply {
    public struct Failure: Error, CustomStringConvertible, Sendable {
        /// Everything that might say why: what spots a login with a problem,
        /// and the menu's tooltip. It can quote Claude's output, which can be
        /// the summary itself.
        public let description: String
        /// For remembear.log, which keeps no activity content: the exit code,
        /// stderr, and for an error reply only what kind of problem it was.
        public let logged: String

        public init(_ description: String, logged: String? = nil) {
            self.description = description
            self.logged = logged ?? description
        }
    }

    /// `hiding` is the year-long token the call ran on, if any: Claude
    /// shouldn't print it, but if anything does it never reaches the log or
    /// the menu.
    public static func result(out: Data, err: Data, status: Int32, hiding token: String? = nil) throws -> String {
        // Raw text first, so a cut can't leave part of it; then what JSON
        // decoding gave back, in case it was escaped.
        do {
            return hide(token, in: try parse(out: hide(token, in: out), err: hide(token, in: err), status: status))
        } catch let failure as Failure {
            throw Failure(hide(token, in: failure.description), logged: hide(token, in: failure.logged))
        }
    }

    private static func parse(out: Data, err: Data, status: Int32) throws -> String {
        let stderr = String(decoding: err.suffix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = try? JSONSerialization.jsonObject(with: out) as? [String: Any] else {
            let tail = String(decoding: err.suffix(400), as: UTF8.self) + String(decoding: out.suffix(400), as: UTF8.self)
            throw Failure("claude exited \(status) without JSON: \(tail.trimmingCharacters(in: .whitespacesAndNewlines))",
                          logged: "claude exited \(status) without JSON" + (stderr.isEmpty ? "" : ": \(stderr)"))
        }
        if (json["is_error"] as? Bool) == true {
            // Everything that might say why, so a signed-out or limited login
            // is recognised and the next one tried.
            var parts = [(json["result"] as? String) ?? (json["subtype"] as? String) ?? "unknown"]
            parts += (json["errors"] as? [Any])?.map { "\($0)" } ?? []
            if !stderr.isEmpty { parts.append(stderr) }
            let description = "claude error: " + parts.joined(separator: " · ")
            let status = description.range(of: #"API Error: \d{3}"#, options: .regularExpression).map { String(description[$0]) }
            // An error reply can still say "success" as its subtype, which would read as nonsense in the log.
            let subtype = (json["subtype"] as? String).flatMap { $0 == "success" ? nil : $0 }
            let kind = ClaudeLogins.loginProblem(description) ?? status ?? subtype ?? "unknown"
            throw Failure(description, logged: "claude error: \(kind)")
        }
        guard let result = json["result"] as? String, !result.isEmpty else {
            throw Failure("claude returned no result")
        }
        return result
    }

    static func hide(_ token: String?, in data: Data) -> Data {
        guard let token, !token.isEmpty else { return data }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains(token) ? Data(hide(token, in: text).utf8) : data
    }

    static func hide(_ token: String?, in text: String) -> String {
        guard let token, !token.isEmpty else { return text }
        return text.replacingOccurrences(of: token, with: "[token]")
    }
}
