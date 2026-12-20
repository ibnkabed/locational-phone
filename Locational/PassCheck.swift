import Foundation
import CryptoKit

/// The subscription pass, pure checks (Foundation and CryptoKit only: tools/passcheck compiles them on macOS in CI).
/// A pass is `body.signature` (base64url): the body is JSON from the Locational Phone service, signed with Ed25519.
enum PassCheck {
    struct Payload: Equatable {
        let platform: String
        let iat: Int64
        let exp: Int64
    }

    static func base64url<S: StringProtocol>(_ text: S) -> Data? {
        var t = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    /// The payload when the service signed it and it is a phone pass; nil otherwise.
    static func read(_ token: String, publicKey: Data) -> Payload? {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let signature = base64url(parts[1]), let body = base64url(parts[0]),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: Data(parts[0].utf8)),
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["k"] as? String == "phone" else { return nil }
        return Payload(platform: json["p"] as? String ?? "",
                       iat: (json["iat"] as? NSNumber)?.int64Value ?? 0,
                       exp: (json["exp"] as? NSNumber)?.int64Value ?? 0)
    }

    /// The time to judge by (ms): never below the latest time seen, counted on with the uptime clock in the same boot,
    /// so turning the phone's clock back does not stretch a pass.
    static func now(wall: Int64, uptime: Int64, lastSeen: Int64, lastUptime: Int64) -> Int64 {
        max(wall, uptime >= lastUptime ? lastSeen + (uptime - lastUptime) : lastSeen)
    }

    static func valid(_ p: Payload?, platform: String, nowMs: Int64) -> Bool {
        guard let p else { return false }
        return p.platform == platform && nowMs / 1000 < p.exp
    }
}
