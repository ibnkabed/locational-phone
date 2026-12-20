// Locational Phone service (owner, 2026-12-20): the site, the downloads, and the pass the phone apps live on.
//
// The phone app (iPhone or Android) changes the location only while it holds a pass: an Ed25519-signed token of
// kind "phone", valid PASS_S, bound to one phone (m = the phone's hash) and one platform (p). The license key travels
// inside the pass encrypted with a key only this service has, so the app never reads it and nothing more is stored.
//  - /api/activate: the app (Android) or Locational Phone for Windows (iPhone) sends the phone's hash and the key.
//    The key is a Gumroad key of the Locational Phone membership or a key the owner issued from his admin tool
//    (ownerkeys.js); either one is bound to the first phone that uses it. Wrong keys: MISS_LIMIT an hour.
//  - /api/pass: the app renews its pass by itself (with the pass alone) about once a day; once the subscription ends
//    it is refused and the app stops within PASS_S.
//  - /api/app: Locational Phone for Windows fetches the iPhone app (IPA), with a key that opens.
// Region: only the site's page is refused to the blocked countries; downloads, the API and payment work everywhere.
// Before launch (LAUNCHED = "0") the site answers only to the preview link; the API stays up for test builds.

import { admin, blocked, keyHash, missIds, missed, ownerAccess, sha256 } from "./ownerkeys.js";

export const PASS_S = 3 * 86400;
const VERIFY_CACHE_S = 600;
const BLOCKED = new Set(["SA"]);
const PLATFORMS = new Set(["ios", "android"]);
const DEFINITE = new Set(["key_invalid", "key_other_phone", "sub_inactive", "license_needed"]);

const json = (data, status = 200) => new Response(JSON.stringify(data), {
  status, headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
});
const text = (body, status = 200, headers = {}) => new Response(body, { status, headers: { "content-type": "text/plain; charset=utf-8", ...headers } });
const b64u = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const unb64u = (s) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - s.length % 4) % 4)), (c) => c.charCodeAt(0));
const isHash = (value) => typeof value === "string" && /^[0-9a-f]{64}$/.test(value);
const nowS = () => Math.floor(Date.now() / 1000);
const refuse = (env, reason, status = 200) => json({ ok: false, reason, buy_url: env.BUY_URL || "", now: nowS() }, status);

export function versionBelow(version, minimum) {
  const a = String(version || "0").split(".").map((n) => parseInt(n, 10) || 0);
  const b = String(minimum || "0").split(".").map((n) => parseInt(n, 10) || 0);
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) < (b[i] || 0);
  }
  return false;
}
function cookie(request, name) {
  const found = (request.headers.get("cookie") || "").split(/;\s*/).find((c) => c.startsWith(name + "="));
  return found ? decodeURIComponent(found.slice(name.length + 1)) : "";
}
function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length || !a.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// ---------- signing ----------
async function privateKey(env) {
  return crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(env.SIGNING_KEY), (c) => c.charCodeAt(0)), { name: "Ed25519" }, true, ["sign"]);
}
async function sign(env, payload) {
  const body = b64u(new TextEncoder().encode(JSON.stringify(payload)));
  return body + "." + b64u(await crypto.subtle.sign("Ed25519", await privateKey(env), new TextEncoder().encode(body)));
}
// The payload of a pass this service signed (expired or not), or null.
export async function readPass(env, token) {
  try {
    const [body, signature] = String(token).split(".");
    const jwk = await crypto.subtle.exportKey("jwk", await privateKey(env));
    const pub = await crypto.subtle.importKey("jwk", { kty: "OKP", crv: "Ed25519", x: jwk.x }, { name: "Ed25519" }, false, ["verify"]);
    if (!await crypto.subtle.verify("Ed25519", pub, unb64u(signature), new TextEncoder().encode(body))) return null;
    const payload = JSON.parse(new TextDecoder().decode(unb64u(body)));
    return payload.k === "phone" ? payload : null;
  } catch {
    return null;
  }
}
async function passSecret(env) {
  const raw = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("lphone-pass:" + env.SIGNING_KEY));
  return crypto.subtle.importKey("raw", raw, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
}
async function sealKey(env, key) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, await passSecret(env), new TextEncoder().encode(key));
  return b64u(new Uint8Array([...iv, ...new Uint8Array(sealed)]));
}
async function openKey(env, sealed) {
  const bytes = unb64u(sealed);
  return new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM", iv: bytes.slice(0, 12) }, await passSecret(env), bytes.slice(12)));
}

