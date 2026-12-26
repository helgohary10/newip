import CommonCrypto
import CryptoKit
import Foundation

/// The other end of a TP-Link router's page: opens what the app seals, with the key only the router has.
/// It works the numbers out in its own way, so that a mistake in the app is not made twice.
struct FakeTPLink {
    static let token = "feedbeef"
    private static let seq = 663_090_189
    // A short key pair made for this test. It opens nothing.
    static let modulus = "BCC32D7695F4D3D5"
    private static let secret: UInt64 = 0x764B5EBE61DDE1C1
    static var parameters: String { "var userSetting=2;\nvar ee=\"010001\";\nvar nn=\"\(modulus)\";\nvar seq=\"\(seq)\";\n$.ret=0;\n" }

    private var key = "", iv = "", hash = ""

    mutating func signIn(_ path: String, password: String) -> Bool {
        let fields = path.components(separatedBy: "?").last!.split(separator: "&").reduce(into: [String: String]()) { all, pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            all[parts[0]] = parts.count > 1 ? parts[1].removingPercentEncoding : ""
        }
        guard let data = fields["data"], let sign = fields["sign"], fields["Action"] == "1", fields["LoginStatus"] == "0" else { return false }
        let said = Self.read(sign).split(separator: "&").reduce(into: [String: String]()) { $0[String($1.prefix { $0 != "=" })] = String($1.drop { $0 != "=" }.dropFirst()) }
        let right = Insecure.MD5.hash(data: Data("admin\(password)".utf8)).map { String(format: "%02x", $0) }.joined()
        (key, iv, hash) = (said["key"] ?? "", said["iv"] ?? "", said["h"] ?? "")
        return hash == right && said["s"] == "\(Self.seq + data.count)" && Self.crypt(Data(base64Encoded: data), key, iv, kCCDecrypt).map { String(decoding: $0, as: UTF8.self) } == "admin\n\(password)"
    }

    /// Nil when the seal is not right.
    func open(_ body: String) -> String? {
        let lines = body.components(separatedBy: "\r\n")
        guard lines.count == 3, lines[0].hasPrefix("sign="), lines[1].hasPrefix("data=") else { return nil }
        let data = String(lines[1].dropFirst(5))
        guard Self.read(String(lines[0].dropFirst(5))) == "h=\(hash)&s=\(Self.seq + data.count)" else { return nil }
        return Self.crypt(Data(base64Encoded: data), key, iv, kCCDecrypt).map { String(decoding: $0, as: UTF8.self) }
    }

    func seal(_ text: String) -> String { Self.crypt(Data(text.utf8), key, iv, kCCEncrypt)?.base64EncodedString() ?? "" }

    private static func crypt(_ data: Data?, _ key: String, _ iv: String, _ way: Int) -> Data? {
        guard let data, key.utf8.count == 16, iv.utf8.count == 16 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count + 16), count = 0
        let state = CCCrypt(CCOperation(way), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), Array(key.utf8), 16, Array(iv.utf8), Array(data), data.count, &out, out.count, &count)
        return state == kCCSuccess ? Data(out[..<count]) : nil
    }

    // MARK: The signature

    private static func read(_ sign: String) -> String {
        let text = Array(sign), size = modulus.count, whole = UInt64(modulus, radix: 16)!
        guard !text.isEmpty, text.count % size == 0 else { return "" }
        let bytes = stride(from: 0, to: text.count, by: size).flatMap { start -> [UInt8] in
            let opened = power(UInt64(String(text[start..<start + size]), radix: 16) ?? 0, secret, whole)
            return withUnsafeBytes(of: opened.bigEndian, Array.init)
        }
        return String(decoding: bytes.filter { $0 != 0 }, as: UTF8.self)
    }

    private static func power(_ base: UInt64, _ exponent: UInt64, _ modulus: UInt64) -> UInt64 {
        let times = { (a: UInt64, b: UInt64) in modulus.dividingFullWidth(a.multipliedFullWidth(by: b)).remainder }
        return (0..<64).reversed().reduce(1) { sum, bit in
            let square = times(sum, sum)
            return exponent >> UInt64(bit) & 1 == 1 ? times(square, base) : square
        }
    }
}
