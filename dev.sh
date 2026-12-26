#!/bin/bash
# Builds Optician.app with Xcode, signs it, puts it in /Applications and opens it.
#   ./dev.sh --no-install   build and sign only: build/Optician.app
set -euo pipefail
cd "$(dirname "$0")"

./scripts/fetch-sparkle.sh
xcodegen generate -q
echo "==> Building Optician"
xcodebuild -quiet -project Crisp.xcodeproj -scheme Crisp -configuration Release \
    -derivedDataPath build/xcode -destination "platform=macOS,arch=$(uname -m)" \
    ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build

PRODUCTS=build/xcode/Build/Products/Release
APP=build/Optician.app
rm -rf "$APP"
ditto "$PRODUCTS/Optician.app" "$APP"
cp "$PRODUCTS/opticianctl" "$APP/Contents/MacOS/"
xattr -cr "$APP"

# A real identity keeps the Accessibility permission across builds; an ad hoc signature loses it every time.
SIGN_ID="${OPTICIAN_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')}"
[ -n "$SIGN_ID" ] || { SIGN_ID=-; echo "==> No signing identity: signing ad hoc"; }
# Inside out. Sparkle's sandbox helpers are not used, and would need signing too.
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"
codesign --force -s "$SIGN_ID" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force -s "$SIGN_ID" "$APP/Contents/MacOS/opticianctl"
codesign --force -s "$SIGN_ID" --entitlements Crisp/Crisp.entitlements "$APP"
codesign --verify --strict "$APP"
echo "==> Built $APP"
[ "${1:-}" != "--no-install" ] || exit 0

ID=io.github.noahsabaj.optician
running() { pgrep -f "/Applications/Optician.app/Contents/MacOS/Optician" >/dev/null; }
if running; then
    osascript -e "quit app id \"$ID\"" >/dev/null 2>&1 || true
    for _ in $(seq 20); do running || break; sleep 0.25; done
    if running; then echo "error: Optician is still running; quit it and try again" >&2; exit 1; fi
fi
rm -rf /Applications/Optician.app
ditto "$APP" /Applications/Optician.app
# Right after a quit, macOS can refuse once.
open /Applications/Optician.app 2>/dev/null || { sleep 2; open /Applications/Optician.app; }
echo "==> Optician is in /Applications and running"