// ---------- Gumroad ----------
export function purchaseProblem(reply, now) {
  if (!reply || reply.success !== true || !reply.purchase) return "key_invalid";
  const p = reply.purchase;
  if (p.refunded || p.chargebacked || p.disputed) return "sub_inactive";
  // Gumroad sets these to the date the membership ends, and back to null when it is renewed.
  for (const field of ["subscription_ended_at", "subscription_cancelled_at", "subscription_failed_at"]) {
    if (p[field] && !(Date.parse(p[field]) > now * 1000)) return "sub_inactive";
  }
  return "";
}
async function gumroadVerify(env, key) {
  const form = new URLSearchParams({ product_id: env.GUMROAD_PRODUCT_ID, license_key: key, increment_uses_count: "false" });
  const reply = await fetch("https://api.gumroad.com/v2/licenses/verify", { method: "POST", body: form });
  if (reply.status === 404) return { success: false };
  if (!reply.ok) throw new Error("gumroad " + reply.status);
  return reply.json();
}
// A Gumroad key of the Locational Phone membership, bound to the first phone: "" or the reason.
async function gumroadAccess(env, phone, key, now) {
  if (!env.GUMROAD_PRODUCT_ID) return "key_invalid";
  const hash = await sha256("lphone-gumroad:" + key);
  let row = await env.DB.prepare("SELECT phone, verified_at, active FROM phone_licenses WHERE key_hash = ?").bind(hash).first();
  if (row && row.phone !== phone) return "key_other_phone";
  if (row && row.active && now - row.verified_at < VERIFY_CACHE_S) return "";
  let reply;
  try {
    reply = await gumroadVerify(env, key);
  } catch {
    return row && row.active && now - row.verified_at < 86400 ? "" : "offline";
  }
  const problem = purchaseProblem(reply, now);
  if (problem) {
    if (row) await env.DB.prepare("UPDATE phone_licenses SET active = 0, verified_at = ? WHERE key_hash = ?").bind(now, hash).run();
    return problem;
  }
  await env.DB.prepare("INSERT OR IGNORE INTO phone_licenses (key_hash, phone, first_at, verified_at, active) VALUES (?, ?, ?, ?, 1)")
    .bind(hash, phone, now, now).run();
  row = await env.DB.prepare("SELECT phone FROM phone_licenses WHERE key_hash = ?").bind(hash).first();
  if (!row || row.phone !== phone) return "key_other_phone";
  await env.DB.prepare("UPDATE phone_licenses SET active = 1, verified_at = ? WHERE key_hash = ?").bind(now, hash).run();
  return "";
}

// "" when the key opens Locational Phone on this phone, or the reason.
async function keyAccess(env, request, phone, key, now, counted = true) {
  const ids = await missIds(request, phone);
  if (counted && await blocked(env, ids, now)) return "too_many_tries";
  const owned = await ownerAccess(env, "phone", await keyHash("phone", key), phone, now);
  if (owned !== null) return owned;
  const answer = await gumroadAccess(env, phone, key, now);
  if (counted && answer === "key_invalid") await missed(env, ids, now);
  return answer;
}

async function body(request) {
  try { return await request.json(); } catch { return null; }
}
async function issuePass(env, phone, platform, key, now) {
  const exp = now + PASS_S;
  const pass = await sign(env, { k: "phone", m: phone, p: platform, ek: await sealKey(env, key), iat: now, exp });
  return json({ ok: true, pass, now, exp });
}

async function activate(request, env) {
  const b = await body(request);
  const now = nowS();
  if (!b || !isHash(b.phone) || !PLATFORMS.has(b.platform)) return json({ ok: false, reason: "bad_request" }, 400);
  if (versionBelow(b.version, env.MIN_VERSION)) return refuse(env, "update_required", 403);
  const key = typeof b.key === "string" ? b.key.trim() : "";
  if (!key || key.length > 100) return refuse(env, "license_needed", 402);
  const reason = await keyAccess(env, request, b.phone, key, now);
  if (reason) return refuse(env, reason, DEFINITE.has(reason) || reason === "too_many_tries" ? 402 : 503);
  return issuePass(env, b.phone, b.platform, key, now);
}

async function renew(request, env) {
  const b = await body(request);
  const now = nowS();
  if (!b || typeof b.pass !== "string") return json({ ok: false, reason: "bad_request" }, 400);
  const old = await readPass(env, b.pass);
  if (!old || !isHash(old.m) || !PLATFORMS.has(old.p)) return refuse(env, "key_invalid", 401);
  let key;
  try { key = await openKey(env, old.ek); } catch { return refuse(env, "key_invalid", 401); }
  const reason = await keyAccess(env, request, old.m, key, now, false);
  if (reason) return refuse(env, reason, DEFINITE.has(reason) ? 402 : 503);
  return issuePass(env, old.m, old.p, key, now);
}

