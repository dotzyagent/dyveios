#!/bin/bash
set -euxo pipefail

# The first browser upload missed DyveIOS/Assets.xcassets, while project.yml
# requires ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon. Recreate a valid
# catalog/icon in CI if those files are absent, so a partial upload cannot
# fail actool again. Existing uploaded assets are left untouched.
ICON_DIR="DyveIOS/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$ICON_DIR"
if [ ! -f "DyveIOS/Assets.xcassets/Contents.json" ]; then
  printf '%s' '{"info":{"author":"xcode","version":1}}' > "DyveIOS/Assets.xcassets/Contents.json"
fi
if [ ! -f "$ICON_DIR/Contents.json" ]; then
  printf '%s' '{"images":[{"filename":"icon-1024.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' > "$ICON_DIR/Contents.json"
fi
if [ ! -f "$ICON_DIR/icon-1024.png" ]; then
  python3 - "$ICON_DIR/icon-1024.png" <<'PY'
import struct, sys, zlib
path = sys.argv[1]
w = h = 1024
rows = []
for y in range(h):
    row = bytearray([0])
    for x in range(w):
        # Blue-to-purple diagonal, no alpha (App Store icons must be opaque).
        t = (x + y) / (2 * (w - 1))
        row += bytes((int(20 + 100 * t), int(80 - 40 * t), int(255 - 60 * t)))
    rows.append(bytes(row))
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(b"".join(rows), 6))
png += chunk(b"IEND", b"")
open(path, "wb").write(png)
PY
fi
find DyveIOS -type f | sort

brew list xcodegen >/dev/null 2>&1 || brew install xcodegen
xcodegen generate
xcodebuild -project DyveIOS.xcodeproj -scheme DyveIOS -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
APP=$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -1)
test -n "$APP"
rm -rf Payload DyveIOS.ipa
mkdir Payload
cp -R "$APP" Payload/
zip -qry DyveIOS.ipa Payload
ls -lh DyveIOS.ipa
unzip -l DyveIOS.ipa | head -40
