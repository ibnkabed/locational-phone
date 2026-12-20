"""Locational Phone for Mac: installs Locational on the iPhone and renews it every 3 days.

The same core as Locational Phone for Windows (windows/app/lphone: the installer, the local server and the page),
in a normal Mac window. Closing the window only minimizes it to the Dock, so the renewal keeps running; Quit
(Cmd+Q) stops the app. It starts at login through a LaunchAgent, minimized. A second start only shows the window
of the copy that is already running. `--selftest` checks the build without a phone.
"""
from __future__ import annotations

import fcntl
import json
import logging
import os
import plistlib
import secrets
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from logging.handlers import RotatingFileHandler
from pathlib import Path

if not getattr(sys, "frozen", False):          # from the source tree: the shared core beside the Windows app
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows" / "app"))

from lphone import paths  # noqa: E402
from lphone.paths import APP_NAME, DATA, LOGS  # noqa: E402

LOCK = DATA / "running.lock"
SESSION = DATA / "session.json"
PREFERRED_PORT = 47912
AGENT_ID = "io.github.ibnkabed.locationalphone"
AGENT = Path.home() / "Library" / "LaunchAgents" / f"{AGENT_ID}.plist"
WIDTH, HEIGHT = 420, 680


def _setup_logging() -> None:
    handler = RotatingFileHandler(LOGS / "locational-phone.log", maxBytes=1_000_000, backupCount=1, encoding="utf-8")
    logging.basicConfig(level=logging.INFO, handlers=[handler], format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    for noisy in ("pymobiledevice3", "asyncio", "uvicorn.access", "pywebview"):
        logging.getLogger(noisy).setLevel(logging.WARNING)


def _free_port() -> int:
    for port in (PREFERRED_PORT, 0):
        with socket.socket() as s:
            try:
                s.bind(("127.0.0.1", port))
                return s.getsockname()[1]
            except OSError:
                continue
    raise OSError("no free local port")


def _show_running_copy() -> None:
    try:
        session = json.loads(SESSION.read_text(encoding="utf-8"))
        request = urllib.request.Request(f"http://127.0.0.1:{int(session['port'])}/api/window/show", data=b"{}",
                                         method="POST", headers={"x-lphone": str(session["secret"]),
                                                                 "Content-Type": "application/json"})
        urllib.request.urlopen(request, timeout=5).close()
    except Exception:  # noqa: BLE001
        pass


def _start_at_login() -> None:
    """A LaunchAgent that opens the app at login, minimized, so the renewal every 3 days runs by itself."""
    if not getattr(sys, "frozen", False):
        return
    agent = {"Label": AGENT_ID, "ProgramArguments": [sys.executable, "--background"], "RunAtLoad": True,
             "ProcessType": "Interactive"}
    try:
        data = plistlib.dumps(agent)
        if not AGENT.exists() or AGENT.read_bytes() != data:
            AGENT.parent.mkdir(parents=True, exist_ok=True)
            AGENT.write_bytes(data)
    except OSError as error:
        logging.warning("could not write the login item: %s", error)


class MacWindow:
    """The page in a normal Mac window; the server calls show() and hide() like the Windows flyout's."""

    def __init__(self, url: str, start_hidden: bool):
        self.url, self.start_hidden, self.window, self.quitting = url, start_hidden, None, False

    def show(self) -> None:
        if self.window:
            self.window.restore()
            self.window.show()

    def hide(self) -> None:
        if self.window:
            self.window.minimize()

    def toggle(self) -> None:
        self.show()

    def quit(self) -> None:
        self.quitting = True
        if self.window:
            self.window.destroy()

    def _closing(self):
        if self.quitting:
            return True
        threading.Thread(target=self.hide, daemon=True).start()
        return False                                   # keep running for the renewals: minimize instead

    def run(self) -> None:
        import webview

        self.window = webview.create_window(APP_NAME, self.url, width=WIDTH, height=HEIGHT, resizable=False,
                                            minimized=self.start_hidden, background_color="#F5F6F8")
        self.window.events.closing += self._closing
        webview.start(private_mode=False, storage_path=str(DATA / "webview"))


def selftest() -> int:
    """Imports everything the build needs and asks the signing engine for its version."""
    result = {"ok": True, "version": paths.VERSION, "platform": sys.platform}
    try:
        from pymobiledevice3.lockdown import create_using_usbmux  # noqa: F401
        from pymobiledevice3.usbmux import list_devices  # noqa: F401
        import webview  # noqa: F401

        from lphone import devices, installer, server  # noqa: F401
        assert (paths.STATIC / "index.html").exists(), "the page is missing"
        out = subprocess.run([str(installer.core_exe()), "version"], capture_output=True, timeout=30).stdout.decode()
        assert '"version"' in out, "the signing engine did not answer"
    except Exception as error:  # noqa: BLE001
        result = {"ok": False, "error": f"{error.__class__.__name__}: {error}"}
    (DATA / "selftest.json").write_text(json.dumps(result), encoding="utf-8")
    print(json.dumps(result))
    return 0 if result["ok"] else 1


def main(argv: list[str]) -> int:
    paths.ensure()
    if "--selftest" in argv:
        return selftest()
    lock = open(LOCK, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        _show_running_copy()
        return 0
    _setup_logging()
    _start_at_login()

    import uvicorn

    from lphone.installer import Installer
    from lphone.server import build_app

    port, secret = _free_port(), secrets.token_urlsafe(24)
    SESSION.write_text(json.dumps({"port": port, "secret": secret}), encoding="utf-8")
    os.chmod(SESSION, 0o600)
    window = MacWindow(f"http://127.0.0.1:{port}/", start_hidden="--background" in argv)
    installer = Installer()

    app = build_app(installer, window=window, secret=secret)
    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_config=None, access_log=False))
    server_thread = threading.Thread(target=server.run, name="server", daemon=True)
    server_thread.start()
    for _ in range(100):
        if server.started:
            break
        time.sleep(0.1)
    try:
        window.run()                  # blocks until Quit
    finally:
        installer.cancel()
        server.should_exit = True
        server_thread.join(15)
        try:
            SESSION.unlink()
        except OSError:
            pass
        fcntl.flock(lock, fcntl.LOCK_UN)
        lock.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
