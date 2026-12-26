import Foundation

/// TP-Link modem routers (Archer VR and MR, TD families). They take a disconnect only from someone signed in to their page.
public actor TPLinkRouter: KeyedDoor {
    /// One of the router's connections. A router often keeps others for calls or TV.
    struct Line: Equatable {
        enum Kind: String, CaseIterable {
            case dialled = "WAN_PPP_CONN", plain = "WAN_IP_CONN"
            var off: String { self == .dialled ? "ACT_PPP_DISCONN" : "ACT_DHCP_RELEASE" }
            var on: String { self == .dialled ? "ACT_PPP_CONN" : "ACT_DHCP_RENEW" }
        }
        let kind: Kind
        let place: String
        let facts: [String: String]
        var isConnected: Bool { facts["connectionStatus"] == "Connected" }
        var address: String? { facts["externalIPAddress"] }
    }

    private enum Ask: Int { case list = 5, act = 7, page = 8 }
    private static let nowhere = "0,0,0,0,0,0"
    private static let wrongPassword = 71233
    private static let tries = 3
    private static let busy: Set<Int> = [406, 500]

    private let base: URL
    private let user: String
    private let password: String
    private let http: RouterHTTP
    private var session: (seal: TPLinkSeal, cookie: String, token: String)?
    private var line: Line?

    public init(base: URL, user: String, password: String) {
        (self.base, self.user, self.password) = (base, user, password)
        http = RouterHTTP(host: base.host ?? "", timeout: 10)
    }

    deinit { http.close() }

    /// Whether this is one of them, and whether its page asks for a name too. It signs in nowhere.
    public static func lives(at base: URL) async -> (Bool, wantsName: Bool) {
        let http = RouterHTTP(host: base.host ?? "", timeout: 4)
        defer { http.close() }
        let ask = { (path: URL, method: String) in try? await patiently { try await http.send(path, method: method, body: method == "GET" ? nil : "", headers: ["Referer": base.absoluteString]) } }
        guard let answer = await ask(base.appendingPathComponent("cgi/getParm"), "POST"), answer.status == 200, lock(in: answer.text) != nil else { return (false, false) }
        let page = await ask(base, "GET")?.text
        return (true, page.flatMap { first("INCLUDE_LOGIN_USERNAME\\s*=\\s*(\\d)", in: $0) } == "1")
    }

    static func lock(in text: String) -> TPLinkSeal.Lock? {
        guard let modulus = first("nn=\"([0-9A-Fa-f]+)\"", in: text), let exponent = first("ee=\"([0-9A-Fa-f]+)\"", in: text), let count = first("seq=\"(\\d+)\"", in: text).flatMap(Int.init) else { return nil }
        return .init(modulus: modulus, exponent: exponent, count: count)
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let rule = try? NSRegularExpression(pattern: pattern), let match = rule.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    // MARK: Signing in

    /// One try only: these routers lock the door for ten minutes after five wrong passwords.
    public func signIn() async throws {
        session = nil
        guard let lock = Self.lock(in: try await send("cgi/getParm").text) else { throw RouterProblem.notOffered }
        let seal = TPLinkSeal(lock: lock, user: user, password: password)
        guard let sealed = seal.close("\(user)\n\(password)", isSigningIn: true) else { throw RouterProblem.notOffered }
        let fields = HuaweiRouter.encode([("data", sealed.data), ("sign", sealed.sign), ("Action", "1"), ("LoginStatus", "0"), ("isMobile", "0")])
        let answer = try await send("cgi/login?" + fields, isOnce: true)
        let state = Self.first("\\$\\.ret=(\\d+)", in: answer.text).flatMap(Int.init)
        if state == Self.wrongPassword { throw RouterProblem.wrongPassword }
        guard state == 0, let cookie = Self.first("JSESSIONID=(?!deleted)([^;,\\s]+)", in: answer.headers["set-cookie"] ?? "") else { throw RouterProblem.notOffered }
        // The page hands out a number that goes with every request.
        let page = try await send("", method: "GET", headers: ["Cookie": "JSESSIONID=\(cookie)"])
        guard let token = Self.first("token=\"([^\"]+)\"", in: page.text) else { throw RouterProblem.notOffered }
        session = (seal, "JSESSIONID=\(cookie)", token)
    }

    /// Only one person can be in the router's page. The house gets it back.
    public func leave() async {
        guard session != nil else { return }
        _ = try? await say(.page, "/cgi/logout")
        session = nil
    }

    // MARK: Asking

    private func send(_ path: String, method: String = "POST", body: String = "", headers: [String: String] = [:], isOnce: Bool = false) async throws -> RouterHTTP.Answer {
        guard let url = path.isEmpty ? base : URL(string: path, relativeTo: base)?.absoluteURL else { throw RouterProblem.noRouter }
        let headers = ["Referer": base.absoluteString, "User-Agent": "Mozilla/5.0", "Content-Type": "text/plain"].merging(headers) { $1 }
        let ask = { [http] in try await http.send(url, method: method, body: method == "GET" ? nil : body, headers: headers) }
        return isOnce ? try await ask() : try await Self.patiently(ask)
    }

    /// They say they are busy, or say nothing, now and then, and answer the next time.
    private static func patiently(_ ask: () async throws -> RouterHTTP.Answer) async throws -> RouterHTTP.Answer {
        for _ in 1..<tries {
            if let answer = try? await ask(), !busy.contains(answer.status) { return answer }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return try await ask()
    }

    /// Signs in again once when the router has forgotten who is asking.
    private func say(_ ask: Ask, _ name: String, at place: String = nowhere, _ facts: [String] = []) async throws -> String {
        let words = "\(ask.rawValue)\r\n[\(name)#\(place)#\(Self.nowhere)]0,\(facts.count)\r\n\(facts.joined(separator: "\r\n"))\r\n"
        if session != nil, let answer = try await exchange(words) { return answer }
        guard ask != .page else { return "" }
        try await signIn()
        guard let answer = try await exchange(words) else { throw RouterProblem.notOffered }
        return answer
    }

    private func exchange(_ words: String) async throws -> String? {
        guard let session, let sealed = session.seal.close(words) else { return nil }
        let answer = try await send("cgi_gdpr", body: "sign=\(sealed.sign)\r\ndata=\(sealed.data)\r\n", headers: ["Cookie": session.cookie, "TokenID": session.token])
        guard answer.status == 200, let text = session.seal.open(answer.text), text.contains("[error]") else { return nil }
        return text
    }

    // MARK: The line

    static func lines(in text: String, kind: Line.Kind) -> [Line] {
        text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n[").compactMap { block in
            guard let place = first("^\\[?(\\d+(?:,\\d+){5})\\]", in: block) else { return nil }
            let facts = block.split(whereSeparator: \.isNewline).dropFirst().reduce(into: [String: String]()) { all, row in
                guard let mark = row.firstIndex(of: "=") else { return }
                all[String(row[..<mark])] = String(row[row.index(after: mark)...])
            }
            return Line(kind: kind, place: place, facts: facts)
        }
    }

    /// The one with an address the internet can see, or else one that is connected, or at least switched on.
    static func internet(_ lines: [Line]) -> Line? {
        lines.first { $0.isConnected && $0.address.map(HomeAddress.isPublic) == true }
            ?? lines.first { $0.isConnected && !isForCalls($0) } ?? lines.first { $0.facts["enable"] == "1" && !isForCalls($0) }
    }

    private static func isForCalls(_ line: Line) -> Bool {
        ["voip", "iptv", "tr069"].contains { line.facts["name"]?.lowercased().contains($0) == true }
    }

    private func read(_ kind: Line.Kind) async throws -> [Line] {
        Self.lines(in: try await say(.list, kind.rawValue, ["name", "enable", "connectionStatus", "externalIPAddress"]), kind: kind)
    }

    /// Stays with the line it found first, also while that one is down.
    private func now() async throws -> Line {
        if let line, let fresh = try await read(line.kind).first(where: { $0.place == line.place }) { return fresh }
        var all: [Line] = []
        for kind in Line.Kind.allCases { all += try await read(kind) }
        guard let found = Self.internet(all) else { throw RouterProblem.notOffered }
        line = found
        return found
    }

    private func turn(_ order: (Line.Kind) -> String) async throws {
        let line: Line = if let known = self.line { known } else { try await now() }
        guard try await say(.act, order(line.kind), at: line.place).contains("[error]0") else { throw RouterProblem.notOffered }
    }

    public func address() async -> String? { try? await now().address }
    public func isConnected() async -> Bool? { try? await now().isConnected }
    public func disconnect() async throws { try await turn(\.off) }
    public func reconnect() async throws { try await turn(\.on) }
}
