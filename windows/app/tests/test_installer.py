"""Locational Phone for Windows: the parts that run without an iPhone."""
from __future__ import annotations

import json
import plistlib
import zipfile

import pytest

from lphone import installer as ins
from lphone.installer import Installer, Refused, phone_hash, with_pairing


def test_phone_hash_is_the_ios_hash():
    import hashlib
    assert phone_hash("ABC") == hashlib.sha256(b"lphone-ios:ABC").hexdigest()
    assert phone_hash("ABC") != phone_hash("ABD")


def test_pairing_and_pass_go_inside_the_bundle(tmp_path):
    ipa = tmp_path / "a.ipa"
    with zipfile.ZipFile(ipa, "w") as z:
        z.writestr("Payload/Locational.app/Info.plist", b"plist")
        z.writestr("Payload/Locational.app/pass.txt", b"old")
        z.writestr("Payload/Locational.app/Frameworks/X.framework/Info.plist", b"x")
    out = with_pairing(ipa, plistlib.dumps({"UDID": "u"}), tmp_path / "b.ipa", "TOKEN")
    with zipfile.ZipFile(out) as z:
        names = z.namelist()
        assert names.count("Payload/Locational.app/pass.txt") == 1
        assert z.read("Payload/Locational.app/pass.txt") == b"TOKEN"
        assert plistlib.loads(z.read("Payload/Locational.app/pairing.plist"))["UDID"] == "u"


def test_not_an_iphone_app_is_refused(tmp_path):
    ipa = tmp_path / "a.ipa"
    with zipfile.ZipFile(ipa, "w") as z:
        z.writestr("hello.txt", b"x")
    with pytest.raises(ValueError):
        with_pairing(ipa, b"", tmp_path / "b.ipa", "T")


def test_activate_without_a_key_asks_for_one():
    with pytest.raises(Refused) as e:
        ins.activate("u", "")
    assert e.value.reason == "license_needed"


def test_service_refusal_reads_its_reason(monkeypatch):
    import io
    import urllib.error

    def fail(*a, **k):
        raise urllib.error.HTTPError("u", 403, "x", {}, io.BytesIO(json.dumps({"reason": "key_other_phone"}).encode()))
    monkeypatch.setattr(ins.urllib.request, "urlopen", fail)
    with pytest.raises(Refused) as e:
        ins.activate("u", "KEY")
    assert e.value.reason == "key_other_phone" and "another phone" in str(e.value)


def test_renewal_every_3_days_only_when_reachable_and_saved(tmp_path):
    inst = Installer(tmp_path / "r.json")
    now = 1_000_000_000
    inst.records = [
        {"udid": "a", "installed_at": now - 3 * ins.DAY - 1, "saved": True, "key": "K", "apple_id": "x@y"},
        {"udid": "b", "installed_at": now - 1 * ins.DAY, "saved": True, "key": "K", "apple_id": "x@y"},
        {"udid": "c", "installed_at": now - 4 * ins.DAY, "saved": False, "key": "K", "apple_id": "x@y"},
        {"udid": "d", "installed_at": now - 4 * ins.DAY, "saved": True, "key": "K", "apple_id": "x@y", "stopped": "sub_inactive"},
    ]
    assert inst.due(["a", "b", "c", "d"], now)["udid"] == "a"
    assert inst.due(["b", "c", "d"], now) is None          # not reachable, too early, not saved, stopped
    inst.records[0]["last_try"] = now - 60
    assert inst.due(["a"], now) is None                     # tried a minute ago


def test_the_key_never_reaches_the_page(tmp_path):
    inst = Installer(tmp_path / "r.json")
    inst.records = [{"udid": "a", "name": "iPhone", "key": "SECRETKEY", "installed_at": 1}]
    view = json.dumps(inst.view())
    assert "SECRETKEY" not in view and '"has_key": true' in view


def test_records_survive_a_restart(tmp_path):
    inst = Installer(tmp_path / "r.json")
    inst.remember_phone({"udid": "a", "name": "My iPhone", "ios": "26.1"})
    assert Installer(tmp_path / "r.json").record("a")["name"] == "My iPhone"


def test_tray_menu_ends_with_quit():
    from lphone.tray import Tray
    entries = Tray(lambda: None, lambda: None).entries()
    assert entries[0][0] == "Open Locational Phone" and entries[-1][0] == "Quit Locational Phone"


def test_api_needs_the_session_secret(tmp_path):
    from fastapi.testclient import TestClient
    from lphone.server import build_app
    app = build_app(Installer(tmp_path / "r.json"), secret="s3")
    client = TestClient(app)
    assert client.post("/api/install", json={}).status_code == 403
    r = client.post("/api/install", json={"udid": "nope", "key": "", "apple_id": "a@b"}, headers={"x-lphone": "s3"})
    assert r.status_code in (402, 409)
    page = client.get("/")
    assert page.status_code == 200 and 'content="s3"' in page.text
