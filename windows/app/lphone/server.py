"""The local server behind the window: the page and its JSON API, on 127.0.0.1 only.

Every API call carries the session secret the window was given, so no other page on this PC can drive it.
"""
from __future__ import annotations

import asyncio
import logging
import secrets
import time

from .devices import DeviceStore, add_by_cable
from .installer import Installer, Refused
from .paths import APP_NAME, DATA, STATIC

log = logging.getLogger("lphone.server")

RENEW_CHECK_S = 20 * 60     # how often the iPhones' 3 days are checked


async def online_udids() -> list[str]:
    """The iPhones Apple's device service reaches now (cable or Wi-Fi)."""
    from pymobiledevice3.usbmux import list_devices

    try:
        return [d.serial for d in await list_devices()]
    except Exception as error:  # noqa: BLE001
        log.info("device list: %s", error)
        return []


def build_app(installer: Installer, window=None, secret: str | None = None):
    from fastapi import Body, FastAPI, HTTPException, Request
    from fastapi.responses import HTMLResponse, JSONResponse
    from fastapi.staticfiles import StaticFiles

    secret = secret or secrets.token_urlsafe(24)
    store = DeviceStore(DATA / "devices.json")
    adding = {"busy": False}
    online: dict = {"udids": [], "at": 0.0}

    async def renewals():
        while True:
            try:
                online["udids"], online["at"] = await online_udids(), time.time()
                if installer.renew_due(online["udids"]):
                    log.info("renewal started")
            except Exception as error:  # noqa: BLE001
                log.warning("renewal check: %s", error)
            await asyncio.sleep(RENEW_CHECK_S)

    async def lifespan(app):
        task = asyncio.create_task(renewals())
        yield
        task.cancel()

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

    @app.middleware("http")
    async def guard(request: Request, call_next):
        if request.url.path.startswith("/api/") and not secrets.compare_digest(request.headers.get("x-lphone", ""), secret):
            return JSONResponse({"error": "forbidden"}, 403)
        return await call_next(request)

    def view() -> dict:
        return {**installer.view(), "adding": adding["busy"], "online": online["udids"]}

    def failed(error: Exception, code: int = 409):
        return JSONResponse({**view(), "error": str(error) or error.__class__.__name__}, code)

    @app.get("/api/status")
    async def status():
        if time.time() - online["at"] > 15:
            online["udids"], online["at"] = await online_udids(), time.time()
        return view()

    @app.post("/api/add")
    async def add():
        if adding["busy"]:
            return failed(RuntimeError("Already waiting for an iPhone."))
        adding["busy"] = True
        try:
            info = await add_by_cable(store)
            installer.remember_phone(info)
            online["at"] = 0
            return {**view(), "added": info.get("name") or "iPhone"}
        except Exception as error:  # noqa: BLE001
            return failed(error)
        finally:
            adding["busy"] = False

    @app.post("/api/install")
    async def install(body: dict = Body(...)):
        try:
            installer.install(str(body.get("udid", "")), str(body.get("key", "")), str(body.get("apple_id", "")).strip(),
                              bool(body.get("remember", True)))
        except Refused as error:
            return failed(error, 402)
        except (RuntimeError, ValueError) as error:
            return failed(error)
        return view()

    @app.post("/api/answer")
    async def answer(body: dict = Body(...)):
        installer.answer({k: body[k] for k in ("password", "code", "sms", "devices", "resend") if k in body})
        return view()

    @app.post("/api/cancel")
    async def cancel():
        installer.cancel()
        return view()

    @app.post("/api/clear")
    async def clear():
        installer.clear()
        return view()

    @app.post("/api/forget")
    async def forget(body: dict = Body(...)):
        udid = str(body.get("udid", ""))
        installer.forget(udid)
        store.forget(udid)
        return view()

    @app.post("/api/open")
    async def open_link(body: dict = Body(...)):
        url = str(body.get("url", ""))
        if not url.startswith("https://"):
            raise HTTPException(400, "Only https links can be opened")
        import webbrowser
        await asyncio.to_thread(webbrowser.open, url)
        return {"ok": True}

    @app.post("/api/window/show")
    async def show_window():
        if window:
            window.show()
        return {"ok": True}

    @app.post("/api/window/hide")
    async def hide_window():
        if window:
            window.hide()
        return {"ok": True}

    @app.get("/")
    async def index():
        page = (STATIC / "index.html").read_text(encoding="utf-8").replace("{{SECRET}}", secret)
        return HTMLResponse(page, headers={"Cache-Control": "no-store"})

    app.mount("/static", StaticFiles(directory=STATIC), name="static")
    app.title = APP_NAME
    return app
