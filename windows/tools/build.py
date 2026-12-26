"""Builds Locational Phone for Windows for release.

    python tools/build.py app        the program folder        dist/LocationalPhone/
    python tools/build.py setup      the installer             dist/LocationalPhone-Setup.exe   (needs Inno Setup 6)
    python tools/build.py site       the installer and the phone apps, cut into parts the site serves   ../cloud/site/_dl/
                                     (iPhone: the latest "Build IPA" run of this repository; Android: the release APK
                                     built in ../android with gradle assembleRelease)
    python tools/build.py all        the three, in order

The signing engine (core/, Rust) is built first with: cargo build --release (in core/).
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parent
APP, DIST, WORK = ROOT / "app", ROOT / "dist", ROOT / "build"
SETUP = DIST / "LocationalPhone-Setup.exe"
CORE = ROOT / "core" / "target" / "release" / "dlcore.exe"
SITE_DL = REPO / "cloud" / "site" / "_dl"
PART = 20 * 1024 * 1024          # Cloudflare serves static files up to 25 MiB each
ISCC = [Path(os.environ.get("LOCALAPPDATA", "")) / "Programs" / "Inno Setup 6" / "ISCC.exe",
        Path(r"C:\Program Files (x86)\Inno Setup 6\ISCC.exe"), Path(r"C:\Program Files\Inno Setup 6\ISCC.exe")]


def version() -> str:
    sys.path.insert(0, str(APP))
    from lphone.paths import VERSION
    return VERSION


def build_app() -> None:
    if not CORE.exists():
        raise SystemExit("dlcore.exe is missing: run cargo build --release in core/ first.")
    subprocess.run([
        sys.executable, "-m", "PyInstaller", "--noconfirm", "--clean", "--windowed", "--name", "LocationalPhone",
        "--icon", str(APP / "assets" / "app.ico"), "--version-file", str(ROOT / "tools" / "version_info.txt"),
        "--add-data", f"{APP / 'static'};static", "--add-data", f"{APP / 'assets'};assets", "--add-binary", f"{CORE};bin",
        "--collect-all", "pymobiledevice3", "--recursive-copy-metadata", "pymobiledevice3", "--collect-submodules", "uvicorn",
        "--hidden-import", "pystray._win32", "--exclude-module", "pytest", "--exclude-module", "IPython",
        "--exclude-module", "tkinter", "--exclude-module", "av",
        "--distpath", str(DIST), "--workpath", str(WORK), "--specpath", str(WORK), str(APP / "main.py"),
    ], check=True, cwd=APP)
    for name in ("LICENSE", "NOTICE"):
        shutil.copy(REPO / name, DIST / "LocationalPhone" / f"{name}.txt")


def build_setup() -> None:
    iscc = next((p for p in ISCC if p.exists()), None)
    if iscc is None:
        raise SystemExit("Inno Setup 6 (ISCC.exe) was not found.")
    subprocess.run([str(iscc), "/Qp", f"/DAppVersion={version()}", f"/DSourceDir={DIST / 'LocationalPhone'}",
                    f"/DOutputDir={DIST}", f"/DIconFile={APP / 'assets' / 'app.ico'}", str(ROOT / "tools" / "setup.iss")], check=True)


def cut(data: bytes, name: str, folder: Path, stem: str) -> dict:
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    parts = []
    for i in range(0, len(data), PART):
        part = f"{stem}.{i // PART:03d}.part"
        (folder / part).write_bytes(data[i:i + PART])
        parts.append(part)
    manifest = {"name": name, "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "parts": parts}
    (folder / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return manifest


def iphone_app() -> bytes:
    work = WORK / "ipa"
    shutil.rmtree(work, ignore_errors=True)
    run = json.loads(subprocess.run(["gh", "run", "list", "--workflow", "build.yml", "--status", "success", "-L", "1",
                                     "--json", "databaseId"], capture_output=True, text=True, check=True, cwd=REPO).stdout)
    if not run:
        raise SystemExit("No successful iPhone build yet.")
    subprocess.run(["gh", "run", "download", str(run[0]["databaseId"]), "-n", "Locational", "-D", str(work)], check=True, cwd=REPO)
    ipa = work / "Locational-unpaired.ipa"
    expected = (work / "Locational-unpaired.ipa.sha256").read_text().split()[0].lower()
    data = ipa.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise SystemExit("The iPhone build does not match its checksum.")
    return data


def mac_dmg() -> bytes:
    """Locational Phone for Mac, from the latest successful mac.yml run (built and checked on a macOS runner)."""
    work = WORK / "mac"
    shutil.rmtree(work, ignore_errors=True)
    run = json.loads(subprocess.run(["gh", "run", "list", "--workflow", "mac.yml", "--status", "success", "-L", "1",
                                     "--json", "databaseId"], capture_output=True, text=True, check=True, cwd=REPO).stdout)
    if not run:
        raise SystemExit("No successful Mac build yet.")
    subprocess.run(["gh", "run", "download", str(run[0]["databaseId"]), "-n", "LocationalPhone-Mac", "-D", str(work)],
                   check=True, cwd=REPO)
    return (work / "LocationalPhone-Mac.dmg").read_bytes()


def build_mac_site() -> None:
    print(json.dumps(cut(mac_dmg(), "LocationalPhone-Mac.dmg", SITE_DL / "dmg", "dmg") | {"version": version()}, indent=2))


def build_site() -> None:
    build_mac_site()
    out = {"setup": cut(SETUP.read_bytes(), SETUP.name, SITE_DL / "setup", "setup") | {"version": version()},
           "ipa": cut(iphone_app(), "Locational.ipa", SITE_DL / "ipa", "ipa")}
    apk = REPO / "android" / "app" / "build" / "outputs" / "apk" / "release" / "app-release.apk"
    if apk.exists():
        out["apk"] = cut(apk.read_bytes(), "Locational.apk", SITE_DL / "apk", "apk")
    else:
        print("No release APK: build it in", REPO / "android", "(gradle assembleRelease); the Android download is skipped.")
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    subprocess.run([sys.executable, str(REPO / "ci" / "version_guard.py"), "build", "Desktop"], check=True)
    step = sys.argv[1] if len(sys.argv) > 1 else "all"
    if step in ("app", "all"):
        build_app()
    if step in ("setup", "all"):
        build_setup()
    if step in ("site", "all"):
        build_site()
    if step == "mac-site":          # only the Mac download, after a new mac.yml run
        build_mac_site()
