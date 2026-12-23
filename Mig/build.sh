#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
APP=Payload/Mig.app
mkdir -p "$APP"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>CFBundleDisplayName</key><string>Миг</string>
<key>CFBundleName</key><string>Mig</string>
<key>CFBundleIdentifier</key><string>app.mig.nearbycam</string>
<key>CFBundleExecutable</key><string>Mig</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSRequiresIPhoneOS</key><true/>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>MinimumOSVersion</key><string>17.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
<key>NSCameraUsageDescription</key><string>Снимай фото для чата и личных историй.</string>
<key>NSPhotoLibraryAddUsageDescription</key><string>Сохраняй обработанные фото в галерею.</string>
<key>NSLocalNetworkUsageDescription</key><string>Ищи друзей поблизости и отправляй им фото и сообщения.</string>
<key>NSBonjourServices</key><array><string>_mig-pics._tcp</string><string>_mig-pics._udp</string></array>
<key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconFiles</key><array><string>Icon60</string></array></dict></dict>
</dict></plist>
PLIST
plutil -lint "$APP/Info.plist"
python3 - <<'PY'
import struct,zlib,math
def chunk(kind,b):
    return struct.pack('>I',len(b))+kind+b+struct.pack('>I',zlib.crc32(kind+b))
for n,scale in [(120,2),(180,3)]:
    rows=bytearray()
    for j in range(n):
        rows.append(0)
        for i in range(n):
            x,y=(i+0.5)/n,(j+0.5)/n
            radius=math.hypot(x-.5,y-.5)
            ring=.265<radius<.343 and abs(x+.56*y-.78)>.092
            bolt=(.17<y<.56 and .715-.72*y<x<.654-.26*y) or (.44<y<.83 and .596-.26*y<x<1.005-.72*y)
            rows.extend((16,18,22) if ring or bolt else (int(216-44*y),255,int(65+52*x)))
    img=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>2I5B',n,n,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b'')
    open('Payload/Mig.app/Icon60@%dx.png'%scale,'wb').write(img)
PY
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -O -module-name Mig \
  -target arm64-apple-ios17.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -Xlinker -no_adhoc_codesign \
  "$ROOT"/Mig/*.swift -o "$APP/Mig"
file "$APP/Mig"
xcrun lipo "$APP/Mig" -verify_arch arm64
xcrun vtool -show-build "$APP/Mig" | grep -E 'platform[[:space:]]+IOS
test -x "$APP/Mig"
zip -qry Mig.ipa Payload
unzip -t Mig.ipa
python3 - <<'PY'
import plistlib, zipfile
with zipfile.ZipFile('Mig.ipa') as f:
    p = 'Payload/Mig.app/'
    info = plistlib.loads(f.read(p+'Info.plist'))
    assert info['CFBundleIdentifier'] == 'app.mig.nearbycam'
    assert f.getinfo(p+info['CFBundleExecutable']).external_attr >> 16 & 0o111
    assert all(p+'Icon60@%dx.png'%n in f.namelist() for n in [2,3])
    assert not any(i.endswith(('.mobileprovision','.p12')) for i in f.namelist())
    print('IPA layout OK')
PY
shasum -a 256 Mig.ipa
mv Mig.ipa "$ROOT/Mig.ipa"

test -x "$APP/Mig"
zip -qry Mig.ipa Payload
unzip -t Mig.ipa
shasum -a 256 Mig.ipa
mv Mig.ipa "$ROOT/Mig.ipa"
