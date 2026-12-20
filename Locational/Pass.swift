import Foundation
import SwiftUI

/// Locational is the Locational Phone subscription: it changes the location only while it holds a pass from the
/// Locational Phone service, signed and valid 3 days. Locational Phone for Windows enters the key, binds it to this
/// iPhone and puts the first pass inside the app (pass.txt in the bundle) when it signs and installs it; the app renews
/// it online by itself about once a day. Once the subscription ends the service refuses, and the app stops within the
/// pass's 3 days (and Apple's 7-day signature ends too).
/// Debug builds (the simulator UI test) need no pass.
@MainActor
final class Pass: ObservableObject {
    static let shared = Pass()
    static let service = "https://locational-phone.pages.dev"
    private static let publicKey = Data(base64Encoded: "ixSd0JaiVCXn2eE/gEQ04yypOe8+bm95BoY2iK/mKOw=")!
    private static let renewAfter: Int64 = 20 * 3600
    private static let definite: Set<String> = ["key_invalid", "key_other_phone", "sub_inactive", "license_needed"]
    #if DEBUG
    static let required = false
    #else
    static let required = true
    #endif

    @Published private(set) var ok = !Pass.required
    @Published private(set) var reason = ""
    private let defaults = UserDefaults.standard

    private init() {
        if let url = Bundle.main.url(forResource: "pass", withExtension: "txt"),
           let token = try? String(contentsOf: url, encoding: .utf8) {
            _ = accept(token)
        }
        _ = check()
    }

    private func now() -> Int64 {
        let wall = Int64(Date().timeIntervalSince1970 * 1000)
        let uptime = Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
        let lastUptime = defaults.object(forKey: "pass.seenUptime") as? Int64 ?? Int64.max
        let t = PassCheck.now(wall: wall, uptime: uptime, lastSeen: defaults.object(forKey: "pass.seen") as? Int64 ?? 0,
                              lastUptime: lastUptime)
        defaults.set(t, forKey: "pass.seen")
        defaults.set(uptime, forKey: "pass.seenUptime")
        return t
    }

    private var held: PassCheck.Payload? {
        defaults.string(forKey: "pass.token").flatMap { PassCheck.read($0, publicKey: Self.publicKey) }
    }

    /// Whether the app may change the location now.
    @discardableResult
    func check() -> Bool {
        guard Self.required else { return true }
        let valid = PassCheck.valid(held, platform: "ios", nowMs: now())
        ok = valid
        reason = valid ? "" : (defaults.string(forKey: "pass.reason") ?? "")
        return valid
    }

    /// Takes a genuine pass that is not older than the one held.
    func accept(_ token: String) -> Bool {
        guard let p = PassCheck.read(token, publicKey: Self.publicKey), p.platform == "ios" else { return false }
        if let h = held, h.iat > p.iat { return false }
        defaults.set(token.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "pass.token")
        defaults.removeObject(forKey: "pass.reason")
        let seen = defaults.object(forKey: "pass.seen") as? Int64 ?? 0
        defaults.set(max(seen, p.iat * 1000), forKey: "pass.seen")
        check()
        return true
    }

    /// Renews the pass online when it is a day old or no longer valid. Never throws.
    func renewIfDue() async {
        guard Self.required, let token = defaults.string(forKey: "pass.token") else { return }
        if let p = held, check(), now() / 1000 - p.iat < Self.renewAfter { return }
        var request = URLRequest(url: URL(string: Self.service + "/api/pass")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["pass": token])
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { check(); return }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let server = (json["now"] as? NSNumber)?.int64Value {
            let seen = defaults.object(forKey: "pass.seen") as? Int64 ?? 0
            defaults.set(max(seen, server * 1000), forKey: "pass.seen")
        }
        let reason = json["reason"] as? String ?? ""
        if (200..<300).contains(code), let fresh = json["pass"] as? String {
            _ = accept(fresh)
        } else if Self.definite.contains(reason) || code == 401 {
            defaults.removeObject(forKey: "pass.token")
            defaults.set(reason.isEmpty ? "key_invalid" : reason, forKey: "pass.reason")
        }
        check()
    }

    var explanation: String {
        switch reason {
        case "sub_inactive": return "Your Locational Phone subscription has ended, so Locational has stopped. Renew it, then install the app again from Locational Phone for Windows."
        case "key_invalid", "key_other_phone", "license_needed": return "This Locational Phone key is not valid. Install the app from Locational Phone for Windows with an active key."
        default: return "Locational works with a Locational Phone subscription. Connect the iPhone to the internet to renew its pass, or install it again from Locational Phone for Windows."
        }
    }
}

/// Shown instead of the app while it holds no valid subscription pass.
struct LockedView: View {
    @ObservedObject private var pass = Pass.shared
    @State private var checking = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "location.circle.fill").font(.system(size: 56)).foregroundStyle(brandBlue)
            Text("Locational Phone").font(.title2.weight(.semibold))
            Text(pass.explanation).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button(checking ? "Checking…" : "Check now") {
                checking = true
                Task { await pass.renewIfDue(); checking = false }
            }
            .buttonStyle(.borderedProminent)
            .disabled(checking)
        }
        .padding(28)
        .accessibilityIdentifier("locked")
    }
}
