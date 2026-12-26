import Foundation

/// Why the address could not be changed.
public enum RouterProblem: Error, Equatable, Sendable {
    /// Nothing answered at the router's address.
    case noRouter
    /// The router answers, but takes no such request from an app.
    case notOffered
    case needsPassword
    case wrongPassword
    /// It said yes and stayed connected.
    case stayedOnline
    /// The connection did not come back.
    case stillOffline
    /// It was to be unplugged, and was not.
    case neverWentOff
}

/// A way to ask a router to let go of its connection and take it again.
public protocol RouterDoor: Sendable {
    /// The whole router goes off and comes back by itself, instead of only its line.
    var isWholeRestart: Bool { get }
    /// The address the router was given, when it tells.
    func address() async -> String?
    /// Nil when the router does not say.
    func isConnected() async -> Bool?
    func disconnect() async throws
    func reconnect() async throws
    /// Called when all is done, for a router that has to be left.
    func leave() async
}

public extension RouterDoor {
    var isWholeRestart: Bool { false }
    func leave() async {}
}

/// A router that wants to know who is asking.
public protocol KeyedDoor: RouterDoor {
    func signIn() async throws
}

/// A router whose own page has to be signed in to.
public enum KeyedRouter: Equatable, Sendable {
    case huawei(URL)
    /// Newer ones ask for a password and no name.
    case tpLink(URL, wantsName: Bool)
    case zte(URL, ZTERouter.Pages)

    public var wantsName: Bool { if case .tpLink(_, let wants) = self { wants } else { true } }

    public func door(user: String, password: String) -> any KeyedDoor {
        switch self {
        case .huawei(let page): HuaweiRouter(base: page, user: user, password: password)
        case .tpLink(let page, _): TPLinkRouter(base: page, user: user, password: password)
        case .zte(let page, let pages): ZTERouter(base: page, pages: pages, user: user, password: password)
        }
    }
}

/// Talks to the home router and to nothing else.
final class RouterHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    struct Answer {
        let status: Int
        let text: String
        let headers: [String: String]
    }

    static let longestAnswer = 2_000_000
    private let host: String
    private var session: URLSession!

    init(host: String, timeout: TimeInterval = 8) {
        self.host = host
        super.init()
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = timeout
        setup.timeoutIntervalForResource = timeout * 2
        setup.httpCookieStorage = nil
        setup.httpShouldSetCookies = false
        setup.requestCachePolicy = .reloadIgnoringLocalCacheData
        // A proxy or a VPN has no road to the router.
        setup.connectionProxyDictionary = [:]
        session = URLSession(configuration: setup, delegate: self, delegateQueue: nil)
    }

    /// The session holds its delegate until it is told to let go.
    func close() { session.finishTasksAndInvalidate() }

    func send(_ url: URL, method: String = "GET", body: String? = nil, headers: [String: String] = [:]) async throws -> Answer {
        guard url.host == host else { throw RouterProblem.noRouter }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse, data.count <= Self.longestAnswer else { throw RouterProblem.noRouter }
        let fields = http.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)".lowercased()] = "\($1.value)" }
        return Answer(status: http.statusCode, text: String(decoding: data, as: UTF8.self), headers: fields)
    }

    /// Where a router sends people after signing in is part of its answer.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    /// Routers sign their own certificates. That is accepted from this one address only.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.host == host, HomeAddress.isPrivate(host), let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

/// What kind of address a number is.
public enum HomeAddress {
    private static func parts(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
        return parts.count == 4 && parts.allSatisfy { (0...255).contains($0) } ? parts : nil
    }

    public static func isPrivate(_ text: String) -> Bool {
        guard let p = parts(text) else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }

    /// An address the internet can see. Homes behind a shared one (100.64…) do not have their own.
    public static func isPublic(_ text: String) -> Bool {
        guard let p = parts(text) else { return false }
        return !isPrivate(text) && p[0] != 0 && p[0] < 224 && !(p[0] == 100 && (64...127).contains(p[1]))
    }
}
