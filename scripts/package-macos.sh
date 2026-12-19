#!/usr/bin/env bash
# Package MICS for macOS: .app bundle -> DMG (default) and/or PKG.
#
# UNSIGNED by default. Signing + notarization need a paid Apple Developer
# account and are release-owner steps; see docs/PLATFORM-PARITY.md
# ("macOS signing and notarization") for the exact commands. If
# MICS_MACOS_SIGN_IDENTITY is set, the .app (engine first, then bundle)
# is codesigned with the hardened runtime before packaging; if
# MICS_MACOS_INSTALLER_IDENTITY is set, the PKG is signed with it via
# productbuild. Notarization stays a separate manual step because it
# needs Apple credentials this script must never see.
#
# Architectures: --arch arm64 | x64 | universal (default: host arch).
# `flutter build macos` normally produces a universal .app; this script
# verifies that with lipo instead of assuming it, thins the copy it
# packages for a single-arch artifact, and refuses a universal artifact
# when the UI binary is thin (a fat binary cannot be invented). The
# engine is built per target (aarch64-apple-darwin / x86_64-apple-darwin)
# and lipo'd for universal. The build product itself is never mutated:
# packaging works on a copy.
#
# The engine binary is bundled into Contents/MacOS/ and is REQUIRED by
# default; --ui-only makes a deliberate UI preview whose artifact names
# say so. Bundling is not reachability: IPC + the privileged helper are
# the parallel platform work in docs/PLATFORM-PARITY.md.
#
# Privileged-helper hooks: packaging/macos/ (owned by the platform
# work; packaging/macos/README.md is its contract) is installed as:
#   com.kullworks.mics.helper.plist -> Contents/Library/LaunchDaemons/
#       inside the .app (SMAppService; registration + user approval
#       are the app's runtime job, and it needs a Developer ID build).
#   com.kullworks.mics.engine.plist -> PKG: /Library/LaunchAgents/;
#       DMG: copied beside the .app for ~/Library/LaunchAgents/.
#   pf.conf.snippet -> PKG postinstall appends it to /etc/pf.conf
#       (backup first, idempotent) and reloads pf.conf. It does NOT
#       run pfctl -e: enabling pf is the user's explicit decision.
# Absent files are skipped with a note; this script never fabricates a
# daemon plist, because its program/user contract belongs to the helper.
#
# Must run on macOS (Xcode + Flutter macOS toolchain). It refuses
# elsewhere instead of producing a broken artifact on Linux/Windows.
#
# Usage:
#   scripts/package-macos.sh [--dmg] [--pkg] [--arch arm64|x64|universal]
#                            [--skip-build] [--ui-only]
# Env:
#   MICS_VERSION                  override version (default: pubspec.yaml)
#   MICS_MACOS_SIGN_IDENTITY      "Developer ID Application: Name (TEAMID)"
#   MICS_MACOS_INSTALLER_IDENTITY "Developer ID Installer: Name (TEAMID)"
#   MICS_ENGINE_BIN               prebuilt engine (single-arch only;
#                                 universal always builds both targets)
#   MICS_DIST_DIR                 output dir (default: dist/macos)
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
UI_ONLY=0
ARCH=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dmg) WANT_DMG=1 ;;
    --pkg) WANT_PKG=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    --ui-only) UI_ONLY=1 ;;
    --arch)
      shift
      ARCH="${1:-}"
      case "$ARCH" in
        arm64|x64|universal) ;;
        *) echo "error: --arch must be arm64, x64 or universal." >&2; exit 2 ;;
      esac
      ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
if [[ $WANT_DMG -eq 0 && $WANT_PKG -eq 0 ]]; then WANT_DMG=1; fi
if [[ -z "$ARCH" ]]; then
  case "$(uname -m)" in
    arm64) ARCH=arm64 ;;
    x86_64) ARCH=x64 ;;
    *) echo "error: unsupported host arch: $(uname -m)" >&2; exit 1 ;;
  esac
fi

VERSION="${MICS_VERSION:-$(sed -n 's/^version:[[:space:]]*\([0-9][0-9.]*\).*/\1/p' pubspec.yaml | head -n1)}"
if [[ -z "$VERSION" ]]; then
  echo "error: could not read version from pubspec.yaml; set MICS_VERSION." >&2
  exit 1
fi
DIST="${MICS_DIST_DIR:-$ROOT/dist/macos}"
mkdir -p "$DIST"
DIST="$(cd "$DIST" && pwd)"

if [[ $SKIP_BUILD -eq 0 ]]; then
  echo "==> flutter build macos --release"
  flutter build macos --release --build-name="$VERSION"
