"use strict";
// The window of Locational Phone (for Windows, and for Mac): the iPhones added by cable, the install with the key and the Apple
// Account, and the renewal every 3 days that runs by itself.
const $ = (id) => document.getElementById(id);
const SECRET = document.querySelector('meta[name="lphone"]').content;
const SITE = "https://locational-phone.pages.dev/";
const STORE = /Mac/.test(navigator.platform) ? "the macOS Keychain" : "Windows Credential Manager";
const api = async (path, body) => {
  const res = await fetch(path, { method: body ? "POST" : "GET",
    headers: body ? { "Content-Type": "application/json", "X-LPHONE": SECRET } : { "X-LPHONE": SECRET },
    body: body ? JSON.stringify(body) : undefined });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) { const e = new Error(data.error || data.detail || ("HTTP " + res.status)); e.state = data; throw e; }
  return data;
};
const say = (text, kind) => { $("msg").textContent = text || ""; $("msg").className = "msg " + (kind || ""); };
const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const days = (s) => { const d = Math.ceil(s / 86400); return d <= 1 ? "today" : "in " + d + " days"; };
const openLink = (url) => api("/api/open", { url }).catch((e) => say(e.message, "err"));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let state = { iphones: [] }, form = "", working = false;

function ask(text, initial) {
  return new Promise((resolve) => {
    const input = $("askinput"), withInput = initial !== undefined;
    $("asktext").textContent = text;
    input.hidden = !withInput; input.value = withInput ? initial : "";
    $("ask").hidden = false;
    (withInput ? input : $("askyes")).focus();
    const done = (v) => { $("ask").hidden = true; $("askyes").onclick = $("askno").onclick = input.onkeydown = null; resolve(v); };
    $("askyes").onclick = () => done(withInput ? input.value : true);
    $("askno").onclick = () => done(withInput ? null : false);
    input.onkeydown = (e) => { if (e.key === "Enter") done(input.value); };
  });
}

function status(p) {
  if (p.attention === "needs-sign-in") return ["Apple asks you to sign in again: install once more.", "warn"];
  if (p.stopped) return ["Stopped: the key is no longer active. Enter a new key and install again.", "warn"];
  if (p.attention) return ["The last renewal did not finish: " + (p.attention === "key" ? "the key" : p.attention) + ". It tries again by itself.", "warn"];
  if (!p.installed_at) return ["Not installed yet.", ""];
  return ["Installed. Renews " + days(p.renew_in_s) + (p.saved ? "" : " (sign-in not saved: renew by hand)") + ".", ""];
}

function draw() {
  const list = state.iphones || [];
  let html = "";
  if (!list.length) {
    html += `<div class="card"><div class="empty">Connect your iPhone by cable, unlock it, then add it here.<br>Tap <b>Trust</b> when the iPhone asks.</div>
      <button class="go" id="add">${state.adding ? "Waiting for the iPhone…" : "Add an iPhone by cable"}</button></div>`;
  }
  for (const p of list) {
    const [text, kind] = status(p);
    const on = (state.online || []).includes(p.udid);
    html += `<div class="card"><h3><span class="dot ${on ? "on" : ""}" title="${on ? "Reachable now" : "Not reachable now"}"></span>${esc(p.name)}<span class="muted small-text">${p.ios ? "iOS " + esc(p.ios) : ""}</span></h3>
      <div class="state ${kind}">${esc(text)}</div>`;
    if (form === p.udid) {
      html += `<label class="field">Your Locational Phone key<input id="key" autocomplete="off" spellcheck="false" placeholder="XXXXXXXX-XXXXXXXX-XXXXXXXX-XXXXXXXX"></label>
        <label class="field">Apple Account email (a free one is enough)<input id="appleid" autocomplete="off" value="${esc(p.apple_id || localStorage.getItem("appleId") || "")}"></label>
        <label class="check"><input type="checkbox" id="remember" checked><span>Keep the Apple sign-in in , so the app is renewed every 3 days by itself.</span></label>
        <div class="row"><button class="go" data-go="${esc(p.udid)}" ${working ? "disabled" : ""}>Install</button><button class="btn" data-close="1">Cancel</button></div>`;
    } else {
      html += `<div class="row"><button class="go" data-form="${esc(p.udid)}" ${working ? "disabled" : ""}>${p.installed_at ? "Install again" : "Install Locational"}</button>
        <button class="btn" data-forget="${esc(p.udid)}">Remove</button></div>`;
    }
    html += `</div>`;
  }
  if (list.length) html += `<button class="btn" id="add">${state.adding ? "Waiting for the iPhone…" : "Add another iPhone by cable"}</button>`;
  html += `<div class="card"><ol class="steps"><li>Add the iPhone by cable, and tap Trust on it.</li><li>Install with your key and your Apple Account.</li>
    <li>The first time, on the iPhone: Settings › General › VPN &amp; Device Management › trust your account, and turn on Developer Mode when asked.</li>
    <li>Keep this app running: it renews Locational every 3 days while the iPhone is on the same Wi-Fi or plugged in.</li></ol></div>`;
  $("main").innerHTML = html;
}

