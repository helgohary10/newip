import Foundation
import Network

/// A router on this Mac that can be told to misbehave.
final class FakeRouter: @unchecked Sendable {
    struct Manners {
        var speaksStandard = true
        var isHuawei = false
        var isTPLink = false
        /// Nil for another make. True for newer firmware.
        var zteMenu: Bool?
        /// Offers the standard way, and turns down the disconnect.
        var refusesApps = false
        /// Says yes to a disconnect and stays connected.
        var ignoresDisconnect = false
        /// Comes back by itself before being asked.
        var returnsByItself = false
        /// How many requests for the connection are turned down first.
        var refusals = 0
        var comesBack = true
        var givesNewAddress = true
        /// Forgets who signed in right after the line goes down.
        var dropsSession = false
        /// Sends the app to someone else's address.
        var pointsElsewhere = false
    }

    static let password = "test pass+&="
    private static let number = "0123456789abcdef"
    static let line = "InternetGatewayDevice.WANDevice.2.WANConnectionDevice.1.WANPPPConnection.1"
    private let queue = DispatchQueue(label: "fake-router")
    private let listener: NWListener
    private var manners: Manners
    private var isUp = true
    private var addresses = ["203.0.113.2", "203.0.113.79", "203.0.113.88"]
    private var hasSession = false
    private var tpLink = FakeTPLink()
    private var zte: FakeZTE?
    private var asked: [String] = []

    init(_ manners: Manners = Manners()) throws {
        self.manners = manners
        zte = manners.zteMenu.map(FakeZTE.init(isMenu:))
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
    }

