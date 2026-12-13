// Checks Locational/PassCheck.swift on macOS (build.yml): swiftc Locational/PassCheck.swift tools/passcheck/main.swift
// A test key and passes made with it (never the service's key).
import Foundation

let key = Data(base64Encoded: "wsA3KWH3RGA5esGTuh3DVm+6b0b3p/G/uwNJIrR9258=")!
let android = "eyJrIjoicGhvbmUiLCJtIjoiYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYSIsInAiOiJhbmRyb2lkIiwiZWsiOiJ4IiwiaWF0IjoxODAwMDAwMDAwLCJleHAiOjE4MDAyNTkyMDB9.Tgwac6KUR61zwQZYmjqh3TgWCD7VOXY33IKJnxL4zAPfEqdwhvgJIQjTIFmuRyX5_YdcXRwso3rhN43fcQCXCg"
let ios = "eyJrIjoicGhvbmUiLCJtIjoiYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYSIsInAiOiJpb3MiLCJlayI6IngiLCJpYXQiOjE4MDAwMDAwMDAsImV4cCI6MTgwMDI1OTIwMH0.qFb3vM_JnQqwbwgUQ4A280W6P6P9VCAz2iQ0MkMtv0ObaspfUjgm_gm1be4YXUtuQNTBQ23pdKRT8fRxPeXFAA"
let pcToken = "eyJrIjoibGljZW5zZSIsIm0iOiJhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhIiwiZXhwIjoxODAwMjU5MjAwLCJpYXQiOjE4MDAwMDAwMDB9.ejVSdeg4tOlsaRDOUqVK-NYGXBVo4Kw5K2uOqtGxOwRFcxMaT7fQvgncIdSyG_vclKK-NznoOA4acZ_8TzHiCA"

var failed = 0
func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failed += 1 } }

let p = PassCheck.read(ios, publicKey: key)
expect(p == PassCheck.Payload(platform: "ios", iat: 1800000000, exp: 1800259200), "a genuine pass is read")
expect(PassCheck.valid(p, platform: "ios", nowMs: 1800259199_000), "valid before its end")
expect(!PassCheck.valid(p, platform: "ios", nowMs: 1800259200_000), "not valid at its end")
expect(!PassCheck.valid(PassCheck.read(android, publicKey: key), platform: "ios", nowMs: 1800000000_000), "an Android pass does not open the iPhone app")
let parts = ios.split(separator: ".")
let longer = String(data: PassCheck.base64url(parts[0])!, encoding: .utf8)!.replacingOccurrences(of: "1800259200", with: "1900259200")
let altered = Data(longer.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
expect(PassCheck.read(altered + "." + parts[1], publicKey: key) == nil, "an altered pass is refused")
expect(PassCheck.read(pcToken, publicKey: key) == nil, "a PC token is not a phone pass")
expect(PassCheck.read("junk", publicKey: key) == nil, "junk is refused")
expect(PassCheck.read(ios, publicKey: Data(base64Encoded: "TYADvmvsiacvOuUvtzw25aT0g7EA69NV0LE5y4jg4r0=")!) == nil, "another key's pass is refused")
expect(PassCheck.now(wall: 996_400_000, uptime: 60_000, lastSeen: 1_000_000_000, lastUptime: 50_000) == 1_000_010_000, "a clock set back does not go back")
expect(PassCheck.now(wall: 900_000_000, uptime: 5_000, lastSeen: 1_000_000_000, lastUptime: 50_000) == 1_000_000_000, "after a restart, never below the latest time seen")
expect(PassCheck.now(wall: 1_000_500_000, uptime: 60_000, lastSeen: 1_000_000_000, lastUptime: 50_000) == 1_000_500_000, "a right clock moves on")
exit(failed == 0 ? 0 : 1)
