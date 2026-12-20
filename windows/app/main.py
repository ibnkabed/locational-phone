"""Locational Phone for Windows: installs Locational on the iPhone and renews it every 3 days.

Tray icon + flyout window + local server, in one process. A second start only shows the window of the copy that is
already running. `--show` opens the window at start (the installer's "Launch" uses it); `--selftest` checks the
build without a phone.
"""
from __future__ import annotations

import ctypes
import json
import logging
import secrets
import socket
import sys
import threading
import time
import urllib.request
from logging.handlers import RotatingFileHandler

from lphone import paths
from lphone.paths import DATA, LOGS

MUTEX = "Local\\IbnKabed.LocationalPhone"
APP_ID = "IbnKabed.LocationalPhone"
SESSION = DATA / "session.json"
PREFERRED_PORT = 47912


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
        ctypes.windll.user32.AllowSetForegroundWindow(-1)
        urllib.request.urlopen(request, timeout=5).close()
    except Exception:  # noqa: BLE001
        pass


def selftest() -> int:
    """Imports everything the build needs and asks the signing engine for its version."""
    result = {"ok": True, "version": paths.VERSION}
    try:
        from pymobiledevice3.lockdown import create_using_usbmux  # noqa: F401
        from pymobiledevice3.usbmux import list_devices  # noqa: F401
        import subprocess

        from lphone import devices, flyout, installer, server, tray  # noqa: F401
        assert (paths.STATIC / "index.html").exists() and (paths.ASSETS / "tray-pin.png").exists()
        tray.pin_image("ready")
        out = subprocess.run([str(installer.core_exe()), "version"], capture_output=True, timeout=30,
                             creationflags=installer.NO_WINDOW).stdout.decode()
        assert '"version"' in out, "the signing engine did not answer"
    except Exception as error:  # noqa: BLE001
        result = {"ok": False, "error": f"{error.__class__.__name__}: {error}"}
    (DATA / "selftest.json").write_text(json.dumps(result), encoding="utf-8")
    return 0 if result["ok"] else 1


def main(argv: list[str]) -> int:
    paths.ensure()
    if "--selftest" in argv:
        return selftest()
    kernel32 = ctypes.windll.kernel32
    mutex = kernel32.CreateMutexW(None, False, MUTEX)
    if kernel32.GetLastError() == 183:          # ERROR_ALREADY_EXISTS
        _show_running_copy()
        return 0
    _setup_logging()
    try:
        ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID(APP_ID)
    except Exception:  # noqa: BLE001
        pass

    import uvicorn

    from lphone.flyout import Flyout
    from lphone.installer import Installer
    from lphone.server import build_app
    from lphone.tray import ICON_GUID, Tray

    port, secret = _free_port(), secrets.token_urlsafe(24)
    SESSION.write_text(json.dumps({"port": port, "secret": secret}), encoding="utf-8")
    flyout = Flyout(f"http://127.0.0.1:{port}/", ICON_GUID)
    tray = Tray(on_open=flyout.toggle, on_stop=flyout.quit)
    for _ in range(3):
        if tray.start():
            break
        time.sleep(2)
    else:
        logging.error("tray icon failed three times; the app does not run without it")
        return 1
    installer = Installer(on_change=tray.update)
    tray.update(installer.look())

    app = build_app(installer, window=flyout, secret=secret)
    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_config=None, access_log=False))
    server_thread = threading.Thread(target=server.run, name="server", daemon=True)
    server_thread.start()
    for _ in range(100):
        if server.started:
            break
        time.sleep(0.1)
    if "--show" in argv:
        threading.Timer(1.0, flyout.show).start()
    try:
        flyout.run()                  # blocks until Quit
    finally:
        installer.cancel()
        server.should_exit = True
        server_thread.join(15)
        tray.stop()
        try:
            SESSION.unlink()
        except OSError:
            pass
        kernel32.CloseHandle(mutex)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
