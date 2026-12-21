#!/usr/bin/env bash
# macOS installer E2E on a disposable CI runner:
# DMG mount -> copy to /Applications -> launch (engine must spawn) ->
# uninstall -> PKG install -> launch installed app -> uninstall -> verify gone.
# Usage: ci-macos-installer-e2e.sh <arch> <screenshot-out.png>
set -euxo pipefail
ARCH="$1"; SHOT="$2"
DMG=$(ls dist/macos/MICS-*-macos-"$ARCH".dmg | head -n1)
PKG=$(ls dist/macos/MICS-*-macos-"$ARCH".pkg | head -n1)
echo "DMG: $DMG"; echo "PKG: $PKG"

launch_and_check() {
  local label="$1"
  test -x /Applications/MICS.app/Contents/MacOS/MICS
  test -x /Applications/MICS.app/Contents/MacOS/mics-engine
  echo "==> launch installed app ($label)"
  bash scripts/ci-screenshot-unix.sh \
    /Applications/MICS.app/Contents/MacOS/MICS "$SHOT"
  pkill -f 'MICS.app/Contents/MacOS/MICS' 2>/dev/null || true
  sleep 2
}

echo "==> DMG install"
MOUNT=$(mktemp -d)
hdiutil attach "$DMG" -mountpoint "$MOUNT" -nobrowse -quiet
trap 'hdiutil detach "$MOUNT" -quiet 2>/dev/null || true' EXIT
test -d "$MOUNT/MICS.app"
sudo rm -rf /Applications/MICS.app
sudo cp -R "$MOUNT/MICS.app" /Applications/
hdiutil detach "$MOUNT" -quiet; trap - EXIT
launch_and_check "from DMG"
echo "==> DMG uninstall"
sudo sh packaging/macos/uninstall-macos.sh
test ! -d /Applications/MICS.app
echo "DMG install/launch/uninstall: OK"

echo "==> PKG install"
sudo installer -pkg "$PKG" -target /
ls -la /Applications/ | grep -i mics || true
ls -la /Library/LaunchAgents/ | grep -i mics || true
ls -la "/Library/Application Support/" | grep -i mics || true
pkgutil --pkgs | grep -i mics || true
test -d /Applications/MICS.app
test -f /Library/LaunchAgents/com.kullworks.mics.engine.plist
test -x "/Library/Application Support/MICS/uninstall-macos.sh"
pkgutil --pkg-info com.kullworks.mics
launch_and_check "from PKG"
echo "==> PKG uninstall"
sudo sh "/Library/Application Support/MICS/uninstall-macos.sh"
test ! -d /Applications/MICS.app
test ! -f /Library/LaunchAgents/com.kullworks.mics.engine.plist
test ! -d "/Library/Application Support/MICS"
if pkgutil --pkg-info com.kullworks.mics >/dev/null 2>&1; then
  echo "error: pkg receipt still present after uninstall" >&2; exit 1
fi
echo "PKG install/launch/uninstall: OK"
