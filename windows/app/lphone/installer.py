"""Installs Locational on an iPhone and keeps it running.

The key is checked by the Locational Phone service and bound to this iPhone (an anonymous hash of its UDID). The
app's file comes from the service (only with a key that opens), this PC's pairing record with the iPhone and the
first pass are put inside it (the app talks to the phone's own services with the record, and lives on the pass), and
the signing engine (dlcore.exe) signs it with the user's free Apple Account and installs it.

Apple lets such an install run 7 days, so it is installed again every RENEW_EVERY (3 days) while the key is active,
whenever the iPhone is reachable (same Wi-Fi or cable). The app itself renews its pass online; once the subscription
ends, the service refuses both, and the app stops within 3 days.
"""
from __future__ import annotations

import asyncio
import hashlib
import json
import os
import logging
import plistlib
import subprocess
import threading
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

from .paths import CLOUD_URL, DATA, ROOT, VERSION

log = logging.getLogger("lphone.installer")

SERVICE = "LocationalPhone"               # where dlcore keeps the Apple sign-in (Windows Credential Manager, or the Keychain on a Mac)
DAY = 86_400
VALID_S = 7 * DAY
RENEW_EVERY = 3 * DAY
RETRY_S = 3600
RECORDS = DATA / "iphones.json"
CACHE = DATA / "app"
NO_WINDOW = 0x08000000 if os.name == "nt" else 0     # creationflags exist on Windows only
PAIR_KEYS = ("HostCertificate", "HostPrivateKey", "RootCertificate", "SystemBUID", "HostID")
# The service's refusals that mean «this key does not open any more»: renewals stop until a new key is entered.
STOPPED = {"key_invalid", "key_other_phone", "sub_inactive", "license_needed"}

REFUSED = {
    "license_needed": "Enter your Locational Phone key.",
    "key_invalid": "This key is not valid. Check it and try again.",
    "key_other_phone": "This key is already used on another phone. A key works on one phone only.",
    "sub_inactive": "This subscription is no longer active. Renew it, then install again.",
    "too_many_tries": "Too many wrong keys. Wait an hour, then try again.",
    "update_required": "This version is no longer supported. Download the latest one from locational-phone.pages.dev.",
    "not_ready": "The app is not available right now. Try again later.",
    "offline": "No connection to the service. Check the internet and try again.",
}


class Refused(Exception):
    def __init__(self, reason: str) -> None:
        super().__init__(REFUSED.get(reason, f"The service refused ({reason})."))
        self.reason = reason


CORE_NAME = "dlcore.exe" if os.name == "nt" else "dlcore"


def core_exe() -> Path:
    for candidate in (ROOT / "bin" / CORE_NAME, ROOT.parent / "core" / "target" / "release" / CORE_NAME):
        if candidate.exists():
            return candidate
    return ROOT / "bin" / CORE_NAME


def phone_hash(udid: str) -> str:
    return hashlib.sha256(("lphone-ios:" + udid).encode()).hexdigest()


def _post(path: str, body: dict, timeout: float = 30):
    request = urllib.request.Request(CLOUD_URL.rstrip("/") + path, data=json.dumps(body).encode(), method="POST",
                                     headers={"Content-Type": "application/json", "User-Agent": f"LocationalPhone/{VERSION}"})
    try:
        return urllib.request.urlopen(request, timeout=timeout)
    except urllib.error.HTTPError as error:
        try:
            reason = json.loads(error.read(100_000) or b"{}").get("reason", "")
        except ValueError:
            reason = ""
        raise Refused(reason or f"http_{error.code}") from error
    except (urllib.error.URLError, TimeoutError, OSError) as error:
        raise Refused("offline") from error


def activate(udid: str, key: str) -> str:
    """The first pass for this iPhone; binds the key to it."""
    if not key:
        raise Refused("license_needed")
    with _post("/api/activate", {"phone": phone_hash(udid), "platform": "ios", "key": key, "version": VERSION}) as reply:
        answer = json.loads(reply.read(100_000))
    if not answer.get("ok") or not isinstance(answer.get("pass"), str):
        raise Refused(answer.get("reason") or "offline")
    return answer["pass"]


def fetch(udid: str, key: str) -> Path:
    """Downloads the iPhone app; the service checks the key first."""
    response = _post("/api/app", {"phone": phone_hash(udid), "key": key, "version": VERSION}, timeout=120)
    CACHE.mkdir(parents=True, exist_ok=True)
    target = CACHE / "Locational.ipa"
    expected = (response.headers.get("x-checksum-sha256") or "").lower()
    sha = hashlib.sha256()
    tmp = target.with_suffix(".part")
    with response, open(tmp, "wb") as out:
        while chunk := response.read(1 << 20):
            out.write(chunk)
            sha.update(chunk)
    if expected and sha.hexdigest() != expected:
        tmp.unlink(missing_ok=True)
        raise ValueError("The downloaded app is damaged. Try again.")
    tmp.replace(target)
    return target


