"""Tray icon: the app's master switch.

White = ready; blue = an install or a renewal is running; orange = an iPhone needs attention (sign in again, or
renew failed). Left click toggles the window. Menu: open, then Quit last (at once, no box).
"""
from __future__ import annotations

import ctypes
import logging
import os
import threading
import uuid

from PIL import Image

from .paths import APP_NAME, ASSETS

log = logging.getLogger("lphone.tray")

TRAY_SIZE = 48
# Locational Phone's own tray identity; never reuse elsewhere. Runs from python.exe during
# development pass a throwaway one in LPHONE_TRAY_GUID, so Windows does not bind the real one
# to the wrong program path.
ICON_GUID = os.environ.get("LPHONE_TRAY_GUID") or "c3a71f0e-6b2d-4f85-9e14-7a5d0b8c2e61"
NIF_GUID = 0x20
NIM_ADD, NIM_DELETE = 0, 2
COLORS = {"ready": (255, 255, 255, 255), "busy": (10, 132, 255, 255), "attention": (255, 149, 0, 255)}
TIPS = {"ready": f"{APP_NAME} — ready", "busy": f"{APP_NAME} — installing on the iPhone",
        "attention": f"{APP_NAME} — an iPhone needs you"}
PIN_MASK = ASSETS / "tray-pin.png"


def pin_image(color: str = "ready", size: int = TRAY_SIZE) -> Image.Image:
    """The app's pin, 47 px high in a `size` square, tinted with the state's colour."""
    mask = Image.open(PIN_MASK).getchannel("A")
    height = size - 1
    width = max(1, round(mask.width * height / mask.height))
    mask = mask.resize((width, height), Image.LANCZOS)
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    img.paste(Image.new("RGBA", mask.size, COLORS[color]), ((size - width) // 2, (size - height) // 2), mask)
    return img


def _icon_class(pystray):
    """pystray Icon registered with the app's own GUID, so it never sticks to another app's icon."""
    base = pystray.Icon
    if not hasattr(base, "_message"):
        return base
    raw = uuid.UUID(ICON_GUID)

    class Icon(base):
        def _message(self, code, flags, **kwargs):
            from pystray._util import win32

            value = win32.NOTIFYICONDATAW.GUID(raw.time_low, raw.time_mid, raw.time_hi_version,
                                               (ctypes.c_ubyte * 8)(*raw.bytes[8:]))

            def send(message, message_flags, **extra):
                if getattr(self, "_no_guid", False):
                    identity = {"uID": 0}
                else:
                    identity = {"uFlags": message_flags | NIF_GUID, "guidItem": value}
                return win32.Shell_NotifyIcon(message, win32.NOTIFYICONDATAW(
                    cbSize=ctypes.sizeof(win32.NOTIFYICONDATAW), hWnd=self._hwnd,
                    **{"uFlags": message_flags, **identity}, **extra))

            if code == NIM_ADD and not getattr(self, "_no_guid", False):
                send(NIM_DELETE, 0)
            if not send(code, flags, **kwargs) and code == NIM_ADD and not getattr(self, "_no_guid", False):
                self._no_guid = True
                send(code, flags, **kwargs)

    return Icon


class Tray:
    def __init__(self, on_open, on_stop) -> None:
        self.on_open = on_open        # thread-safe callables
        self.on_stop = on_stop
        self.icon = None
        self.look = "ready"

    # The menu as plain (label, handler) pairs, so its order is testable without a tray.
    def entries(self):
        return [(f"Open {APP_NAME}", self.on_open), (None, None), (f"Quit {APP_NAME}", self.on_stop)]

    def start(self) -> bool:
        import pystray

        items = []
        for i, (label, handler) in enumerate(self.entries()):
            if label is None:
                items.append(pystray.Menu.SEPARATOR)
            else:
                items.append(pystray.MenuItem(label, (lambda h: lambda icon, item: h())(handler), default=(i == 0)))
        try:
            self.icon = _icon_class(pystray)("locational-phone", pin_image("ready"), TIPS["ready"], pystray.Menu(*items))
        except Exception as error:  # noqa: BLE001
            log.warning("tray create failed: %s", error)
            return False
        ready = threading.Event()
        threading.Thread(target=self.icon.run, kwargs={"setup": lambda icon: (setattr(icon, "visible", True), ready.set())},
                         name="tray", daemon=True).start()
        return ready.wait(10)

    def update(self, look: str) -> None:
        if look == self.look or look not in COLORS:
            return
        self.look = look
        if self.icon is not None:
            try:
                self.icon.icon = pin_image(look)
                self.icon.title = TIPS[look]
            except Exception as error:  # noqa: BLE001
                log.warning("tray paint failed: %s", error)

    def stop(self) -> None:
        if self.icon is not None:
            try:
                self.icon.stop()
            except Exception:  # noqa: BLE001
                pass