fi

APP_SRC="$(find build/macos/Build/Products/Release -maxdepth 1 -name '*.app' | head -n1)"
if [[ -z "$APP_SRC" || ! -d "$APP_SRC" ]]; then
  echo "error: no .app under build/macos/Build/Products/Release." >&2
  echo "       Run without --skip-build, or check that macos/ exists" >&2
  echo "       (flutter create --platforms=macos .)." >&2
  exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$(basename "$APP_SRC")"
cp -R "$APP_SRC" "$APP"
echo "==> app bundle: $APP_SRC (packaging a copy, arch: $ARCH)"

# --- Engine: build (or take) the slice(s) this artifact needs. -------
ENGINE_OUT="$STAGE/mics-engine"
if [[ $UI_ONLY -eq 0 ]]; then
  if [[ "$ARCH" == "universal" ]]; then
    if [[ -n "${MICS_ENGINE_BIN:-}" ]]; then
      echo "error: MICS_ENGINE_BIN is a single-arch binary; a universal" >&2
      echo "       artifact needs both slices. Use MICS_ENGINE_BIN_ARM64" >&2
      echo "       + MICS_ENGINE_BIN_X64, or unset it to build both." >&2
      exit 1
    fi
    ARM_BIN="${MICS_ENGINE_BIN_ARM64:-engine/target/aarch64-apple-darwin/release/mics-engine}"
    X64_BIN="${MICS_ENGINE_BIN_X64:-engine/target/x86_64-apple-darwin/release/mics-engine}"
    if [[ ! -f "$ARM_BIN" || ! -f "$X64_BIN" ]]; then
      for target in aarch64-apple-darwin x86_64-apple-darwin; do
        echo "==> cargo build --release --target $target (engine)"
        rustup target add "$target" >/dev/null
        (cd engine && cargo build --release --target "$target")
      done
      ARM_BIN="engine/target/aarch64-apple-darwin/release/mics-engine"
      X64_BIN="engine/target/x86_64-apple-darwin/release/mics-engine"
    fi
    lipo -create "$ARM_BIN" "$X64_BIN" -output "$ENGINE_OUT"
  elif [[ -n "${MICS_ENGINE_BIN:-}" ]]; then
    cp "$MICS_ENGINE_BIN" "$ENGINE_OUT"
  elif [[ $SKIP_BUILD -eq 0 ]]; then
    case "$ARCH" in
      arm64) target=aarch64-apple-darwin ;;
      x64)   target=x86_64-apple-darwin ;;
    esac
    echo "==> cargo build --release --target $target (engine)"
    rustup target add "$target" >/dev/null
    (cd engine && cargo build --release --target "$target")
    cp "engine/target/$target/release/mics-engine" "$ENGINE_OUT"
  else
    cp "$ROOT/engine/target/release/mics-engine" "$ENGINE_OUT" 2>/dev/null || true
  fi
  if [[ ! -f "$ENGINE_OUT" ]]; then
    echo "error: engine binary not found (looked for a $ARCH build)." >&2
    echo "       Build it, set MICS_ENGINE_BIN, or pass --ui-only." >&2
    exit 1
  fi
  chmod +x "$ENGINE_OUT"
  echo "==> engine slices: $(lipo -archs "$ENGINE_OUT")"
else
  echo "warning: --ui-only: packaging the UI without the engine." >&2
fi

# --- Thin or verify the UI binary for the requested arch. ------------
UI_EXE_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' \
  "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ -z "$UI_EXE_NAME" ]]; then
  UI_EXE_NAME="$(find "$APP/Contents/MacOS" -maxdepth 1 -type f | head -n1 | xargs basename)"
fi
UI_EXE="$APP/Contents/MacOS/$UI_EXE_NAME"
UI_ARCHS="$(lipo -archs "$UI_EXE")"
echo "==> UI slices: $UI_ARCHS"
case "$ARCH" in
  arm64) WANT_SLICE=arm64 ;;
  x64)   WANT_SLICE=x86_64 ;;
  universal) WANT_SLICE="" ;;
esac
if [[ "$ARCH" == "universal" ]]; then
  case " $UI_ARCHS " in
    *" arm64 "*" x86_64 "*|*" x86_64 "*" arm64 "*) ;;
    *)
      echo "error: --arch universal but the UI binary is thin ($UI_ARCHS)." >&2
      echo "       Rebuild with flutter build macos (universal by default)" >&2
      echo "       or check ARCHS in macos/Runner.xcodeproj." >&2
      exit 1
      ;;
  esac