// Streams a file cut into parts in a hidden folder (/_dl/<name>/manifest.json lists them; static files are
// limited to 25 MiB each).
async function parts(request, env, folder, type) {
  const listed = await env.ASSETS.fetch(new Request(new URL(folder + "manifest.json", request.url)));
  if (!listed.ok) return text("Not available yet.", 404);
  const m = await listed.json();
  const { readable, writable } = new TransformStream();
  (async () => {
    try {
      for (const part of m.parts) {
        const reply = await env.ASSETS.fetch(new Request(new URL(folder + part, request.url)));
        if (!reply.ok) throw new Error("missing part " + part);
        await reply.body.pipeTo(writable, { preventClose: true });
      }
      await writable.close();
    } catch (error) {
      await writable.abort(error);
    }
  })().catch(() => {});
  return new Response(readable, { headers: { "content-type": type, "content-length": String(m.size),
    "content-disposition": `attachment; filename="${m.name}"`, "cache-control": "no-store", "x-checksum-sha256": m.sha256 || "" } });
}

async function iphoneApp(request, env) {
  const b = await body(request);
  const now = nowS();
  if (!b || !isHash(b.phone)) return json({ ok: false, reason: "bad_request" }, 400);
  if (versionBelow(b.version, env.MIN_VERSION)) return refuse(env, "update_required", 403);
  const key = typeof b.key === "string" ? b.key.trim() : "";
  if (!key || key.length > 100) return refuse(env, "license_needed", 402);
  const reason = await keyAccess(env, request, b.phone, key, now);
  if (reason) return refuse(env, reason, 402);
  return parts(request, env, "/_dl/ipa/", "application/octet-stream");
}

// ---------- the site ----------
export const SITE_PAGES = ["", "change-iphone-location-without-jailbreak", "android-mock-location-app", "test-location-based-apps-on-your-phone"];
export const isPage = (path) => !path.startsWith("/download/")
  && (path === "/" || /\.html?$/i.test(path) || !/\.[a-z0-9]+$/i.test(path.split("/").pop()));
const DOWNLOADS = {
  "/download/Locational.apk": ["/_dl/apk/", "application/vnd.android.package-archive"],
  "/download/LocationalPhone-Setup.exe": ["/_dl/setup/", "application/octet-stream"],
  "/download/LocationalPhone-Mac.dmg": ["/_dl/dmg/", "application/x-apple-diskimage"],
};

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;
    const launched = env.LAUNCHED === "1";

    if (request.method === "POST") {
      if (path === "/api/activate") return activate(request, env);
      if (path === "/api/pass") return renew(request, env);
      if (path === "/api/app") return iphoneApp(request, env);
      if (path === "/api/admin") return admin(request, env);   // the admin tool: the owner keys of both products
    }
    if (path.startsWith("/api/")) return json({ ok: false, reason: "not_found" }, 404);
    if (path === "/robots.txt") return text(launched ? `User-agent: *\nAllow: /\nSitemap: ${url.origin}/sitemap.xml\n` : "User-agent: *\nDisallow: /\n");
    // Google Search Console ownership file (kept for good: removing it drops the verification).
    if (path === "/google28a9a2a5be90bbb4.html") return new Response("google-site-verification: google28a9a2a5be90bbb4.html",
      { headers: { "content-type": "text/html; charset=utf-8" } });
    if (path === "/sitemap.xml" && launched) return new Response(
      `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${SITE_PAGES.map((p) => `  <url><loc>${url.origin}/${p}</loc></url>\n`).join("")}</urlset>\n`,
      { headers: { "content-type": "application/xml; charset=utf-8" } });
    if (request.method !== "GET" && request.method !== "HEAD") return text("Method not allowed", 405);

    // The owner's link: a cookie that opens the site before launch and passes the page's region block.
    const given = url.searchParams.get("k");
    if (given !== null) {
      if (!safeEqual(given, env.PREVIEW_KEY || "")) return text("Not found", 404);
      url.searchParams.delete("k");
      return new Response(null, { status: 302, headers: { location: url.pathname + url.search,
        "set-cookie": `lph_k=${encodeURIComponent(given)}; Path=/; Max-Age=31536000; HttpOnly; Secure; SameSite=Lax` } });
    }
    const owner = safeEqual(cookie(request, "lph_k"), env.PREVIEW_KEY || "");
    if (!launched && !owner) return text("Not found", 404);
    if (BLOCKED.has(request.cf?.country) && !owner && isPage(path)) {
      return new Response("<!doctype html><meta charset=utf-8><title>Not available</title><body style=\"font:16px system-ui;margin:15vh auto;max-width:32em;text-align:center\"><h1>Not available in your region</h1><p>Locational Phone is not offered in your country.</p>",
        { status: 451, headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
    }
    if (path.startsWith("/_")) return text("Not found", 404);
    if (DOWNLOADS[path]) return parts(request, env, ...DOWNLOADS[path]);
    if (path === "/site-config.json") return json({ buy_url: env.BUY_URL || "", launched, price: "$5 / month" });

    const reply = await env.ASSETS.fetch(request);
    const headers = new Headers(reply.headers);
    if (!launched) headers.set("x-robots-tag", "noindex, nofollow");
    headers.set("cache-control", "no-store");
    return new Response(reply.body, { status: reply.status, headers });
  },
};
