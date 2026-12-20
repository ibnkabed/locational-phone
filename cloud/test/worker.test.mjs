import assert from "node:assert/strict";
import test from "node:test";
import fs from "node:fs";
import { DatabaseSync } from "node:sqlite";
import worker, { PASS_S, isPage, purchaseProblem, readPass } from "../src/worker.js";
import { keyHash } from "../src/ownerkeys.js";

// A real database (node:sqlite) shaped like D1, with the shared schema.
function d1() {
  const db = new DatabaseSync(":memory:");
  db.exec(fs.readFileSync(new URL("../schema.sql", import.meta.url), "utf8"));
  return { raw: db, prepare(sql) {
    let args = [];
    const st = { bind: (...a) => { args = a; return st; },
      first: async () => db.prepare(sql).get(...args) ?? null,
      run: async () => db.prepare(sql).run(...args),
      all: async () => ({ results: db.prepare(sql).all(...args) }) };
    return st;
  } };
}
const files = {
  "/_dl/apk/manifest.json": JSON.stringify({ name: "Locational.apk", size: 7, sha256: "aa".repeat(32), parts: ["a.000.part"] }),
  "/_dl/apk/a.000.part": "APK-BIN",
  "/_dl/ipa/manifest.json": JSON.stringify({ name: "Locational.ipa", size: 9, sha256: "bb".repeat(32), parts: ["i.000.part", "i.001.part"] }),
  "/_dl/ipa/i.000.part": "IPA-", "/_dl/ipa/i.001.part": "BYTES",
};
async function makeEnv(extra = {}) {
  const pair = await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
  const pkcs8 = Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64");
  return { LAUNCHED: "1", GUMROAD_PRODUCT_ID: "phone-product", SIGNING_KEY: pkcs8, MIN_VERSION: "1.0.0", PREVIEW_KEY: "preview-123",
    DB: d1(), ASSETS: { fetch: async (req) => {
      const b = files[new URL(req.url).pathname];
      return b === undefined ? new Response("page", { status: 200 }) : new Response(b);
    } }, ...extra };
}
const PHONE = "a".repeat(64), OTHER = "b".repeat(64);
const KEY = "0A1B2C3D-4E5F6071-8293A4B5-C6D7E8F9";
const post = (env, path, body) => worker.fetch(new Request("https://x.test" + path,
  { method: "POST", body: JSON.stringify(body), headers: { "cf-connecting-ip": "198.51.100.7" } }), env, {});
const addOwnerKey = async (env, product = "phone", days = 90) => env.DB.raw.prepare(
  "INSERT INTO owner_keys (key_hash, product, label, created_at, expires_at, revoked) VALUES (?, ?, '', ?, ?, 0)")
  .run(await keyHash(product, KEY), product, Math.floor(Date.now() / 1000), Math.floor(Date.now() / 1000) + days * 86400);
const gumroad = async (reply, run) => {
  const saved = globalThis.fetch;
  globalThis.fetch = async () => reply;
  try { return await run(); } finally { globalThis.fetch = saved; }
};
const active = () => new Response(JSON.stringify({ success: true, purchase: { subscription_ended_at: null } }));

