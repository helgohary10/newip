import Foundation

/// Lets go of the connection, waits, and takes it again. The provider usually gives another address.
public struct AddressChange: Sendable {
    public enum Step: Int, CaseIterable, Sendable { case reaching, disconnecting, waiting, reconnecting }

    public struct Result: Equatable, Sendable {
        public let before: String?
        public let after: String
        public var isNew: Bool { before != nil && before != after }
        public init(before: String?, after: String) { (self.before, self.after) = (before, after) }
    }

    public struct Pace: Sendable {
        /// How long the provider needs to see the line as closed.
        public var rest = 8.0
        /// Between two looks at the connection.
        public var look = 1.0
        public var looksForDrop = 10
        public var tries = 6
        public var looksPerTry = 15
        /// A router that restarts, or that a person unplugs, takes minutes.
        public var looksForOff = 180
        public var looksForReturn = 300
        public init() {}
    }

    private let door: any RouterDoor
    private let seen: @Sendable () async -> String?
    private let pace: Pace

    /// `seen` is the address the internet sees, for routers that do not know it.
    public init(door: any RouterDoor, pace: Pace = Pace(), seen: @escaping @Sendable () async -> String? = { await PublicAddress.seen() }) {
        (self.door, self.pace, self.seen) = (door, pace, seen)
    }

    private func address() async -> String? {
        if let own = await door.address(), HomeAddress.isPublic(own) { return own }
        return await seen()
    }

    /// For a look on its own, outside a change.
    public func look() async -> String? {
        let found = await address()
        await door.leave()
        return found
    }

    /// Never leaves on its own while the line is down: whatever goes wrong, it asks for the connection back.
    public func run(onStep: @Sendable (Step) -> Void) async throws -> Result {
        try await leaving { try await change(onStep: onStep) }
    }

    /// Only asks for the connection, for a line that is already down.
    public func bringBack() async throws -> String { try await leaving { try await connect() } }

    private func leaving<Outcome>(_ work: () async throws -> Outcome) async throws -> Outcome {
        do {
            let outcome = try await work()
            await door.leave()
            return outcome
        } catch {
            await door.leave()
            throw error
        }
    }

    private func change(onStep: @Sendable (Step) -> Void) async throws -> Result {
        onStep(.reaching)
        let before = await address()
        onStep(.disconnecting)
        if door.isWholeRestart { return try await restart(from: before, onStep: onStep) }
        do { try await door.disconnect() } catch {
            try? await door.reconnect()
            throw error
        }
        if let already = try await waitForDrop(from: before) { return Result(before: before, after: already) }
        onStep(.waiting)
        await pause(pace.rest)
        onStep(.reconnecting)
        return Result(before: before, after: try await connect())
    }

    private func restart(from before: String?, onStep: @Sendable (Step) -> Void) async throws -> Result {
        try await door.disconnect()
        if let already = try await waitUntilOff(from: before) { return Result(before: before, after: already) }
        onStep(.waiting)
        await pause(pace.rest)
        onStep(.reconnecting)
        return Result(before: before, after: try await connect())
    }

    /// Gives an address when it was off and back between two looks.
    private func waitUntilOff(from before: String?) async throws -> String? {
        var missed = 0
        for _ in 0..<pace.looksForOff {
            await pause(pace.look)
            guard let now = await address() else {
                missed += 1
                // One lost answer is not a router going off.
                if missed == 2 { return nil }
                continue
            }
            missed = 0
            if let before, now != before { return now }
        }
        throw RouterProblem.neverWentOff
    }

    private func connect() async throws -> String {
        if door.isWholeRestart {
            for _ in 0..<pace.looksForReturn {
                if let after = await address() { return after }
                await pause(pace.look)
            }
            throw RouterProblem.stillOffline
        }
        for _ in 0..<pace.tries {
            try? await door.reconnect()
            for _ in 0..<pace.looksPerTry {
                await pause(pace.look)
                if await door.isConnected() != false, let after = await address() { return after }
            }
        }
        throw RouterProblem.stillOffline
    }

    /// Gives an address when the router came back by itself with a new one.
    private func waitForDrop(from before: String?) async throws -> String? {
        for _ in 0..<pace.looksForDrop {
            guard let isConnected = await door.isConnected() else { return nil }
            if !isConnected { return nil }
            if let now = await address(), let before, now != before { return now }
            await pause(pace.look)
        }
        try? await door.reconnect()
        throw RouterProblem.stayedOnline
    }

    /// Goes on for its full length even when the work around it was cancelled: the line is down meanwhile.
    private func pause(_ seconds: Double) async {
        await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done.resume() } }
    }
}

public enum PublicAddress {
    private static let page = URL(string: "https://1.1.1.1/cdn-cgi/trace")!

    /// The address the internet sees this Mac at.
    public static func seen() async -> String? {
        // A new session each time: an old connection would still belong to the old address.
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 4
        setup.timeoutIntervalForResource = 6
        let session = URLSession(configuration: setup)
        defer { session.invalidateAndCancel() }
        guard let (data, _) = try? await session.data(from: page) else { return nil }
        return address(in: String(decoding: data, as: UTF8.self))
    }

    public static func address(in text: String) -> String? {
        text.split(separator: "\n").first { $0.hasPrefix("ip=") }.map { String($0.dropFirst(3)) }.flatMap { HomeAddress.isPublic($0) ? $0 : nil }
    }
}
