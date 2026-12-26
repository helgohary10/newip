import Foundation

/// The way most routers offer to apps at home (UPnP). It needs no password.
public struct StandardRouter: RouterDoor {
    public let control: URL
    public let service: String
    private let http: RouterHTTP

    private static let services = ["WANIPConnection", "WANPPPConnection"]

    /// Reads the router's own description. Nil when it offers no connection to steer.
    public static func at(_ description: URL) async -> StandardRouter? {
        guard let host = description.host else { return nil }
        let http = RouterHTTP(host: host, timeout: 4)
        guard let answer = try? await http.send(description), answer.status == 200 else { http.close(); return nil }
        for found in offers(answer.text, from: description) {
            let router = StandardRouter(control: found.control, service: found.service, http: http)
            // Some list a service they do not run.
            if await router.isConnected() != nil { return router }
        }
        http.close()
        return nil
    }

    /// The services in a description that hold the connection.
    static func offers(_ xml: String, from description: URL) -> [(service: String, control: URL)] {
        let base = tag("URLBase", in: xml).flatMap(URL.init(string:)).flatMap { $0.host == description.host ? $0 : nil } ?? description
        return xml.components(separatedBy: "<service>").dropFirst().compactMap { block in
            guard let type = tag("serviceType", in: block), services.contains(where: { type.contains(":service:\($0):") }),
                  let path = tag("controlURL", in: block), let control = URL(string: path, relativeTo: base)?.absoluteURL,
                  // A description may not send the app anywhere but to the router itself.
                  control.host == description.host else { return nil }
            return (type, control)
        }
    }

    static func tag(_ name: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(name)>"), let close = xml.range(of: "</\(name)>", range: open.upperBound..<xml.endIndex) else { return nil }
        let text = xml[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func ask(_ action: String) async throws -> String {
        let body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:\(action) xmlns:u=\"\(service)\"></u:\(action)></s:Body></s:Envelope>"
        let answer = try await http.send(control, method: "POST", body: body, headers: ["Content-Type": "text/xml; charset=\"utf-8\"", "SOAPAction": "\"\(service)#\(action)\""])
        guard answer.status == 200 else { throw RouterProblem.notOffered }
        return answer.text
    }

    public func address() async -> String? {
        guard let text = try? await ask("GetExternalIPAddress"), let address = Self.tag("NewExternalIPAddress", in: text), address != "0.0.0.0" else { return nil }
        return address
    }

    public func isConnected() async -> Bool? {
        guard let text = try? await ask("GetStatusInfo"), let status = Self.tag("NewConnectionStatus", in: text) else { return nil }
        return status == "Connected"
    }

    public func disconnect() async throws { _ = try await ask("ForceTermination") }
    public func reconnect() async throws { _ = try await ask("RequestConnection") }
}
