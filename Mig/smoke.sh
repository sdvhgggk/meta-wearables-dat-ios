#!/bin/bash
set -euo pipefail
ROOT="$PWD"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
unzip -q "$ROOT/Mig.ipa"
APP=Payload/Mig.app
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next((d["udid"] for os,ds in json.load(sys.stdin)["devices"].items() if "iOS" in os for d in ds if d["name"].startswith("iPhone")), ""))')
if [ -z "$device" ]; then echo "::warning::No iPhone simulator installed"; exit 0; fi
xcrun simctl boot "$device" || xcrun simctl bootstatus "$device" -b
plutil -replace CFBundleSupportedPlatforms.0 -string iPhoneSimulator "$APP/Info.plist"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -module-name Mig \
  -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  "$ROOT"/Mig/*.swift -o "$APP/Mig"
codesign --force --sign - "$APP"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$APP"
result=$(xcrun simctl launch "$device" app.mig.nearbycam)
echo "$result"
sleep 8
pid=$(echo "$result" | awk '{print $NF}')
ps -p "$pid" -o comm= | grep '/Mig.app/Mig'
echo "Simulator launch OK"