    func start() async -> URL {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [weak self] in
                guard case .ready = $0 else { return }
                self?.listener.stateUpdateHandler = nil
                done.resume()
            }
            listener.start(queue: queue)
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")!
    }

    func stop() { listener.cancel() }
    var requests: [String] { queue.sync { asked } }
    var isOnline: Bool { queue.sync { isUp } }
    /// What the internet would see.
    var seen: String? { queue.sync { isUp ? addresses[0] : nil } }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isDone, error in
            guard let self, error == nil else { return }
            let buffer = buffer + (data ?? Data())
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return isDone ? () : self.receive(connection, buffer) }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            let length = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            guard buffer.count - end.upperBound >= length else { return self.receive(connection, buffer) }
            let (status, fields, body) = self.answer(head, String(decoding: buffer[end.upperBound...], as: UTF8.self))
            let text = "HTTP/1.1 \(status) X\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\(fields.map { $0 + "\r\n" }.joined())\r\n\(body)"
            connection.send(content: Data(text.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func drop() {
        guard !manners.ignoresDisconnect else { return }
        isUp = false
        if manners.dropsSession { hasSession = false }
        if manners.returnsByItself { takeAddress() }
    }

    private func takeAddress() {
        if manners.givesNewAddress { addresses.removeFirst() }
        isUp = true
    }

    /// Whether the request was taken.
    private func connect() -> Bool {
        if manners.refusals > 0 { manners.refusals -= 1; return false }
        if manners.comesBack && !isUp { takeAddress() }
        return true
    }

    private func answer(_ head: String, _ body: String) -> (Int, [String], String) {
        let lines = head.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        if path == "/desc.xml", manners.speaksStandard {
            let control = manners.pointsElsewhere ? "http://203.0.113.5/steal" : "/control"
            return (200, [], "<root><device><service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType><controlURL>/other</controlURL></service><service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType><controlURL>\(control)</controlURL></service></device></root>")
        }
        if path == "/control", manners.speaksStandard { return standard(lines) }
        if let reply = zte?.answer(path, lines, body) { return ztePage(reply) }
        if manners.isTPLink, let reply = tpLinkPage(path, lines, body) { return reply }
        if manners.isHuawei, let reply = huawei(path, lines, body) { return reply }
        return path == "/" ? (200, [], "<html>router</html>") : (404, [], "")
    }

    private func ztePage(_ reply: FakeZTE.Reply) -> (Int, [String], String) {
        switch reply {
        case .page(let text): return (200, zte?.isIn == true ? [] : ["Set-Cookie: SID=door; PATH=/; HttpOnly", "Set-Cookie: _TESTCOOKIESUPPORT=1; PATH=/; HttpOnly"], text)
        case .login(let isRight, let text):
            asked.append("login")
            return (200, isRight ? ["Set-Cookie: SID=in; PATH=/; HttpOnly"] : [], text)
        case .restart:
            asked.append("restart")
            unplug()
            return (200, [], "<ajax_response_xml_root><IF_ERRORSTR>SUCC</IF_ERRORSTR></ajax_response_xml_root>")
        }
    }

    /// Off for a while, and back on its own.
    private func unplug() {
        guard !manners.ignoresDisconnect else { return }
        isUp = false
        guard manners.comesBack else { return }
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.takeAddress() }
    }

    /// Someone pulls the plug and puts it back.
    func unplugByHand() { queue.sync { unplug() } }

    private func standard(_ lines: [String]) -> (Int, [String], String) {
        let action = lines.first { $0.lowercased().hasPrefix("soapaction:") }?.components(separatedBy: "#").last?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) ?? ""
        asked.append(action)
        switch action {
        case "GetStatusInfo": return (200, [], "<NewConnectionStatus>\(isUp ? "Connected" : "Disconnected")</NewConnectionStatus>")
        case "GetExternalIPAddress": return (200, [], "<NewExternalIPAddress>\(isUp ? addresses[0] : "0.0.0.0")</NewExternalIPAddress>")
        case "ForceTermination" where manners.refusesApps: return (500, [], "<errorCode>501</errorCode>")
        case "ForceTermination": drop(); return (200, [], "<ok/>")
        case "RequestConnection": return connect() ? (200, [], "<ok/>") : (500, [], "<errorCode>705</errorCode>")
        default: return (500, [], "")
        }
    }

    private func tpLinkPage(_ path: String, _ lines: [String], _ body: String) -> (Int, [String], String)? {
        guard lines.contains(where: { $0.lowercased().hasPrefix("referer:") }) else { return path.hasPrefix("/cgi") ? (403, [], "") : nil }
        let isKnown = hasSession && lines.contains { $0.lowercased().hasPrefix("cookie:") && $0.contains("JSESSIONID=abc") }
        if path == "/", isKnown { return (200, [], "<script>var token=\"\(FakeTPLink.token)\";</script>") }
        if path.hasPrefix("/cgi/getParm") { return (200, [], FakeTPLink.parameters) }
        if path.hasPrefix("/cgi/login?") {
            asked.append("login")
            hasSession = tpLink.signIn(path, password: Self.password)
            return hasSession ? (200, ["Set-Cookie: JSESSIONID=abc; Path=/; HttpOnly"], "$.ret=0;") : (200, [], "var currAuthTimes=1;\nvar currForbidTime=0;\n$.ret=71233;")
        }
        guard path.hasPrefix("/cgi_gdpr") else { return nil }
        guard isKnown, lines.contains(where: { $0.lowercased() == "tokenid: \(FakeTPLink.token)" }), let request = tpLink.open(body) else { return (403, [], "") }
        return (200, [], tpLink.seal(obey(request)))
    }

    private func obey(_ request: String) -> String {
        if request.hasPrefix("5\r\n[WAN_PPP_CONN#") {
            return "[1,1,1,0,0,0]0\nname=voip\nenable=1\nconnectionStatus=Connected\nexternalIPAddress=10.9.8.7\n[2,1,1,0,0,0]0\nname=internet\nenable=1\nconnectionStatus=\(isUp ? "Connected" : "Disconnected")\nexternalIPAddress=\(isUp ? addresses[0] : "0.0.0.0")\n[error]0\n"
        }
        if request.hasPrefix("5\r\n") { return "[error]0\n" }
        let isRight = request.contains("#2,1,1,0,0,0#0,0,0,0,0,0]0,0")
        for (order, act) in [("ACT_PPP_DISCONN", drop), ("ACT_PPP_CONN", { _ = self.connect() })] where request.hasPrefix("7\r\n[\(order)#") {
            asked.append("\(order) \(isRight ? "right line" : "wrong line")")
            act()
            return "[error]0\n"
        }
        if request.contains("/cgi/logout") { asked.append("logout"); hasSession = false; return "[cgi]0\n$.ret=0;\n[error]0\n" }
        return "[error]9804\n"
    }

    private func huawei(_ path: String, _ lines: [String], _ body: String) -> (Int, [String], String)? {
        let isKnown = hasSession && lines.contains { $0.lowercased().hasPrefix("cookie:") && $0.contains("sid=abc") }
        let page = "<input id=\"onttoken\" type=\"hidden\" value=\"feed\(asked.count)\">"
        let fields = body.split(separator: "&").reduce(into: [String: String]()) { all, pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            all[parts[0]] = parts.count > 1 ? parts[1].removingPercentEncoding : ""
        }
        switch path {
        case "/asp/GetRandCount.asp": return (200, [], "\u{FEFF}\(Self.number)\r\n")
        case "/login.cgi":
            asked.append("login")
            let isRight = fields["UserName"] == "admin" && fields["PassWord"] == Data(Self.password.utf8).base64EncodedString() && fields["x.X_HW_Token"] == Self.number
            hasSession = isRight
            return isRight ? (302, ["Set-Cookie: Cookie=sid=abc:Language:english:id=1;path=/", "Location: /index.asp"], "") : (302, ["Location: /login.asp"], "")
        case "/index.asp", "/html/bbsp/wan/wan.asp": return isKnown ? (200, [], page) : (200, [], "<form action=\"/login.cgi\">")
        case "/html/bbsp/common/wan_list.asp":
            let written = { (text: String) in text.replacingOccurrences(of: ".", with: "\\x2e") }
            return isKnown ? (200, [], "new W(\"\(written("InternetGatewayDevice.WANDevice.1.WANConnectionDevice.3.WANPPPConnection.1"))\",\"2_VOIP\"),new W(\"\(written(Self.line))\",\"7_TR069_INTERNET\")") : (404, [], "")
        case let set where set.hasPrefix("/html/bbsp/wan/set.cgi"):
            guard isKnown, fields["x.X_HW_Token"]?.hasPrefix("feed") == true else { return (200, [], "<form action=\"/login.cgi\">") }
            asked.append("\(fields["x.Enable"] ?? "?") \(set.contains("x=\(Self.line)&") ? "right line" : "wrong line")")
            if fields["x.Enable"] == "0" { drop() } else { _ = connect() }
            return (200, [], "ok")
        default: return nil
        }
    }
}
