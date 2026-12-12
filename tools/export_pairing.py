"""Writes this PC's pairing record with the iPhone (the one the PC app uses) as a pairing file for the iPhone app.

Reads it from Apple's service (usbmux) through pymobiledevice3; nothing on the phone or in the PC app changes.
The phone must be seen by Apple's service (on the same WiFi, or by cable) and unlocked.
Usage: python export_pairing.py <out.plist>
The output holds the pairing keys: it stays in the ignored `artifact` folder and never goes to Git.
"""
import asyncio
import plistlib
import sys


async def main(out: str) -> None:
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.usbmux import list_devices

    devices = await list_devices()
    if not devices:
        raise SystemExit("خدمة Apple لا ترى الجوال: افتح قفله وتأكّد أنه على شبكة الواي فاي نفسها (أو صِله بالكابل).")
    devices.sort(key=lambda d: 0 if str(d.connection_type).upper().startswith("USB") else 1)
    device = devices[0]
    lockdown = await create_using_usbmux(serial=device.serial, autopair=False)
    record = dict(lockdown.pair_record or {})
    for key in ("HostCertificate", "HostPrivateKey", "RootCertificate", "SystemBUID", "HostID", "WiFiMACAddress"):
        if key not in record:
            raise SystemExit(f"سجل الاقتران ناقص ({key}).")
    record["UDID"] = device.serial
    with open(out, "wb") as f:
        plistlib.dump(record, f)
    name = lockdown.short_info.get("DeviceName") or "iPhone"
    version = lockdown.short_info.get("ProductVersion") or ""
    print(f"OK {name} iOS {version} {device.serial}")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1]))
