import CryptoKit
import Foundation

/// Pure-Swift RFC 6238 TOTP (HMAC-SHA1) generator for JumpServer / SSH MFA verification.
public enum TOTPGenerator {
    public struct Code: Equatable, Sendable {
        public let digits: String
        public let remainingSeconds: Int
        public let period: Int

        public init(digits: String, remainingSeconds: Int, period: Int = 30) {
            self.digits = digits
            self.remainingSeconds = remainingSeconds
            self.period = period
        }
    }

    /// Accepts either a raw Base32 secret (`JBSWY3DPEHPK3PXP`) or an `otpauth://totp/...` URI.
    public static func generate(secretOrURI: String, at date: Date = Date()) -> Code? {
        let parsed = parse(secretOrURI: secretOrURI)
        guard let secretData = decodeBase32(parsed.secret), !secretData.isEmpty else {
            return nil
        }

        let period = max(1, parsed.period)
        let digitCount = min(max(6, parsed.digits), 8)
        let epochSeconds = Int(date.timeIntervalSince1970)
        let counter = UInt64(epochSeconds / period)
        let remaining = period - (epochSeconds % period)

        var counterBE = counter.bigEndian
        let counterData = Data(bytes: &counterBE, count: MemoryLayout<UInt64>.size)

        let key = SymmetricKey(data: secretData)
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: key)
        let macBytes = Array(mac)

        let offset = Int(macBytes[macBytes.count - 1] & 0x0F)
        let binary =
            (UInt32(macBytes[offset] & 0x7F) << 24)
            | (UInt32(macBytes[offset + 1]) << 16)
            | (UInt32(macBytes[offset + 2]) << 8)
            | UInt32(macBytes[offset + 3])

        var mod: UInt32 = 1
        for _ in 0..<digitCount { mod *= 10 }
        let otp = binary % mod
        let formatted = String(format: "%0\(digitCount)u", otp)
        return Code(digits: formatted, remainingSeconds: remaining, period: period)
    }

    private static func parse(secretOrURI: String) -> (secret: String, digits: Int, period: Int) {
        let trimmed = secretOrURI.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://"),
           let components = URLComponents(string: trimmed) {
            let items = components.queryItems ?? []
            let secret = items.first(where: { $0.name.lowercased() == "secret" })?.value ?? ""
            let digits = items.first(where: { $0.name.lowercased() == "digits" })?.value.flatMap(Int.init) ?? 6
            let period = items.first(where: { $0.name.lowercased() == "period" })?.value.flatMap(Int.init) ?? 30
            return (secret, digits, period)
        }
        return (trimmed, 6, 30)
    }

    public static func decodeBase32(_ input: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (idx, ch) in alphabet.enumerated() {
            lookup[ch] = UInt8(idx)
        }

        let cleaned = input.uppercased().filter { !$0.isWhitespace && $0 != "=" && $0 != "-" }
        guard !cleaned.isEmpty else { return nil }

        var buffer: UInt32 = 0
        var bitsLeft: Int = 0
        var output = Data()

        for ch in cleaned {
            guard let val = lookup[ch] else { return nil }
            buffer = (buffer << 5) | UInt32(val)
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                output.append(UInt8((buffer >> bitsLeft) & 0xFF))
            }
        }
        return output
    }
}
