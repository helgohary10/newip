import CommonCrypto
import CryptoKit
import Foundation

/// How TP-Link's page seals what it sends: the words with a key made for the session, and that key with the router's own.
public struct TPLinkSeal: Sendable {
    public struct Lock: Equatable, Sendable {
        let modulus: String
        let exponent: String
        let count: Int
        public init(modulus: String, exponent: String, count: Int) { (self.modulus, self.exponent, self.count) = (modulus, exponent, count) }
    }

    private static let keyLength = 16
    private let lock: Lock
    private let key: String
    private let iv: String
    private let hash: String

    init(lock: Lock, user: String, password: String) {
        self.lock = lock
        let digits = { String((0..<Self.keyLength).map { _ in "0123456789".randomElement()! }) }
        (key, iv) = (digits(), digits())
        hash = Insecure.MD5.hash(data: Data((user + password).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func close(_ text: String, isSigningIn: Bool = false) -> (data: String, sign: String)? {
        guard let data = crypt(Data(text.utf8), kCCEncrypt)?.base64EncodedString() else { return nil }
        let words = (isSigningIn ? "key=\(key)&iv=\(iv)&" : "") + "h=\(hash)&s=\(lock.count + data.count)"
        return Self.sign(words, lock).map { (data, $0) }
    }

    func open(_ text: String) -> String? {
        Data(base64Encoded: text, options: .ignoreUnknownCharacters).flatMap { crypt($0, kCCDecrypt) }.map { String(decoding: $0, as: UTF8.self) }
    }

    private func crypt(_ data: Data, _ way: Int) -> Data? {
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128), count = 0
        let state = CCCrypt(CCOperation(way), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), Array(key.utf8), Self.keyLength, Array(iv.utf8), Array(data), data.count, &out, out.count, &count)
        return state == kCCSuccess ? Data(out[..<count]) : nil
    }

    /// The page signs in plain blocks as long as the router's key, filled up with zeros. The system offers no such short key.
    public static func sign(_ words: String, _ lock: Lock) -> String? {
        guard let modulus = BigNumber(hex: lock.modulus), let exponent = Int(lock.exponent, radix: 16), exponent > 0, modulus.isOdd else { return nil }
        let bytes = Array(words.utf8), size = lock.modulus.count / 2
        return stride(from: 0, to: bytes.count, by: size).map { start in
            let block = Array(bytes[start..<min(start + size, bytes.count)])
            return BigNumber(bytes: block + [UInt8](repeating: 0, count: size - block.count)).power(exponent, modulo: modulus).hex
        }.joined()
    }
}

/// Just enough arithmetic for the router's key. Parts are kept lowest first.
private struct BigNumber {
    private var parts: [UInt32]

    init(bytes: [UInt8]) {
        parts = stride(from: bytes.count, to: 0, by: -4).map { end in bytes[max(0, end - 4)..<end].reduce(0) { $0 << 8 | UInt32($1) } }
    }

    init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, !digits.isEmpty, digits.count % 8 == 0 else { return nil }
        self.init(bytes: stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }

    var hex: String { parts.reversed().map { String(format: "%08x", $0) }.joined() }
    var isOdd: Bool { parts.first.map { $0 & 1 == 1 } ?? false }

    private func isBelow(_ other: BigNumber) -> Bool {
        for place in parts.indices.reversed() where parts[place] != other.parts[place] { return parts[place] < other.parts[place] }
        return false
    }

    private func minus(_ other: BigNumber) -> BigNumber {
        var left = self, debt: Int64 = 0
        for place in parts.indices {
            let now = Int64(parts[place]) - Int64(other.parts[place]) - debt
            debt = now < 0 ? 1 : 0
            left.parts[place] = UInt32(truncatingIfNeeded: now)
        }
        return left
    }

    private func plus(_ other: BigNumber, modulo modulus: BigNumber) -> BigNumber {
        var sum = self, carry: UInt64 = 0
        for place in parts.indices {
            let now = UInt64(parts[place]) + UInt64(other.parts[place]) + carry
            carry = now >> 32
            sum.parts[place] = UInt32(truncatingIfNeeded: now)
        }
        return carry > 0 || !sum.isBelow(modulus) ? sum.minus(modulus) : sum
    }

    private func times(_ other: BigNumber, modulo modulus: BigNumber) -> BigNumber {
        var sum = BigNumber(bytes: [UInt8](repeating: 0, count: parts.count * 4))
        for part in parts.reversed() {
            for bit in (0..<32).reversed() {
                sum = sum.plus(sum, modulo: modulus)
                if part >> UInt32(bit) & 1 == 1 { sum = sum.plus(other, modulo: modulus) }
            }
        }
        return sum
    }

    func power(_ exponent: Int, modulo modulus: BigNumber) -> BigNumber {
        let base = isBelow(modulus) ? self : minus(modulus)
        return String(exponent, radix: 2).dropFirst().reduce(base) { sum, bit in
            let square = sum.times(sum, modulo: modulus)
            return bit == "1" ? square.times(base, modulo: modulus) : square
        }
    }
}