async function refresh() { try { state = await api("/api/status"); } catch (e) {} if (!working) draw(); }

const STEPS = { checking: "Checking the key…", downloading: "Downloading the app…", pairing: "Reading the iPhone's pairing…",
  starting: "Starting…", "signing-in": "Signing in to Apple…", preparing: "Preparing the iPhone…", signing: "Signing the app…",
  installing: "Installing on the iPhone…" };

async function install(udid) {
  const key = $("key").value.trim(), appleId = $("appleid").value.trim(), remember = $("remember").checked;
  if (!key) { say("Enter your key.", "err"); return; }
  if (!appleId.includes("@")) { say("Type the email of your Apple Account.", "err"); return; }
  localStorage.setItem("appleId", appleId);
  working = true; draw();
  try { state = await api("/api/install", { udid, key, apple_id: appleId, remember }); }
  catch (e) { working = false; say(e.message, "err"); draw(); return; }
  let asked = "";
  for (;;) {
    await sleep(800);
    try { state = await api("/api/status"); } catch (e) { continue; }
    const cur = state.phase || state.job || {};
    if (cur.error) { say(cur.error === "needs-sign-in" ? "Apple asks you to sign in again: install once more." : cur.error, "err"); break; }
    if (cur.done) { say("Locational is on the iPhone. The first time, trust your account on it: Settings › General › VPN & Device Management.", "ok"); form = ""; break; }
    const q = state.job && state.job.ask, k = q ? JSON.stringify(q) : "";
    if (q && k !== asked) {
      asked = k;
      if (q.kind === "password") {
        $("askinput").type = "password";
        const pw = await ask("Password of " + appleId + " (it goes to Apple only)", "");
        $("askinput").type = "text";
        if (pw === null) { await api("/api/cancel", {}); say("Stopped.", ""); break; }
        await api("/api/answer", { password: pw });
      } else {
        const code = await ask((q.error ? q.error + " " : "") + "Type the verification code Apple sent to your devices"
          + (q.sms ? " (text message)" : "") + ". Leave it empty to get it by text message instead.", "");
        if (code === null) { await api("/api/cancel", {}); say("Stopped.", ""); break; }
        const sms = (q.numbers || [])[0];
        await api("/api/answer", code.trim() ? { code: code.trim() } : (sms ? { sms: sms.id } : { resend: true }));
      }
      continue;
    }
    if (!q) say(STEPS[cur.step] || "Working…", "");
  }
  await api("/api/clear", {}).catch(() => {});
  working = false; refresh();
}

document.addEventListener("click", async (e) => {
  const b = e.target.closest("button, a"); if (!b) return;
  if (b.id === "hide") api("/api/window/hide", {}).catch(() => {});
  else if (b.id === "buy") openLink(SITE + "#pricing");
  else if (b.id === "help") openLink(SITE + "#iphone");
  else if (b.id === "add") {
    if (state.adding) return;
    say("Connect the iPhone by cable and unlock it. Tap Trust when it asks.", "");
    state.adding = true; draw();
    try { const s = await api("/api/add", {}); state = s; say("“" + s.added + "” added.", "ok"); }
    catch (err) { if (err.state && err.state.iphones) state = err.state; say(err.message, "err"); }
    state.adding = false; draw();
  }
  else if (b.dataset.form) { form = b.dataset.form; draw(); }
  else if (b.dataset.close) { form = ""; draw(); }
  else if (b.dataset.go) install(b.dataset.go);
  else if (b.dataset.forget) {
    if (await ask("Remove this iPhone from Locational Phone? The app stays on the iPhone until Apple's 7 days end.")) {
      state = await api("/api/forget", { udid: b.dataset.forget }); draw();
    }
  }
});
document.addEventListener("keydown", (e) => {
  if (e.key !== "Escape" || e.isComposing) return;
  if (!$("ask").hidden) $("askno").click(); else api("/api/window/hide", {}).catch(() => {});
});
if (/Mac/.test(navigator.platform)) $("hide").hidden = true;   // a Mac window has its own close button
refresh();
setInterval(() => { if (!working && !form) refresh(); }, 5000);
