import CryptoKit
import Foundation

/// The other end of a ZTE router's page, as strict as the real one about who asks, from which page and with which number.
struct FakeZTE {
    static let salt = "51089392"
    private static let doorKey = "382976378405489127800098", pageKey = "518451272069414423441920"
    /// Newer firmware has one address for every page.
    let isMenu: Bool
    private(set) var isIn = false
    private var wasOnPage = false, checked = false

    init(isMenu: Bool) { self.isMenu = isMenu }

    enum Reply { case page(String), login(Bool, String), restart }

    private static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).reduce("") { $0 + String(format: "%02x", $1) } }
    private static func written(_ key: String) -> String { key.utf8.map { "\\x" + String($0, radix: 16) }.joined() }
    private static var signInPage: String { "<input id=\"Frm_Username\">var _sessionTmpToken = \"\(written("111"))\";LoginFormObj.addParameter(\"_sessionTOKEN\", \"\(doorKey)\");" }

    mutating func answer(_ path: String, _ lines: [String], _ body: String) -> Reply? {
        let head = lines.reduce(into: [String: String]()) { all, line in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { all[parts[0].lowercased()] = parts[1] }
        }
        let isKnown = isIn && head["cookie"]?.contains("SID=in") == true
        let fields = body.split(separator: "&").reduce(into: [String: String]()) { all, pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            all[parts[0]] = parts.count > 1 ? parts[1].removingPercentEncoding : ""
        }
        let isPost = lines[0].hasPrefix("POST")
        if isPost, fields["action"] == "login", path == (isMenu ? "/?_type=loginData&_tag=login_entry" : "/") {
            isIn = fields["Username"] == "admin" && fields["Password"] == Self.hash(FakeRouter.password + Self.salt) && fields["_sessionTOKEN"] == Self.doorKey && head["cookie"]?.contains("SID=door") == true
            let inside = isMenu ? "{\"sess_token\":\"\(Self.pageKey)\",\"login_need_refresh\":true}" : "<div id=\"mainNavigator\">var _sessionTmpToken = \"\(Self.written("222"))\";"
            return .login(isIn, isIn ? inside : isMenu ? "{\"sess_token\":\"1\",\"loginErrMsg\":\"Wrong\"}" : Self.signInPage)
        }
        switch (isMenu, path) {
        case (false, "/"): return .page(Self.signInPage)
        case (true, "/"): return .page("<html>")
        case (false, "/function_module/login_module/login_page/logintoken_lua.lua"), (true, "/?_type=loginData&_tag=login_token"): return .page("<ajax_response_xml_root>\(Self.salt)</ajax_response_xml_root>")
        case (true, "/?_type=loginData&_tag=login_entry"): return .page("{\"sess_token\":\"\(isKnown ? Self.pageKey : Self.doorKey)\"}")
        case (false, "/getpage.lua?pid=1002&nextpage=ManagDiag_DeviceManag_t.lp"), (true, "/?_type=menuView&_tag=rebootAndReset&Menu3Location=0"):
            wasOnPage = isKnown
            return .page(isKnown ? "var _sessionTmpToken = \"\(Self.written("333"))\"; var _sessionTmpToken = \"\(Self.written(Self.pageKey))\";" : Self.signInPage)
        case (false, "/common_page/template_token_check.lua?sessToken=\(Self.pageKey)"):
            checked = isKnown
            return .page("<CHECK_RESULT>SUCC</CHECK_RESULT>")
        case (false, "/common_page/deviceManag_lua.lua"), (true, "/?_type=menuData&_tag=devmgr_restartmgr_lua.lua"):
            let isRight = isPost && isKnown && wasOnPage && (checked || isMenu) && fields["IF_ACTION"] == "Restart" && fields["_sessionTOKEN"] == Self.pageKey && head["check"] == Self.hash(body)
            return isRight ? .restart : .page("<IF_ERRORSTR>SessionTimeout</IF_ERRORSTR>")
        default: return nil
        }
    }
}
