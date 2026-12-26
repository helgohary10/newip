import Foundation

/// Huawei home fibre routers (EchoLife, DN and HG families). They are steered through their own page, with its password.
public actor HuaweiRouter: KeyedDoor {
    private let base: URL
    private let user: String
    private let password: String
    private let http: RouterHTTP
    private var cookie = ""
    private var token = ""
    private var line: String?

    /// The line these routers use most, for a page that does not list its lines.
    static let usualLine = "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1"
    private static let linePages = ["/html/bbsp/common/wan_list_info.asp", "/html/bbsp/common/wan_list.asp", "/html/bbsp/wan/wan.asp"]
    private static let form = "application/x-www-form-urlencoded"

    public init(base: URL, user: String, password: String) {
        (self.base, self.user, self.password) = (base, user, password)
        http = RouterHTTP(host: base.host ?? "", timeout: 12)
    }

    deinit { http.close() }

    /// Whether this is one of them. It asks for the number their sign-in page starts with, and signs in nowhere.
    public static func lives(at base: URL) async -> Bool {
        let http = RouterHTTP(host: base.host ?? "", timeout: 4)
        defer { http.close() }
        guard let answer = try? await http.send(base.appendingPathComponent("asp/GetRandCount.asp"), method: "POST", body: "") else { return false }
        return answer.status == 200 && isToken(clean(answer.text))
    }

    private static func clean(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines)) }
    private static func isToken(_ text: String) -> Bool { (8...128).contains(text.count) && text.allSatisfy(\.isHexDigit) }

    // MARK: Signing in

    /// One try only: these routers lock the door after a few wrong passwords.
    public func signIn() async throws {
        cookie = ""
        let number = Self.clean(try await send("/asp/GetRandCount.asp", method: "POST", body: "").text)
        guard Self.isToken(number) else { throw RouterProblem.notOffered }
        let answer = try await send("/login.cgi", method: "POST", body: Self.encode([
            ("UserName", user), ("PassWord", Data(password.utf8).base64EncodedString()), ("Language", "english"), ("x.X_HW_Token", number)
        ]), cookie: "Cookie=body:Language:english:id=-1")
        guard let given = Self.first("[Cc]ookie=([^;]+)", in: answer.headers["set-cookie"] ?? "") else { throw RouterProblem.wrongPassword }
        cookie = "Cookie=" + given
        let page = try await send("/index.asp")
        guard page.status == 200, let found = Self.token(in: page.text) else {
            cookie = ""
            throw RouterProblem.wrongPassword
        }
        token = found
    }

    static func token(in page: String) -> String? {
        first("id=\"onttoken\"[^>]*value=\"([^\"]+)\"", in: page) ?? first("value=\"([^\"]+)\"[^>]*id=\"onttoken\"", in: page)
    }

    static func first(_ pattern: String, in text: String) -> String? {
        guard let rule = try? NSRegularExpression(pattern: pattern), let match = rule.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    static func encode(_ fields: [(String, String)]) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }

    private func send(_ path: String, method: String = "GET", body: String? = nil, cookie own: String? = nil) async throws -> RouterHTTP.Answer {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw RouterProblem.noRouter }
        var headers = ["Referer": base.absoluteString, "User-Agent": "Mozilla/5.0"]
        if body != nil { headers["Content-Type"] = Self.form }
        if let cookie = own ?? (cookie.isEmpty ? nil : cookie) { headers["Cookie"] = cookie }
        return try await http.send(url, method: method, body: body, headers: headers)
    }

    // MARK: The line

    /// The line that carries the internet, among others for calls or TV.
    public static func line(in page: String) -> String? {
        // Pages write a dot as \x2e.
        let text = page.replacingOccurrences(of: "\\x2e", with: ".").replacingOccurrences(of: "\\x5f", with: "_")
        guard let rule = try? NSRegularExpression(pattern: "InternetGatewayDevice\\.WANDevice\\.\\d+\\.WANConnectionDevice\\.\\d+\\.WANPPPConnection\\.\\d+") else { return nil }
        let found = rule.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
        let named = found.indices.first { index in
            let end = index + 1 < found.count ? found[index + 1].lowerBound : text.endIndex
            return text[found[index].upperBound..<end].contains("INTERNET")
        }
        return (named ?? found.indices.first).map { String(text[found[$0]]) }
    }

    private func findLine() async -> String {
        if let line { return line }
        for page in Self.linePages {
            if let answer = try? await send(page), answer.status == 200, let found = Self.line(in: answer.text) {
                line = found
                return found
            }
        }
        return Self.usualLine
    }

    private func turn(on: Bool) async throws {
        if cookie.isEmpty { try await signIn() }
        let line = await findLine()
        // Every request takes a new number from the page it is sent from.
        if let page = try? await send("/html/bbsp/wan/wan.asp"), let fresh = Self.token(in: page.text) { token = fresh }
        let answer = try await send("/html/bbsp/wan/set.cgi?x=\(line)&RequestFile=html/bbsp/wan/wan.asp", method: "POST",
                                    body: Self.encode([("x.Enable", on ? "1" : "0"), ("x.X_HW_Token", token)]))
        guard answer.status == 200 || answer.status == 302, !(answer.headers["location"] ?? "").contains("login"), !answer.text.contains("/login.cgi") else {
            cookie = ""
            throw RouterProblem.notOffered
        }
    }

    public func address() async -> String? { nil }
    public func isConnected() async -> Bool? { nil }
    public func disconnect() async throws { try await turn(on: false) }

    public func reconnect() async throws {
        do { try await turn(on: true) } catch RouterProblem.notOffered {
            // The page had closed the session.
            try await turn(on: true)
        }
    }
}
