import CryptoKit
import Foundation

/// ZTE home routers (ZXHN H and F families). Many say yes to a disconnect from an app and stay connected,
/// so they are restarted through their own page: a restarted router always comes back by itself.
public actor ZTERouter: KeyedDoor {
    /// How the pages are laid out: older firmware has a file for each, newer has one address for all.
    public enum Pages: Equatable, Sendable { case files, menu }

    private static let tokenFile = "/function_module/login_module/login_page/logintoken_lua.lua"
    private static let entry = "/?_type=loginData&_tag=login_entry"
    private static let tokenEntry = "/?_type=loginData&_tag=login_token"
    private static let restartFile = (page: "/getpage.lua?pid=1002&nextpage=ManagDiag_DeviceManag_t.lp", door: "/common_page/deviceManag_lua.lua")
    private static let restartMenu = (page: "/?_type=menuView&_tag=rebootAndReset&Menu3Location=0", door: "/?_type=menuData&_tag=devmgr_restartmgr_lua.lua")

    private let base: URL
    private let pages: Pages
    private let user: String
    private let password: String
    private let http: RouterHTTP
    private var session = ""
    private var token = ""

    public nonisolated let isWholeRestart = true

    public init(base: URL, pages: Pages, user: String, password: String) {
        (self.base, self.pages, self.user, self.password) = (base, pages, user, password)
        http = RouterHTTP(host: base.host ?? "", timeout: 12)
    }

    deinit { http.close() }

    /// Which of the two lives here, if any. Asks for the number the sign-in page starts with, and signs in nowhere.
    public static func lives(at base: URL) async -> Pages? {
        let http = RouterHTTP(host: base.host ?? "", timeout: 4)
        defer { http.close() }
        func ask(_ path: String) async -> String? {
            guard let url = URL(string: path, relativeTo: base)?.absoluteURL, let answer = try? await http.send(url), answer.status == 200 else { return nil }
            return answer.text
        }
        if let text = await ask(tokenFile), salt(in: text) != nil { return .files }
        if let text = await ask(entry), entryToken(in: text) != nil { return .menu }
        return nil
    }

    // MARK: Reading its pages

    static func salt(in xml: String) -> String? { HuaweiRouter.first("<ajax_response_xml_root>\\s*([0-9]+)\\s*</ajax_response_xml_root>", in: xml) }

    static func entryToken(in json: String) -> String? { HuaweiRouter.first("\"sess_token\"\\s*:\\s*\"([0-9A-Za-z]+)\"", in: json) }

    /// The number a page takes requests with. The last one on the page counts, and its digits are written as \x35.
    public static func pageToken(in page: String) -> String? {
        guard let rule = try? NSRegularExpression(pattern: "_sessionTmpToken\\s*=\\s*[\"']([^\"']+)[\"']"),
              let match = rule.matches(in: page, range: NSRange(page.startIndex..., in: page)).last, let range = Range(match.range(at: 1), in: page) else { return nil }
        let written = String(page[range])
        guard written.contains("\\x") else { return written }
        return String(written.components(separatedBy: "\\x").dropFirst().compactMap { UInt8($0.prefix(2), radix: 16).map { Character(UnicodeScalar($0)) } })
    }

    static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    // MARK: Signing in

    /// One try only: these routers lock the door after a few wrong passwords.
    public func signIn() async throws {
        (session, token) = ("", "")
        let isMenu = pages == .menu
        let front = try await send("/").text
        let key: String?
        if isMenu { key = Self.entryToken(in: try await send(Self.entry).text) } else {
            key = HuaweiRouter.first("addParameter\\(\"_sessionTOKEN\",\\s*\"([0-9]+)\"", in: front) ?? Self.pageToken(in: front)
        }
        let saltPage = try await send(isMenu ? Self.tokenEntry : Self.tokenFile).text
        guard let key, let salt = isMenu ? HuaweiRouter.first(">\\s*([0-9A-Za-z]+)\\s*</", in: saltPage) : Self.salt(in: saltPage) else { throw RouterProblem.notOffered }
        let answer = try await send(isMenu ? Self.entry : "/", body: HuaweiRouter.encode([
            ("Username", user), ("Password", Self.hash(password + salt)), ("action", "login"), ("_sessionTOKEN", key)
        ]))
        if isMenu {
            guard answer.status == 200, HuaweiRouter.first("\"loginErrMsg\"\\s*:\\s*\"([^\"]+)\"", in: answer.text) == nil else { throw RouterProblem.wrongPassword }
            token = Self.entryToken(in: answer.text) ?? key
        } else {
            let inside = (300..<400).contains(answer.status) ? try await send("/").text : answer.text
            guard !inside.contains("Frm_Username") else { throw RouterProblem.wrongPassword }
            guard let given = Self.pageToken(in: inside) else { throw RouterProblem.notOffered }
            token = given
        }
    }

    private func send(_ path: String, body: String? = nil) async throws -> RouterHTTP.Answer {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw RouterProblem.noRouter }
        let home = base.absoluteString
        var headers = ["Referer": home, "User-Agent": "Mozilla/5.0", "Cookie": "_TESTCOOKIESUPPORT=1" + (session.isEmpty ? "" : "; SID=\(session)")]
        if let body {
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            headers["Origin"] = home.hasSuffix("/") ? String(home.dropLast()) : home
            headers["Check"] = Self.hash(body)
        }
        let answer = try await http.send(url, method: body == nil ? "GET" : "POST", body: body, headers: headers)
        if let given = HuaweiRouter.first("\\bSID=([^;,\\s]+)", in: answer.headers["set-cookie"] ?? "") { session = given }
        return answer
    }

    // MARK: Restarting

    public func disconnect() async throws {
        if token.isEmpty { try await signIn() }
        let way = pages == .menu ? Self.restartMenu : Self.restartFile
        // A door opens only to someone who has just been on its page.
        let page = try await send(way.page).text
        if pages == .menu {
            if let fresh = Self.entryToken(in: try await send(Self.entry).text) { token = fresh }
        } else {
            guard let fresh = Self.pageToken(in: page) else { throw RouterProblem.notOffered }
            token = fresh
            _ = try? await send("/common_page/template_token_check.lua?sessToken=\(token)")
        }
        let request = HuaweiRouter.encode([("IF_ACTION", "Restart")] + (pages == .menu ? [("Btn_restart", "")] : []) + [("_sessionTOKEN", token)])
        token = ""
        // One that goes off at once has no time to answer. Whether it did is seen from outside.
        guard let answer = try? await send(way.door, body: request) else { return }
        guard answer.status == 200, answer.text.contains("<IF_ERRORSTR>SUCC</IF_ERRORSTR>") else { throw RouterProblem.notOffered }
    }

    public func address() async -> String? { nil }
    public func isConnected() async -> Bool? { nil }
    /// It comes back by itself.
    public func reconnect() async throws {}
}

/// Any router at all: a person turns it off and on, and the app watches.
public struct HandDoor: RouterDoor {
    public let isWholeRestart = true
    public init() {}
    public func address() async -> String? { nil }
    public func isConnected() async -> Bool? { nil }
    public func disconnect() async throws {}
    public func reconnect() async throws {}
}
