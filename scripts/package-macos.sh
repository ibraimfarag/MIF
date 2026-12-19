#!/usr/bin/env bash
# Package MICS for macOS: .app bundle -> DMG (default) and/or PKG.
#
# UNSIGNED by default. Signing + notarization need a paid Apple Developer
# account and are release-owner steps; see docs/PLATFORM-PARITY.md
# ("macOS signing and notarization") for the exact commands. If
# MICS_MACOS_SIGN_IDENTITY is set, the .app is codesigned with the hardened
# runtime before packaging; notarization is still a separate manual step
# because it needs Apple credentials this script must never see.
#
# Must run on macOS (Xcode + Flutter macOS toolchain). It refuses elsewhere
# instead of producing a broken artifact on Linux/Windows.
#
# Usage:
#   scripts/package-macos.sh [--dmg] [--pkg] [--skip-build]
# Env:
#   MICS_VERSION              override version (default: pubspec.yaml)
#   MICS_MACOS_SIGN_IDENTITY  e.g. "Developer ID Application: Name (TEAMID)"
#   MICS_ENGINE_BIN           prebuilt mics-engine binary to bundle into
#                             Contents/MacOS/ (default: engine/target/release)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: package-macos.sh must run on macOS (found $(uname -s))." >&2
  echo "       A .app/DMG/PKG cannot be built or signed from another OS." >&2
  exit 1
fi

WANT_DMG=0
WANT_PKG=0
SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --dmg) WANT_DMG=1 ;;
    --pkg) WANT_PKG=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
  esac
done
# Default: DMG only (the drag-to-Applications image users expect).
if [[ $WANT_DMG -eq 0 && $WANT_PKG -eq 0 ]]; then WANT_DMG=1; fi

VERSION="${MICS_VERSION:-$(sed -n 's/^version:[[:space:]]*\([0-9][0-9.]*\).*/\1/p' pubspec.yaml | head -n1)}"
if [[ -z "$VERSION" ]]; then
  echo "error: could not read version from pubspec.yaml; set MICS_VERSION." >&2
  exit 1
fi
ARCH="$(uname -m)" # arm64 or x86_64; a universal build is a release decision, not a default
DIST="$ROOT/dist/macos"
mkdir -p "$DIST"

if [[ $SKIP_BUILD -eq 0 ]]; then
  echo "==> flutter build macos --release"
  flutter build macos --release
  echo "==> cargo build --release (engine)"
  (cd engine && cargo build --release)
fi

APP="$(find build/macos/Build/Products/Release -maxdepth 1 -name '*.app' | head -n1)"
if [[ -z "$APP" || ! -d "$APP" ]]; then
  echo "error: no .app under build/macos/Build/Products/Release." >&2
  echo "       Run without --skip-build, or check that macos/ exists" >&2
  echo "       (flutter create --platforms=macos .)." >&2
  exit 1
fi
APP_NAME="$(basename "$APP")"
echo "==> app bundle: $APP"

# Bundle the engine next to the UI executable. NOTE: the engine's IPC is a
# Windows named pipe today; bundling the binary does not make the unix
# engine reachable from the UI. See docs/PLATFORM-PARITY.md blockers.
ENGINE_BIN="${MICS_ENGINE_BIN:-$ROOT/engine/target/release/mics-engine}"
if [[ -f "$ENGINE_BIN" ]]; then
  cp "$ENGINE_BIN" "$APP/Contents/MacOS/mics-engine"
  chmod +x "$APP/Contents/MacOS/mics-engine"
  echo "==> bundled engine: $ENGINE_BIN"
else
  echo "warning: engine binary not found at $ENGINE_BIN; packaging UI only." >&2
  echo "         Set MICS_ENGINE_BIN or build the engine first." >&2
fi

if [[ -n "${MICS_MACOS_SIGN_IDENTITY:-}" ]]; then
  echo "==> codesign (hardened runtime): $MICS_MACOS_SIGN_IDENTITY"
  # Sign nested code first, then the bundle. --options runtime is required
  # for notarization; entitlements file is added when the app needs one.
  if [[ -f "$APP/Contents/MacOS/mics-engine" ]]; then
    codesign --force --options runtime --timestamp \
      --sign "$MICS_MACOS_SIGN_IDENTITY" "$APP/Contents/MacOS/mics-engine"
  fi
  codesign --force --options runtime --timestamp \
    --sign "$MICS_MACOS_SIGN_IDENTITY" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "==> UNSIGNED build (MICS_MACOS_SIGN_IDENTITY not set)."
  echo "    Gatekeeper will block first launch on other Macs; this artifact"
  echo "    is for local testing only. See docs/PLATFORM-PARITY.md."
fi

if [[ $WANT_DMG -eq 1 ]]; then
  DMG="$DIST/MICS-$VERSION-macos-$ARCH.dmg"
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' EXIT
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  echo "==> hdiutil create $DMG"
  hdiutil create -volname "MICS $VERSION" -srcfolder "$STAGE" \
    -ov -format UDZO "$DMG"
  echo "    $DMG"
fi

if [[ $WANT_PKG -eq 1 ]]; then
  PKG="$DIST/MICS-$VERSION-macos-$ARCH.pkg"
  rm -f "$PKG"
  echo "==> pkgbuild $PKG"
  # Unsigned component package. A distributable PKG additionally needs a
  # "Developer ID Installer" identity + productbuild + notarization;
  # documented in docs/PLATFORM-PARITY.md, not guessed here.
  pkgbuild --component "$APP" --install-location /Applications "$PKG"
  echo "    $PKG"
fi

echo "Done. Artifacts in $DIST"