test("Gumroad replies", () => {
  assert.equal(purchaseProblem({ success: true, purchase: {} }, 1e9), "");
  assert.equal(purchaseProblem({ success: false }, 1e9), "key_invalid");
  assert.equal(purchaseProblem({ success: true, purchase: { refunded: true } }, 1e9), "sub_inactive");
});
test("an owner key activates one phone and its pass hides the key", async () => {
  const env = await makeEnv();
  await addOwnerKey(env);
  const r = await (await post(env, "/api/activate", { phone: PHONE, platform: "android", key: KEY.toLowerCase(), version: "1.0.0" })).json();
  assert.equal(r.ok, true);
  assert.equal(r.exp - r.now, PASS_S);
  assert.ok(!Buffer.from(r.pass.split(".")[0], "base64url").toString().includes(KEY));
  const p = await readPass(env, r.pass);
  assert.equal(p.m, PHONE);
  assert.equal(p.p, "android");
  const other = await post(env, "/api/activate", { phone: OTHER, platform: "android", key: KEY, version: "1.0.0" });
  assert.equal((await other.json()).reason, "key_other_phone");
});
test("the app renews its pass alone, until the key is revoked", async () => {
  const env = await makeEnv();
  await addOwnerKey(env);
  const { pass } = await (await post(env, "/api/activate", { phone: PHONE, platform: "ios", key: KEY, version: "1.0.0" })).json();
  const again = await (await post(env, "/api/pass", { pass })).json();
  assert.equal(again.ok, true);
  assert.equal((await readPass(env, again.pass)).p, "ios");
  env.DB.raw.prepare("UPDATE owner_keys SET revoked = 1").run();
  const stopped = await post(env, "/api/pass", { pass });
  assert.equal(stopped.status, 402);
  assert.equal((await stopped.json()).reason, "sub_inactive");
});
test("a forged or altered pass is refused", async () => {
  const env = await makeEnv();
  await addOwnerKey(env);
  const { pass } = await (await post(env, "/api/activate", { phone: PHONE, platform: "ios", key: KEY, version: "1.0.0" })).json();
  const [body, sig] = pass.split(".");
  const altered = Buffer.from(JSON.stringify({ ...JSON.parse(Buffer.from(body, "base64url")), exp: 9e9 })).toString("base64url");
  assert.equal((await post(env, "/api/pass", { pass: altered + "." + sig })).status, 401);
  assert.equal((await post(await makeEnv(), "/api/pass", { pass })).status, 401);
});
test("a Pro owner key does not open Locational Phone", async () => {
  const env = await makeEnv();
  await addOwnerKey(env, "pro");
  const r = await gumroad(new Response("", { status: 404 }), () => post(env, "/api/activate", { phone: PHONE, platform: "android", key: KEY, version: "1.0.0" }));
  assert.equal((await r.json()).reason, "key_invalid");
});
test("a Gumroad key of the Phone membership is bound to its first phone, and ends with the membership", async () => {
  const env = await makeEnv();
  const first = await gumroad(active(), () => post(env, "/api/activate", { phone: PHONE, platform: "android", key: "GUM-1", version: "1.0.0" }));
  const { pass } = await first.json();
  assert.ok(pass);
  const other = await gumroad(active(), () => post(env, "/api/activate", { phone: OTHER, platform: "android", key: "GUM-1", version: "1.0.0" }));
  assert.equal((await other.json()).reason, "key_other_phone");
  env.DB.raw.prepare("UPDATE phone_licenses SET verified_at = 0").run();
  const ended = new Response(JSON.stringify({ success: true, purchase: { subscription_ended_at: "2020-01-01T00:00:00Z" } }));
  const r = await gumroad(ended, () => post(env, "/api/pass", { pass }));
  assert.equal((await r.json()).reason, "sub_inactive");
});
test("wrong keys are limited to five an hour, renewals are not counted", async () => {
  const env = await makeEnv();
  await gumroad(new Response("", { status: 404 }), async () => {
    for (let i = 0; i < 5; i++) {
      assert.equal((await (await post(env, "/api/activate", { phone: PHONE, platform: "android", key: "W" + i, version: "1.0.0" })).json()).reason, "key_invalid");
    }
    assert.equal((await (await post(env, "/api/activate", { phone: OTHER, platform: "android", key: "W9", version: "1.0.0" })).json()).reason, "too_many_tries");
  });
});
test("the iPhone app needs a key that opens, then streams in parts", async () => {
  const env = await makeEnv();
  assert.equal((await (await post(env, "/api/app", { phone: PHONE, version: "1.0.0" })).json()).reason, "license_needed");
  await addOwnerKey(env);
  const r = await post(env, "/api/app", { phone: PHONE, key: KEY, version: "1.0.0" });
  assert.equal(await r.text(), "IPA-BYTES");
  assert.equal(r.headers.get("x-checksum-sha256"), "bb".repeat(32));
});
test("the APK is a public download, the hidden folders are not", async () => {
  const env = await makeEnv();
  const apk = await worker.fetch(new Request("https://x.test/download/Locational.apk"), env, {});
  assert.equal(await apk.text(), "APK-BIN");
  assert.match(apk.headers.get("content-type"), /android/);
  assert.equal((await worker.fetch(new Request("https://x.test/_dl/ipa/i.000.part"), env, {})).status, 404);
});
test("before launch only the preview link opens the site; Saudi Arabia gets no page", async () => {
  const env = await makeEnv({ LAUNCHED: "0" });
  assert.equal((await worker.fetch(new Request("https://x.test/"), env, {})).status, 404);
  const open = await worker.fetch(new Request("https://x.test/?k=preview-123"), env, {});
  assert.equal(open.status, 302);
  const cookie = open.headers.get("set-cookie").split(";")[0];
  assert.equal((await worker.fetch(new Request("https://x.test/", { headers: { cookie } }), env, {})).status, 200);
  const live = await makeEnv();
  const sa = (path) => { const r = new Request("https://x.test" + path); Object.defineProperty(r, "cf", { value: { country: "SA" } }); return r; };
  assert.equal((await worker.fetch(sa("/"), live, {})).status, 451);
  assert.equal((await worker.fetch(sa("/download/Locational.apk"), live, {})).status, 200);
  assert.equal(isPage("/download/Locational.apk"), false);
});

test("the hidden download folder is never served directly", async () => {
  const env = await makeEnv({ LAUNCHED: "1" });
  for (const p of ["/_dl/ipa/i.000.part", "/_dl/ipa/manifest.json", "/_dl/apk/a.000.part"]) {
    const res = await worker.fetch(new Request("https://x.test" + p), env);
    assert.equal(res.status, 404, p);
  }
});

test("the Google Search Console ownership file stays served, from every country", async () => {
  const reply = await worker.fetch(new Request("https://lph.test/google28a9a2a5be90bbb4.html", { cf: { country: "SA" } }), { LAUNCHED: "1" }, {});
  assert.equal(reply.status, 200);
  assert.equal(await reply.text(), "google-site-verification: google28a9a2a5be90bbb4.html");
});
