#!/bin/bash
# Copies the NDI® SDK's headers (and the iPhone/iPad library) into Vendor/NDI from an installed
# "NDI SDK for Apple" (download it from https://ndi.video/for-developers/ndi-sdk/ ; it asks you to accept
# NDI's licence). Vendor/NDI is not committed: the SDK is licensed separately by Vizrt NDI AB.
# NDI® is a registered trademark of Vizrt NDI AB.
set -euo pipefail
cd "$(dirname "$0")/.."
SDK="${1:-/Library/NDI SDK for Apple}"
[ -f "$SDK/include/Processing.NDI.Lib.h" ] || { echo "No NDI SDK at $SDK" >&2; exit 1; }
rm -rf Vendor/NDI && mkdir -p Vendor/NDI/lib/iOS
cp -R "$SDK/include" Vendor/NDI/include
cp "$SDK/lib/iOS/libndi_ios.a" Vendor/NDI/lib/iOS/
cp "$SDK/NDI SDK License Agreement.pdf" "$SDK/Version.txt" Vendor/NDI/
echo "✓ $(cat "$SDK/Version.txt") in Vendor/NDI"