else
  case " $UI_ARCHS " in
    *" $WANT_SLICE "*) ;;
    *)
      echo "error: UI binary has no $WANT_SLICE slice (has: $UI_ARCHS)." >&2
      exit 1
      ;;
  esac
  if [[ "$UI_ARCHS" != "$WANT_SLICE" ]]; then
    # Thin every Mach-O in the bundle copy, not just the main binary:
    # a fat framework inside a thin app is dead weight and confuses
    # codesign verification.
    echo "==> thinning bundle to $WANT_SLICE"
    find "$APP/Contents" -type f | while read -r f; do
      if file "$f" | grep -q 'Mach-O universal'; then
        lipo "$f" -thin "$WANT_SLICE" -output "$f.thin" && mv "$f.thin" "$f"
      fi
    done
  fi
fi

# --- Icon: the committed .icns wins over the scaffold default. -------
if [[ -f "$ROOT/assets/icons/mics.icns" ]]; then
  mkdir -p "$APP/Contents/Resources"
  cp "$ROOT/assets/icons/mics.icns" "$APP/Contents/Resources/mics.icns"
  /usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile mics' \
    "$APP/Contents/Info.plist" 2>/dev/null || \
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string mics' \
    "$APP/Contents/Info.plist"
  echo "==> icon: assets/icons/mics.icns"
else
  echo "warning: assets/icons/mics.icns missing; scaffold icon ships." >&2
fi

# --- Helper/engine plists (packaging/macos/README.md contract). ------
HELPER_PLIST="$ROOT/packaging/macos/com.kullworks.mics.helper.plist"
ENGINE_PLIST="$ROOT/packaging/macos/com.kullworks.mics.engine.plist"
PF_SNIPPET="$ROOT/packaging/macos/pf.conf.snippet"
HAS_AGENT=0
HAS_PF=0
if [[ -f "$HELPER_PLIST" ]]; then
  mkdir -p "$APP/Contents/Library/LaunchDaemons"
  cp "$HELPER_PLIST" "$APP/Contents/Library/LaunchDaemons/"
  echo "==> SMAppService helper plist: Contents/Library/LaunchDaemons/"
else
  echo "note: no packaging/macos/com.kullworks.mics.helper.plist yet."
