import Foundation
@testable import RouterKit

/// Changes the address of a pretend router. No real one is ever touched here.
enum RouterTests {
    static func run() async {
        tellsAddressesApart()
        listensToTheRouterOnly()
        findsTheLineThatCarriesTheInternet()
        signsWithAFullSizeKey()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await getsANewAddress() }
            group.addTask { await saysWhenTheAddressIsTheSame() }
            group.addTask { await keepsAskingUntilItIsBack() }
            group.addTask { await saysWhenTheRouterDidNothing() }
            group.addTask { await saysWhenItStaysOffline() }
            group.addTask { await noticesARouterThatReturnsByItself() }
            group.addTask { await reconnectsAfterBeingCancelled() }
            group.addTask { await neverFollowsARouterElsewhere() }
            group.addTask { await steersHuawei() }
            group.addTask { await triesAWrongPasswordOnce() }
            group.addTask { await signsInAgainWhenForgotten() }
            group.addTask { await steersTPLink() }
            group.addTask { await asksTPLinkForThePasswordItWants() }
            group.addTask { await triesAWrongTPLinkPasswordOnce() }
            group.addTask { await signsInToTPLinkAgain() }
            group.addTask { await leavesOtherRoutersToTheirPage() }
            for isMenu in [false, true] {
                group.addTask { await restartsZTE(isMenu: isMenu) }
                group.addTask { await triesAWrongZTEPasswordOnce(isMenu: isMenu) }
            }
            group.addTask { await saysWhenARestartDidNotHappen() }
            group.addTask { await watchesARouterUnpluggedByHand() }
            group.addTask { await saysWhenNobodyUnpluggedIt() }
        }
    }

    private static var quick: AddressChange.Pace {
        var pace = AddressChange.Pace()
        (pace.rest, pace.look, pace.looksForDrop, pace.tries, pace.looksPerTry) = (0.02, 0.01, 4, 4, 3)
        (pace.looksForOff, pace.looksForReturn) = (60, 200)
        return pace
    }

    private static func with(_ manners: FakeRouter.Manners, _ body: (FakeRouter, URL) async -> Void) async {
        guard let router = try? FakeRouter(manners) else { return check(false, "The pretend router starts") }
        let base = await router.start()
        await body(router, base)
        router.stop()
    }

    private static func change(_ door: any RouterDoor, _ router: FakeRouter) -> AddressChange { AddressChange(door: door, pace: quick) { router.seen } }

    private static func outcome(_ change: AddressChange, onStep: @Sendable (AddressChange.Step) -> Void = { _ in }) async -> Result<AddressChange.Result, RouterProblem> {
        do { return .success(try await change.run(onStep: onStep)) } catch { return .failure(error as? RouterProblem ?? .noRouter) }
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [AddressChange.Step] = []
        func add(_ step: AddressChange.Step) { lock.withLock { stored.append(step) } }
        var all: [AddressChange.Step] { lock.withLock { stored } }
    }

    private static func tellsAddressesApart() {
        check(HomeAddress.isPublic("203.0.113.2") && !HomeAddress.isPublic("192.168.1.1") && !HomeAddress.isPublic("100.70.1.1") && !HomeAddress.isPublic("0.0.0.0") && !HomeAddress.isPublic("1.2.3"), "Only an address the internet can see counts as one")
        check(HomeAddress.isPrivate("192.168.1.1") && HomeAddress.isPrivate("10.0.0.1") && HomeAddress.isPrivate("172.20.1.1") && !HomeAddress.isPrivate("172.40.1.1") && !HomeAddress.isPrivate("8.8.8.8"), "A router at home is told from one that is not")
        check(PublicAddress.address(in: "fl=1\nip=203.0.113.2\nts=3") == "203.0.113.2" && PublicAddress.address(in: "ip=<html>") == nil, "The address is read out of the answer, and nothing else is")
    }

    private static func listensToTheRouterOnly() {
        let answer = { (place: String) in "HTTP/1.1 200 OK\r\nLOCATION: \(place)\r\n\r\n" }
        check(RouterCall.place(in: answer("http://192.168.1.1:1900/gatedesc.xml"), gateway: "192.168.1.1")?.port == 1900, "The router says where its description is")
        check(RouterCall.place(in: answer("http://192.168.1.50/tv.xml"), gateway: "192.168.1.1") == nil, "A television that answers is not the router")
    }

    private static func findsTheLineThatCarriesTheInternet() {
        let first = "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1"
        check(HuaweiRouter.line(in: "\"\(first)\",\"1_VOIP\",\"\(FakeRouter.line)\",\"2_INTERNET\"") == FakeRouter.line, "The internet line is told from the phone line")
        check(HuaweiRouter.line(in: "\"\(first)\"") == first && HuaweiRouter.line(in: "nothing") == nil, "One line is the line; no line is none")
    }

    /// The answer was worked out by another program, for a key as long as a real router's.
    private static func signsWithAFullSizeKey() {
        let lock = TPLinkSeal.Lock(modulus: "C13AD6104E36B21F333BC0084A5572D374E34402313E234C79AC232B322E035C34873266317C37670C02A93976D94543DE7E84967454E712B2790E587CD0E1EB", exponent: "010001", count: 0)
        let words = "key=1234567890123456&iv=6543210987654321&h=0123456789abcdef0123456789abcdef&s=663090213"
        check(TPLinkSeal.sign(words, lock) == "0e558915dca3bd88de014712f91767ae47605a45bb03c9fb18329adc715962c804a8b3fd41973753c80cff25600d6cc761ec0dc496d9940b5300bf2d0312f9e3a106dfb8782d88429a5107b709d8d11dc7c5d0f43da4283bccd717931dfae3b658f780646615f0c426f0a7743bc8d48053c579207bd162ca4682a7b28cb4620f", "A TP-Link router's full key signs the way its page does")
    }

    private static func getsANewAddress() async {
        await with(.init()) { router, base in
            guard case .standard(let door)? = try? await RouterFinder.find(descriptions: [base.appendingPathComponent("missing.xml"), base.appendingPathComponent("desc.xml")], pages: [base]) else { return check(false, "The router is found by its description") }
            let steps = Steps()
            let result = await outcome(change(door, router)) { steps.add($0) }
            check(result == .success(.init(before: "203.0.113.2", after: "203.0.113.79")), "The router lets go, comes back, and has a new address")
            check(steps.all == AddressChange.Step.allCases, "Every step is shown, in order")
            let asked = router.requests
            check((asked.firstIndex(of: "ForceTermination") ?? 9) < (asked.firstIndex(of: "RequestConnection") ?? 0), "It is asked back only after it let go")
        }
    }

    private static func saysWhenTheAddressIsTheSame() async {
        var manners = FakeRouter.Manners()
        manners.givesNewAddress = false
        await with(manners) { router, base in
            guard let door = await StandardRouter.at(base.appendingPathComponent("desc.xml")) else { return check(false, "The router is found") }
            let result = try? await change(door, router).run { _ in }
            check(result?.isNew == false && router.isOnline, "When the provider gives the same address, that is what is said")
        }
    }

    private static func keepsAskingUntilItIsBack() async {
        var manners = FakeRouter.Manners()
        manners.refusals = 2
        await with(manners) { router, base in
            guard let door = await StandardRouter.at(base.appendingPathComponent("desc.xml")) else { return check(false, "The router is found") }
            let result = try? await change(door, router).run { _ in }
            check(result?.isNew == true && router.requests.filter { $0 == "RequestConnection" }.count == 3, "A router that is not ready is asked again")
        }
    }

    private static func saysWhenTheRouterDidNothing() async {
        var manners = FakeRouter.Manners()
        manners.ignoresDisconnect = true
        await with(manners) { router, base in
            guard let door = await StandardRouter.at(base.appendingPathComponent("desc.xml")) else { return check(false, "The router is found") }
            let result = await outcome(change(door, router))
            check(result == .failure(.stayedOnline) && router.isOnline, "A yes that changed nothing is not called a success")
        }
    }

    private static func saysWhenItStaysOffline() async {
        var manners = FakeRouter.Manners()
        manners.comesBack = false
        await with(manners) { router, base in
            guard let door = await StandardRouter.at(base.appendingPathComponent("desc.xml")) else { return check(false, "The router is found") }
            let result = await outcome(change(door, router))
            check(result == .failure(.stillOffline) && router.requests.filter { $0 == "RequestConnection" }.count == quick.tries, "It says so when the internet does not come back, after trying it all")
        }
    }

    private static func noticesARouterThatReturnsByItself() async {
        var manners = FakeRouter.Manners()
        manners.returnsByItself = true
        await with(manners) { router, base in
            guard let door = await StandardRouter.at(base.appendingPathComponent("desc.xml")) else { return check(false, "The router is found") }
            let result = try? await change(door, router).run { _ in }
            check(result?.after == "203.0.113.79" && result?.isNew == true, "A router that is back before it is asked counts too")
        }
    }

    private static func reconnectsAfterBeingCancelled() async {
        await with(.init()) { router, base in
            guard let door = await StandardRouter.at(base.appendingPathComponent("desc.xml")) else { return check(false, "The router is found") }
            // The app runs it on its own, so that a closed page cannot stop it halfway.
            let change = change(door, router)
            let page = Task { await Task.detached { try? await change.run { _ in } }.value }
            page.cancel()
            _ = await page.value
            check(router.isOnline, "Leaving the page never leaves the house offline")
        }
    }

    private static func neverFollowsARouterElsewhere() async {
        var manners = FakeRouter.Manners()
        manners.pointsElsewhere = true
        await with(manners) { _, base in
            let door = await StandardRouter.at(base.appendingPathComponent("desc.xml"))
            check(door == nil, "A description that points outside the house is not followed")
        }
    }

    private static func huawei(_ change: (inout FakeRouter.Manners) -> Void = { _ in }) -> FakeRouter.Manners {
        var manners = FakeRouter.Manners()
        (manners.speaksStandard, manners.isHuawei) = (false, true)
        change(&manners)
        return manners
    }

    private static func steersHuawei() async {
        await with(huawei()) { router, base in
            guard case .keyed(.huawei(let page))? = try? await RouterFinder.find(descriptions: [base.appendingPathComponent("desc.xml")], pages: [base]) else { return check(false, "A Huawei router is recognised") }
            check(!router.requests.contains("login"), "Recognising it signs in nowhere")
            let result = await outcome(change(HuaweiRouter(base: page, user: "admin", password: FakeRouter.password), router))
            check(result == .success(.init(before: "203.0.113.2", after: "203.0.113.79")), "A Huawei router changes its address with its password")
            check(router.requests == ["login", "0 right line", "1 right line"], "It signs in once, and turns only the internet line off and on")
        }
    }

    private static func triesAWrongPasswordOnce() async {
        await with(huawei()) { router, base in
            let door = HuaweiRouter(base: base, user: "admin", password: "wrong")
            var problem: RouterProblem?
            do { try await door.signIn() } catch { problem = error as? RouterProblem }
            check(problem == .wrongPassword && router.requests == ["login"] && router.isOnline, "A wrong password is tried once, so that the router does not lock")
        }
    }

    private static func signsInAgainWhenForgotten() async {
        await with(huawei { $0.dropsSession = true }) { router, base in
            let result = await outcome(change(HuaweiRouter(base: base, user: "admin", password: FakeRouter.password), router))
            check((try? result.get().isNew) == true && router.requests.filter { $0 == "login" }.count == 2, "It signs in again when the router forgot it, and brings the internet back")
        }
    }

    private static func tpLink(_ change: (inout FakeRouter.Manners) -> Void = { _ in }) -> FakeRouter.Manners {
        var manners = FakeRouter.Manners()
        (manners.isTPLink, manners.refusesApps) = (true, true)
        change(&manners)
        return manners
    }

    private static func steersTPLink() async {
        await with(tpLink()) { router, base in
            let result = await outcome(change(TPLinkRouter(base: base, user: "admin", password: FakeRouter.password), router))
            check(result == .success(.init(before: "203.0.113.2", after: "203.0.113.79")), "A TP-Link router changes its address with its password")
            check(router.requests == ["login", "ACT_PPP_DISCONN right line", "ACT_PPP_CONN right line", "logout"], "It turns only the internet line off and on, and leaves the router's page free")
        }
    }

    private static func asksTPLinkForThePasswordItWants() async {
        await with(tpLink()) { router, base in
            guard case .standard(let door)? = try? await RouterFinder.find(descriptions: [base.appendingPathComponent("desc.xml")], pages: [base]) else { return check(false, "It offers the standard way") }
            let result = await outcome(change(door, router))
            check(result == .failure(.notOffered) && router.isOnline, "A router that turns apps down stays online")
            let keyed = await RouterFinder.firstKeyed([base])
            check(keyed == .tpLink(base, wantsName: false) && !router.requests.contains("login"), "Its own page is found, asking for a password and no name")
        }
    }

    private static func triesAWrongTPLinkPasswordOnce() async {
        await with(tpLink()) { router, base in
            var problem: RouterProblem?
            do { try await TPLinkRouter(base: base, user: "admin", password: "wrong").signIn() } catch { problem = error as? RouterProblem }
            check(problem == .wrongPassword && router.requests == ["login"] && router.isOnline, "A wrong TP-Link password is tried once")
        }
    }

    private static func signsInToTPLinkAgain() async {
        await with(tpLink { $0.dropsSession = true }) { router, base in
            let result = await outcome(change(TPLinkRouter(base: base, user: "admin", password: FakeRouter.password), router))
            check((try? result.get().isNew) == true && router.requests.filter { $0 == "login" }.count == 2, "A TP-Link router that forgot the app is signed in to again, and the internet comes back")
        }
    }

    private static func zte(_ isMenu: Bool, _ change: (inout FakeRouter.Manners) -> Void = { _ in }) -> FakeRouter.Manners {
        var manners = FakeRouter.Manners()
        manners.zteMenu = isMenu
        change(&manners)
        return manners
    }

    private static func restartsZTE(isMenu: Bool) async {
        let name = isMenu ? "A newer ZTE router" : "A ZTE router"
        await with(zte(isMenu)) { router, base in
            guard let keyed = await RouterFinder.firstKeyed([base]), keyed == .zte(base, isMenu ? .menu : .files) else { return check(false, "\(name) is recognised") }
            check(keyed.wantsName && !router.requests.contains("login"), "\(name) is recognised, and recognising it signs in nowhere")
            let steps = Steps()
            let result = await outcome(change(keyed.door(user: "admin", password: FakeRouter.password), router)) { steps.add($0) }
            check(result == .success(.init(before: "203.0.113.2", after: "203.0.113.79")), "\(name) restarts and comes back with a new address")
            check(router.requests == ["login", "restart"] && steps.all == AddressChange.Step.allCases, "\(name) is asked once, and its old address is not taken for a new one")
        }
    }

    private static func triesAWrongZTEPasswordOnce(isMenu: Bool) async {
        await with(zte(isMenu)) { router, base in
            var problem: RouterProblem?
            do { try await ZTERouter(base: base, pages: isMenu ? .menu : .files, user: "admin", password: "wrong").signIn() } catch { problem = error as? RouterProblem }
            check(problem == .wrongPassword && router.requests == ["login"] && router.isOnline, "A wrong ZTE password is tried once")
        }
    }

    private static func saysWhenARestartDidNotHappen() async {
        await with(zte(false) { $0.ignoresDisconnect = true }) { router, base in
            let result = await outcome(change(ZTERouter(base: base, pages: .files, user: "admin", password: FakeRouter.password), router))
            check(result == .failure(.neverWentOff) && router.isOnline, "A router that said yes and did not restart is not called a new address")
        }
    }

    private static func watchesARouterUnpluggedByHand() async {
        await with(FakeRouter.Manners()) { router, _ in
            let result = await outcome(change(HandDoor(), router)) { if $0 == .disconnecting { DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { router.unplugByHand() } } }
            check(result == .success(.init(before: "203.0.113.2", after: "203.0.113.79")) && router.requests.isEmpty, "Any router can be unplugged by hand, and the new address is seen without asking the router for anything")
        }
    }

    private static func saysWhenNobodyUnpluggedIt() async {
        await with(FakeRouter.Manners()) { router, _ in
            let result = await outcome(change(HandDoor(), router))
            check(result == .failure(.neverWentOff), "It says so when nobody unplugged the router")
        }
    }

    private static func leavesOtherRoutersToTheirPage() async {
        var manners = FakeRouter.Manners()
        manners.speaksStandard = false
        await with(manners) { _, base in
            var isByHand = false
            if case .byHand? = try? await RouterFinder.find(descriptions: [base.appendingPathComponent("desc.xml")], pages: [base]) { isByHand = true }
            check(isByHand, "A router that offers neither way is left to its own page")
        }
        var problem: RouterProblem?
        do { _ = try await RouterFinder.find(descriptions: [], pages: [URL(string: "http://127.0.0.1:9/")!]) } catch { problem = error as? RouterProblem }
        check(problem == .noRouter, "No router is said to be no router")
    }
}
