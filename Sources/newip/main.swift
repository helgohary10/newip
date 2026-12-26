import Foundation
import RouterKit

let usage = """
newip: ask your home router for a new public IP address.

  newip            change the address
  newip --check    only look: which router, which address (changes nothing)
  newip --by-hand  you unplug the router, newip watches
  newip --yes      do not ask before cutting the connection
"""

let flags = Set(CommandLine.arguments.dropFirst())
guard flags.isSubset(of: ["--check", "--by-hand", "--yes"]) else {
    print(usage)
    exit(flags.isSubset(of: ["-h", "--help"]) ? 0 : 2)
}

func say(_ problem: Error) -> String {
    switch problem as? RouterProblem {
    case .noRouter: "No router answered."
    case .notOffered: "This router takes no such request. Try: newip --by-hand"
    case .needsPassword: "The router's password is needed."
    case .wrongPassword: "Wrong name or password. It was tried once, so the router does not lock."
    case .stayedOnline: "The router said yes and stayed connected. Try: newip --by-hand"
    case .stillOffline: "The connection did not come back. Restart the router."
    case .neverWentOff: "The router did not go off."
    case nil: "Failed: \(problem.localizedDescription)"
    }
}

func confirm() {
    guard !flags.contains("--yes") else { return }
    print("This cuts the internet for everyone at home for a few minutes. Go on? [y/N] ", terminator: "")
    guard readLine()?.lowercased() == "y" else { exit(0) }
}

func change(_ door: any RouterDoor, byHand: Bool = false) async throws {
    // Stopping halfway could leave the line down. By hand, nothing was asked of the router, so Ctrl-C is safe.
    if !byHand { signal(SIGINT, SIG_IGN) }
    let result = try await AddressChange(door: door).run { step in
        switch step {
        case .reaching: print("Looking at the address…")
        case .disconnecting: print(byHand ? "Unplug the router now, then plug it back in." : "Asking the router to let go…")
        case .waiting: print("Waiting…")
        case .reconnecting: print("Waiting for the internet to come back…")
        }
    }
    print(result.isNew ? "New address: \(result.after)" : "Back online. Address: \(result.after) (your provider may give the same one)")
}

func signedIn(_ router: KeyedRouter) async throws {
    var user = "admin"
    if router.wantsName {
        print("Router page user name [admin]: ", terminator: "")
        if let typed = readLine(), !typed.isEmpty { user = typed }
    }
    guard let typed = getpass("Router page password (not the Wi-Fi one, not saved): ") else { throw RouterProblem.needsPassword }
    let door = router.door(user: user, password: String(cString: typed))
    try await door.signIn()
    try await change(door)
}

do {
    if flags.contains("--by-hand") {
        try await change(HandDoor(), byHand: true)
        exit(0)
    }
    guard let gateway = RouterFinder.gateway() else { throw RouterProblem.noRouter }
    let way = try await RouterFinder.find(gateway: gateway)
    if flags.contains("--check") {
        let address = await PublicAddress.seen() ?? "unknown"
        print("Router: \(gateway)\nPublic address: \(address)")
        switch way {
        case .standard: print("Way: UPnP, no password")
        case .keyed: print("Way: the router's own page, with its password")
        case .byHand: print("Way: by hand (newip --by-hand)")
        }
        exit(0)
    }
    confirm()
    switch way {
    case .standard(let door):
        do { try await change(door) } catch let problem as RouterProblem where problem == .notOffered || problem == .stayedOnline {
            // Some routers offer UPnP and then turn it down.
            let pages = ["https", "http"].compactMap { URL(string: "\($0)://\(gateway)/") }
            guard let router = await RouterFinder.firstKeyed(pages) else { throw problem }
            try await signedIn(router)
        }
    case .keyed(let router): try await signedIn(router)
    case .byHand: throw RouterProblem.notOffered
    }
} catch {
    print(say(error))
    exit(1)
}
