#!/usr/bin/env bash
# Downloads idevice (github.com/jkcoxson/idevice), pinned by hash, into Vendor/. Used by both workflows.
set -euo pipefail
IDEVICE_VERSION=v0.1.68
IDEVICE_SHA256=c9eccdd1942de756d746a2569d93302774ab0eff1cff314ec8118f768b3d8dc7
curl -fsSL -o idevice.zip \
  "https://github.com/jkcoxson/idevice/releases/download/${IDEVICE_VERSION}/idevice-xcframework-${IDEVICE_VERSION}.zip"
echo "${IDEVICE_SHA256}  idevice.zip" | shasum -a 256 -c -
rm -rf vendor-tmp Vendor && mkdir -p vendor-tmp Vendor
unzip -q idevice.zip -d vendor-tmp
mv vendor-tmp/swift/IDevice.xcframework Vendor/
rm -rf vendor-tmp idevice.zip
ls Vendor/IDevice.xcframework