async def pairing_record(udid: str) -> bytes:
    """This PC's pairing record with the iPhone, as the app reads it (pairing.plist)."""
    from pymobiledevice3.lockdown import create_using_usbmux

    lockdown = await create_using_usbmux(serial=udid, autopair=False)
    record = dict(lockdown.pair_record or {})
    if any(k not in record for k in PAIR_KEYS):
        raise RuntimeError("This iPhone's pairing is incomplete. Add it again by cable.")
    record["UDID"] = udid
    return plistlib.dumps(record)


def with_pairing(ipa: Path, record: bytes, out: Path, pass_token: str) -> Path:
    """A copy of the app with the pairing record and its first pass inside its bundle. Deleted after signing."""
    with zipfile.ZipFile(ipa) as src:
        info = next((n for n in src.namelist() if n.startswith("Payload/") and n.endswith(".app/Info.plist")
                     and n.count("/") == 2), None)
        if info is None:
            raise ValueError("The downloaded app is not an iPhone app.")
        folder = info[: -len("Info.plist")]
        entry, pass_entry = folder + "pairing.plist", folder + "pass.txt"
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
            for item in src.infolist():
                if item.filename not in (entry, pass_entry):
                    dst.writestr(item, src.read(item.filename))
            dst.writestr(entry, record)
            dst.writestr(pass_entry, pass_token)
    return out


class Job:
    """dlcore's install conversation (JSON lines on stdin and stdout)."""

    def __init__(self, udid: str, apple_id: str, ipa: Path, remember: bool, saved: bool, on_end=None) -> None:
        self.udid, self.apple_id, self.ipa = udid, apple_id, ipa
        self.state: dict = {"step": "starting", "progress": 0.0, "ask": None, "error": None, "done": None}
        self.on_end = on_end
        args = [str(core_exe()), "install", "--udid", udid, "--ipa", str(ipa), "--apple-id", apple_id, "--service", SERVICE]
        if remember:
            args.append("--remember")
        if saved:
            args.append("--saved")
        self.proc = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     creationflags=NO_WINDOW)
        self._lock = threading.Lock()
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=self._drain, daemon=True).start()

    @property
    def running(self) -> bool:
        return self.proc.poll() is None

    def _drain(self) -> None:
        for raw in self.proc.stderr:
            line = raw.decode("utf-8", "replace").rstrip()
            if line and "password" not in line.lower():
                log.info("dlcore: %s", line[:400])

    def _read(self) -> None:
        for raw in self.proc.stdout:
            try:
                event = json.loads(raw.decode("utf-8", "replace"))
            except ValueError:
                continue
            kind = event.get("event")
            with self._lock:
                if kind == "password":
                    self.state["ask"] = {"kind": "password"}
                elif kind == "2fa":
                    self.state["ask"] = {"kind": "2fa", **{k: event.get(k) for k in ("sms", "error", "numbers", "selected")}}
                elif kind == "needs-sign-in":
                    self.state["error"] = "needs-sign-in"
                elif kind == "status":
                    self.state["step"], self.state["ask"] = event.get("step"), None
                elif kind == "progress":
                    self.state["progress"] = float(event.get("value") or 0)
                elif kind == "error":
                    self.state["error"] = self.state["error"] or event.get("message")
                elif kind == "done":
                    self.state["done"] = event
        self.proc.wait()
        with self._lock:
            if not self.state["done"] and not self.state["error"]:
                self.state["error"] = "The signing engine stopped."
            self.state["ask"] = None
        try:
            self.ipa.unlink(missing_ok=True)          # the copy holds the pairing keys
        except OSError:
            pass
        if self.on_end:
            self.on_end(self)

    def answer(self, payload: dict) -> None:
        with self._lock:
            self.state["ask"] = None
        try:
            self.proc.stdin.write((json.dumps(payload) + "\n").encode())
            self.proc.stdin.flush()
        except OSError:
            pass

    def cancel(self) -> None:
        if self.running:
            self.answer({"abort": True})
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.proc.kill()

    def snapshot(self) -> dict:
        with self._lock:
            return dict(self.state)