fi
# Any extra SMAppService plists the platform work drops in, same home.
if [[ -d "$ROOT/packaging/macos/LaunchDaemons" ]]; then
  mkdir -p "$APP/Contents/Library/LaunchDaemons"
  cp "$ROOT/packaging/macos/LaunchDaemons"/*.plist \
     "$APP/Contents/Library/LaunchDaemons/"
  echo "==> extra SMAppService plists: packaging/macos/LaunchDaemons/"
fi
[[ -f "$ENGINE_PLIST" ]] && HAS_AGENT=1
[[ -f "$PF_SNIPPET" ]] && HAS_PF=1
if [[ $HAS_AGENT -eq 0 ]]; then
  echo "note: no packaging/macos/com.kullworks.mics.engine.plist yet;"
  echo "      no engine LaunchAgent is installed by the PKG."
fi

if [[ $UI_ONLY -eq 0 ]]; then
  cp "$ENGINE_OUT" "$APP/Contents/MacOS/mics-engine"
  chmod +x "$APP/Contents/MacOS/mics-engine"
  echo "==> bundled engine: Contents/MacOS/mics-engine"
fi

if [[ -n "${MICS_MACOS_SIGN_IDENTITY:-}" ]]; then
  echo "==> codesign (hardened runtime): $MICS_MACOS_SIGN_IDENTITY"
  # Sign nested code first, then the bundle. --options runtime is
  # required for notarization; entitlements are added when the app
  # needs them. Frameworks arrive signed by Xcode and are not re-signed
  # here (that would strip their original signature for no gain).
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

BASE="MICS-$VERSION-macos-$ARCH"
[[ $UI_ONLY -eq 1 ]] && BASE="$BASE-ui-only"
PRODUCED=""

if [[ $WANT_DMG -eq 1 ]]; then
  DMG="$DIST/$BASE.dmg"
  DMG_ROOT="$STAGE/dmgroot"
  mkdir -p "$DMG_ROOT"
  cp -R "$APP" "$DMG_ROOT/"
  ln -s /Applications "$DMG_ROOT/Applications"
  # Beside the .app for manual install (the PKG does this properly):
  # the engine LaunchAgent and the pf anchor snippet. The helper
  # daemon plist is already inside the .app for SMAppService.
  [[ $HAS_AGENT -eq 1 ]] && cp "$ENGINE_PLIST" "$DMG_ROOT/"
  [[ $HAS_PF -eq 1 ]] && cp "$PF_SNIPPET" "$DMG_ROOT/"
  true
  rm -f "$DMG"
  echo "==> hdiutil create $DMG"
  hdiutil create -volname "MICS $VERSION" -srcfolder "$DMG_ROOT" \
    -ov -format UDZO "$DMG"
  PRODUCED="$PRODUCED $DMG"
fi

if [[ $WANT_PKG -eq 1 ]]; then
  PKG="$DIST/$BASE.pkg"
  rm -f "$PKG"
  if [[ $HAS_AGENT -eq 1 || $HAS_PF -eq 1 ]]; then
    # Component package over a root staging tree: the .app in
    # /Applications, the engine agent in /Library/LaunchAgents, and a
    # postinstall that references the pf anchor (backup + idempotent
    # append + reload; never pfctl -e). The helper daemon is NOT
    # installed here: it registers via SMAppService from inside the
    # signed app, with user approval. productbuild wraps (and signs,
    # when an installer identity is configured).
    PKG_ROOT="$STAGE/pkgroot"
    SCRIPTS="$STAGE/pkgscripts"
    mkdir -p "$PKG_ROOT/Applications" "$SCRIPTS"
    cp -R "$APP" "$PKG_ROOT/Applications/"
    if [[ $HAS_AGENT -eq 1 ]]; then
      mkdir -p "$PKG_ROOT/Library/LaunchAgents"
      cp "$ENGINE_PLIST" "$PKG_ROOT/Library/LaunchAgents/"
    fi
    if [[ $HAS_PF -eq 1 ]]; then
      mkdir -p "$PKG_ROOT/Library/Application Support/MICS"
      cp "$PF_SNIPPET" "$PKG_ROOT/Library/Application Support/MICS/pf.conf.snippet"
    fi
    cat > "$SCRIPTS/postinstall" <<'EOF'
#!/bin/sh
# Reference the MICS pf anchor so pf evaluates it. Failure here must
# not fail the install: the helper refuses to load rules into an
# unreferenced anchor and says so, which is the honest state.
SNIPPET="/Library/Application Support/MICS/pf.conf.snippet"
if [ -f "$SNIPPET" ] && ! grep -q "com.kullworks.mics" /etc/pf.conf 2>/dev/null; then
  cp /etc/pf.conf /etc/pf.conf.mics-bak 2>/dev/null || true
  cat "$SNIPPET" >> /etc/pf.conf 2>/dev/null || true
  pfctl -f /etc/pf.conf 2>/dev/null || true
fi
# NOTE: pf itself is not enabled here (no pfctl -e). That is the
# user's explicit decision; see packaging/macos/README.md.
exit 0
EOF
    chmod +x "$SCRIPTS/postinstall"
    COMPONENT="$STAGE/mics-component.pkg"
    pkgbuild --root "$PKG_ROOT" --scripts "$SCRIPTS" \
      --identifier com.kullworks.mics --version "$VERSION" "$COMPONENT"
    if [[ -n "${MICS_MACOS_INSTALLER_IDENTITY:-}" ]]; then
      productbuild --package "$COMPONENT" \
        --sign "$MICS_MACOS_INSTALLER_IDENTITY" "$PKG"
    else
      productbuild --package "$COMPONENT" "$PKG"
    fi
  else
    echo "==> pkgbuild $PKG"
    # Unsigned component package. A distributable PKG additionally
    # needs a "Developer ID Installer" identity + notarization;
    # documented in docs/PLATFORM-PARITY.md, not guessed here. When
    # the identity IS configured, productbuild signs the wrapper.
    COMPONENT="$STAGE/mics-component.pkg"
    pkgbuild --component "$APP" --install-location /Applications \
      --identifier com.kullworks.mics --version "$VERSION" "$COMPONENT"
    if [[ -n "${MICS_MACOS_INSTALLER_IDENTITY:-}" ]]; then
      productbuild --package "$COMPONENT" \
        --sign "$MICS_MACOS_INSTALLER_IDENTITY" "$PKG"
    else
      productbuild --package "$COMPONENT" "$PKG"
    fi
  fi
  PRODUCED="$PRODUCED $PKG"
fi

SUMS="$DIST/SHA256SUMS-macos-$ARCH.txt"
: > "$SUMS"
for f in $PRODUCED; do
  (cd "$DIST" && shasum -a 256 "$(basename "$f")") >> "$SUMS"
done
echo "==> checksums: $SUMS"
cat "$SUMS"
echo "Done. Artifacts in $DIST"
