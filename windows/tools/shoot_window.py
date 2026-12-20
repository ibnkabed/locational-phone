"""Draws the window's own page (windows/app/static) with sample data for the demo video:
    python -I windows/tools/shoot_window.py windows/app exports/simulator-screens/windows 400 640
"""
import json, sys, mimetypes
from pathlib import Path
from playwright.sync_api import sync_playwright
app, out, w, h = Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
state = {"phase": None, "job": None, "busy": False, "online": ["U1"],
         "iphones": [{"udid": "U1", "name": "iPhone", "ios": "26.2", "has_key": True, "saved": True,
                      "installed_at": 1, "left_s": 6 * 86400, "renew_in_s": 2 * 86400 + 3600}]}
def handle(route):
    p = route.request.url.split("lphone.test", 1)[1].split("?")[0]
    if p.startswith("/api/status"): return route.fulfill(json=state)
    if p.startswith("/api/"): return route.fulfill(json={})
    f = app / "static" / "index.html" if p in ("/", "") else app / p.lstrip("/")
    body = f.read_bytes()
    if f.name == "index.html": body = body.replace(b"{{SECRET}}", b"x")
    route.fulfill(body=body, content_type=mimetypes.guess_type(f.name)[0] or "text/html")
with sync_playwright() as pw:
    b = pw.chromium.launch(channel="msedge")
    pg = b.new_page(viewport={"width": w, "height": h}, device_scale_factor=3)
    pg.route("**/*", handle)
    pg.goto("http://lphone.test/"); pg.wait_for_timeout(1500)
    pg.screenshot(path=str(out / "win-installed.png"))
    pg.click("[data-form]"); pg.wait_for_timeout(500)
    pg.fill("#key", "4F1C2A9B-7D3E8C21-B5A06F44-9E2D1C7A"); pg.fill("#appleid", "name@example.com")
    pg.screenshot(path=str(out / "win-install-form.png"))
    b.close()