class Installer:
    """Installs and renews Locational on the iPhones of this PC. One job at a time.

    A record per iPhone: udid, name, apple_id, the key (kept only on this PC), whether the Apple sign-in is saved,
    when it was installed, and what needs the user's attention.
    """

    def __init__(self, records: Path = RECORDS, on_change=None) -> None:
        self.path = records
        self.on_change = on_change
        self.job: Job | None = None
        self.phase: dict | None = None
        self._lock = threading.RLock()
        try:
            self.records: list[dict] = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            self.records = []

    def _save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.records, indent=2), encoding="utf-8")
        tmp.replace(self.path)
        self._changed()

    def _changed(self) -> None:
        if self.on_change:
            try:
                self.on_change(self.look())
            except Exception:  # noqa: BLE001
                pass

    def look(self) -> str:
        if self.busy():
            return "busy"
        return "attention" if any(r.get("attention") for r in self.records) else "ready"

    def busy(self) -> bool:
        return bool(self.phase and not self.phase.get("error") and not self.phase.get("done")) or bool(self.job and self.job.running)

    def record(self, udid: str) -> dict | None:
        return next((r for r in self.records if r["udid"] == udid), None)

    def view(self) -> dict:
        now = time.time()
        job = self.job.snapshot() if self.job else None
        return {"phase": self.phase, "job": job, "busy": self.busy(),
                "iphones": [{k: v for k, v in r.items() if k != "key"} | {
                    "has_key": bool(r.get("key")),
                    "left_s": max(0, r.get("installed_at", 0) + VALID_S - now) if r.get("installed_at") else 0,
                    "renew_in_s": max(0, r.get("installed_at", 0) + RENEW_EVERY - now) if r.get("installed_at") else 0,
                } for r in self.records]}

    def remember_phone(self, info: dict) -> None:
        with self._lock:
            rec = self.record(info["udid"])
            if rec is None:
                self.records.append({"udid": info["udid"], "name": info.get("name") or "iPhone", "ios": info.get("ios", "")})
            else:
                rec.update(name=info.get("name") or rec.get("name"), ios=info.get("ios", rec.get("ios", "")))
            self._save()

    def forget(self, udid: str) -> None:
        with self._lock:
            rec = self.record(udid)
            if rec and rec.get("apple_id") and not any(r is not rec and r.get("apple_id") == rec["apple_id"] for r in self.records):
                subprocess.run([str(core_exe()), "forget", "--apple-id", rec["apple_id"], "--service", SERVICE],
                               capture_output=True, timeout=30, creationflags=NO_WINDOW)
            self.records = [r for r in self.records if r["udid"] != udid]
            self._save()

    # ---------- install ----------
    def install(self, udid: str, key: str, apple_id: str, remember: bool, renewal: bool = False) -> None:
        with self._lock:
            if self.busy():
                raise RuntimeError("An install is already running.")
            if self.record(udid) is None:
                raise RuntimeError("Add the iPhone first (by cable).")
            key = key.strip().upper()
            if not key:
                raise Refused("license_needed")
            if "@" not in apple_id:
                raise ValueError("Type the email of your Apple Account.")
            self.phase = {"step": "checking", "renewal": renewal, "udid": udid}
            self._changed()
        threading.Thread(target=self._run, args=(udid, key, apple_id, remember, renewal), daemon=True).start()

    def _run(self, udid, key, apple_id, remember, renewal) -> None:
        try:
            token = activate(udid, key)
            with self._lock:
                self.phase["step"] = "downloading"
            ipa = fetch(udid, key)
            with self._lock:
                self.phase["step"] = "pairing"
            record = asyncio.run(pairing_record(udid))
            ready = with_pairing(ipa, record, CACHE / "Locational-paired.ipa", token)
        except Exception as error:  # noqa: BLE001
            log.warning("install: %s", error)
            reason = getattr(error, "reason", "")
            with self._lock:
                self.phase = {**(self.phase or {}), "error": str(error) or error.__class__.__name__}
                rec = self.record(udid)
                if rec is not None and renewal:
                    rec["attention"] = "key" if reason in STOPPED else str(error)
                    if reason in STOPPED:
                        rec["stopped"] = reason
                    self._save()
            self._changed()
            return
        with self._lock:
            self.phase = None
            self.job = Job(udid, apple_id, ready, remember=remember, saved=renewal,
                           on_end=lambda job: self._end(job, key, remember or renewal, renewal))
            self._changed()

    def _end(self, job: Job, key: str, saved: bool, renewal: bool) -> None:
        snap = job.snapshot()
        with self._lock:
            rec = self.record(job.udid)
            if rec is not None:
                if snap.get("done"):
                    rec.update(apple_id=job.apple_id, key=key, saved=saved, installed_at=time.time(),
                               bundle_id=snap["done"].get("bundle_id") or "", attention=None, stopped=None)
                elif renewal:
                    rec["attention"] = snap.get("error") or "failed"
                self._save()
        self._changed()

    def answer(self, payload: dict) -> None:
        if self.job and self.job.running:
            self.job.answer(payload)

    def cancel(self) -> None:
        if self.job:
            self.job.cancel()

    def clear(self) -> None:
        with self._lock:
            if not self.busy():
                self.phase = None
                self.job = None
                self._changed()

    def due(self, online: list[str], now: float | None = None) -> dict | None:
        """The iPhone whose install should be renewed now, if any."""
        now = time.time() if now is None else now
        for rec in sorted(self.records, key=lambda r: r.get("installed_at", 0)):
            if (rec.get("installed_at") and rec.get("saved") and rec.get("key") and not rec.get("stopped")
                    and rec["udid"] in online and rec.get("attention") != "needs-sign-in"
                    and now - rec["installed_at"] >= RENEW_EVERY and now - rec.get("last_try", 0) > RETRY_S):
                return rec
        return None

    def renew_due(self, online: list[str]) -> bool:
        """Starts one renewal (every 3 days, when the iPhone is reachable)."""
        if self.busy():
            return False
        rec = self.due(online)
        if rec is None:
            return False
        with self._lock:
            rec["last_try"] = time.time()
            self._save()
        self.install(rec["udid"], rec["key"], rec["apple_id"], True, renewal=True)
        return True
