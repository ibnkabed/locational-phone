"""Where Locational Phone (for Windows, and for Mac) keeps its files.

Program files (page, icons, the signing engine) sit beside the code, or inside the bundle when frozen.
User data (iPhones, the key, logs) lives in %LOCALAPPDATA%\\Locational Phone, or ~/Library/Application Support/Locational Phone.
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

APP_NAME = "Locational Phone"
VERSION = "1.0.1"

if getattr(sys, "frozen", False):
    ROOT = Path(getattr(sys, "_MEIPASS", Path(sys.executable).parent))
else:
    ROOT = Path(__file__).resolve().parents[1]

if sys.platform == "darwin":
    _HOME = Path.home() / "Library" / "Application Support"
else:
    _HOME = Path(os.environ.get("LOCALAPPDATA", Path.home()))
DATA = Path(os.environ.get("LPHONE_DATA") or (_HOME / APP_NAME))
LOGS = DATA / "logs"
STATIC = ROOT / "static"
ASSETS = ROOT / "assets"
CLOUD_URL = os.environ.get("LPHONE_CLOUD") or "https://locational-phone.pages.dev"


def ensure() -> None:
    DATA.mkdir(parents=True, exist_ok=True)
    LOGS.mkdir(parents=True, exist_ok=True)
