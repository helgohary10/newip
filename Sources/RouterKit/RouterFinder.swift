import Foundation
import SystemConfiguration

/// What the router at home can do for the app.
public enum RouterWay: Sendable {
    case standard(StandardRouter)
    /// It wants its password.
    case keyed(KeyedRouter)
    /// There is a router, but only its own page can do it.
    case byHand(URL)
}

public enum RouterFinder {
    /// The router of the Wi-Fi or cable, also while a VPN is on.
    public static func gateway() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "newip" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] else { return nil }
        let main = (SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any])?["Router"] as? String
        let routers = keys.compactMap { key -> String? in
            guard let facts = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any], (facts["InterfaceName"] as? String)?.hasPrefix("en") == true else { return nil }
            return facts["Router"] as? String
        }
        return main.flatMap { routers.contains($0) ? $0 : nil } ?? routers.first
    }

    /// Where descriptions are usually kept, for routers that do not answer when called.
    private static let usualPlaces = [":1900/gatedesc.xml", ":1900/igd.xml", ":5000/rootDesc.xml", ":49152/gatedesc.xml", ":49152/rootDesc.xml", ":80/upnp/IGD.xml", ":52869/gatedesc.xml", ":49000/igddesc.xml", ":5000/Public_UPNP_gatedesc.xml"]

    public static func find(gateway: String) async throws -> RouterWay {
        guard HomeAddress.isPrivate(gateway) else { throw RouterProblem.noRouter }
        let called = await Task.detached { RouterCall.descriptions(from: gateway) }.value
        let places = called + usualPlaces.compactMap { URL(string: "http://\(gateway)\($0)") }.filter { !called.contains($0) }
        let pages = ["https", "http"].compactMap { URL(string: "\($0)://\(gateway)/") }
        return try await find(descriptions: places, pages: pages)
    }

    public static func find(descriptions: [URL], pages: [URL]) async throws -> RouterWay {
        async let keyed = firstKeyed(pages)
        for place in descriptions { if let router = await StandardRouter.at(place) { return .standard(router) } }
        if let router = await keyed { return .keyed(router) }
        for page in pages.reversed() where await answers(page) { return .byHand(page) }
        throw RouterProblem.noRouter
    }

    /// Also for a router that offers the standard way and then turns it down.
    public static func firstKeyed(_ pages: [URL]) async -> KeyedRouter? {
        for page in pages {
            if await HuaweiRouter.lives(at: page) { return .huawei(page) }
            let (isTPLink, wantsName) = await TPLinkRouter.lives(at: page)
            if let kind = await ZTERouter.lives(at: page) { return .zte(page, kind) }
            if isTPLink { return .tpLink(page, wantsName: wantsName) }
        }
        return nil
    }

    private static func answers(_ page: URL) async -> Bool {
        let http = RouterHTTP(host: page.host ?? "", timeout: 4)
        defer { http.close() }
        return (try? await http.send(page)) != nil
    }
}

/// Calls out to the router and listens for where it keeps its description.
public enum RouterCall {
    private static let port: UInt16 = 1900
    private static let group = "239.255.255.250"
    private static let patience = 1.5

    static func descriptions(from gateway: String) -> [URL] {
        let line = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard line >= 0 else { return [] }
        defer { close(line) }
        var wait = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(line, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let call = "M-SEARCH * HTTP/1.1\r\nHOST: \(group):\(port)\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"
        for place in [gateway, group] {
            var to = sockaddr_in()
            to.sin_family = sa_family_t(AF_INET)
            to.sin_port = port.bigEndian
            to.sin_addr.s_addr = inet_addr(place)
            _ = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(line, call, call.utf8.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        var found: [URL] = []
        let end = Date().addingTimeInterval(patience)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < end && found.isEmpty {
            let count = recv(line, &buffer, buffer.count, 0)
            guard count > 0, let url = place(in: String(decoding: buffer[..<count], as: UTF8.self), gateway: gateway) else { continue }
            found.append(url)
        }
        return found
    }

    /// Other things at home answer too. Only the router's own word about itself counts.
    public static func place(in answer: String, gateway: String) -> URL? {
        answer.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("location:") }
            .flatMap { URL(string: $0.dropFirst("location:".count).trimmingCharacters(in: .whitespaces)) }
            .flatMap { $0.host == gateway && $0.scheme == "http" ? $0 : nil }
    }
}
