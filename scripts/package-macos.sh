#!/usr/bin/env bash
# Package MICS for macOS: .app bundle -> DMG (default) and/or PKG.
#
# UNSIGNED (ad-hoc) by default: the bundle is ad-hoc re-signed
# inside-out so its signature is at least valid — thinning, the
# bundled engine and the icon edit invalidate Xcode's signature, and
# Apple Silicon refuses to launch arm64 code with a broken one.
# Ad-hoc is still not a Developer ID: Gatekeeper asks the user to allow
# first launch on other Macs (the DMG carries Arabic + English
# FIRST-OPEN guides for the official Open Anyway path) and
# SMAppService may not register the helper, so the app falls back to a
# bundled classic-LaunchDaemon installer behind one administrator
# prompt. Nothing here removes quarantine or weakens Gatekeeper.
# Signing + notarization need a paid Apple Developer account and are
# release-owner steps; see docs/PLATFORM-PARITY.md ("macOS signing
# and notarization"). If MICS_MACOS_SIGN_IDENTITY is set, every
# nested Mach-O/framework is codesigned inside-out with the hardened
# runtime + Release.entitlements before packaging, and the DMG is
# signed too; if MICS_MACOS_INSTALLER_IDENTITY is set, the PKG is
# signed with it via productbuild. Notarization stays a separate
# manual step because it needs Apple credentials this script must
# never see.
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

APP_SRC="build/macos/Build/Products/Release/MICS.app"
if [[ ! -d "$APP_SRC" ]]; then
  # Fall back to the only .app present; more than one is ambiguous
  # (a stale scaffold-named bundle must not ship by accident).
  APP_COUNT="$(find build/macos/Build/Products/Release -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')"
  if [[ "$APP_COUNT" == "1" ]]; then
    APP_SRC="$(find build/macos/Build/Products/Release -maxdepth 1 -name '*.app')"
  else
    APP_SRC=""
  fi
fi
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
    if [[ ! -f "$MICS_ENGINE_BIN" ]]; then
      echo "error: MICS_ENGINE_BIN=$MICS_ENGINE_BIN does not exist." >&2
      exit 1
    fi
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
  ENGINE_ARCHS="$(lipo -archs "$ENGINE_OUT")"
  echo "==> engine slices: $ENGINE_ARCHS"
  # The artifact name must not lie: a stale or wrong-target engine
  # (e.g. engine/target/release from the other arch) fails here.
  case "$ARCH" in
    arm64)     [[ "$ENGINE_ARCHS" == "arm64" ]] || { echo "error: --arch arm64 but engine slices are: $ENGINE_ARCHS" >&2; exit 1; } ;;
    x64)       [[ "$ENGINE_ARCHS" == "x86_64" ]] || { echo "error: --arch x64 but engine slices are: $ENGINE_ARCHS" >&2; exit 1; } ;;
    universal) for slice in arm64 x86_64; do case " $ENGINE_ARCHS " in *" $slice "*) ;; *) echo "error: --arch universal but engine slices are: $ENGINE_ARCHS" >&2; exit 1 ;; esac; done ;;
  esac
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
    *" arm64 "*) case " $UI_ARCHS " in *" x86_64 "*) ;; *) echo "error: --arch universal but the UI binary is thin ($UI_ARCHS)." >&2; exit 1 ;; esac ;;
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
    while IFS= read -r -d '' f; do
      if grep -q 'Mach-O universal' <<<"$(file "$f")"; then
        mode="$(stat -f '%Lp' "$f")"
        lipo "$f" -thin "$WANT_SLICE" -output "$f.thin"
        chmod "$mode" "$f.thin"
        mv "$f.thin" "$f"
      fi
    done < <(find "$APP/Contents" -type f -print0)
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
if compgen -G "$ROOT/packaging/macos/LaunchDaemons/*.plist" >/dev/null; then
  mkdir -p "$APP/Contents/Library/LaunchDaemons"
  cp "$ROOT/packaging/macos/LaunchDaemons"/*.plist \
     "$APP/Contents/Library/LaunchDaemons/"
  echo "==> extra SMAppService plists: packaging/macos/LaunchDaemons/"
fi
if [[ -f "$ENGINE_PLIST" ]]; then HAS_AGENT=1; fi
if [[ -f "$PF_SNIPPET" ]]; then HAS_PF=1; fi
UNINSTALL="$ROOT/packaging/macos/uninstall-macos.sh"
FALLBACK_INSTALLER="$ROOT/packaging/macos/install-helper-fallback.sh"
FIRST_OPEN_EN="$ROOT/packaging/macos/FIRST-OPEN-EN.txt"
FIRST_OPEN_AR="$ROOT/packaging/macos/FIRST-OPEN-AR.txt"
for required in "$FALLBACK_INSTALLER" "$FIRST_OPEN_EN" "$FIRST_OPEN_AR"; do
  if [[ ! -f "$required" ]]; then
    echo "error: required macOS install file missing: $required" >&2
    exit 1
  fi
done
mkdir -p "$APP/Contents/Resources"
cp "$FALLBACK_INSTALLER" "$APP/Contents/Resources/install-helper-fallback.sh"
chmod 755 "$APP/Contents/Resources/install-helper-fallback.sh"
cp "$FIRST_OPEN_EN" "$FIRST_OPEN_AR" "$APP/Contents/Resources/"
echo "==> first-open guides + helper fallback installer: Contents/Resources/"
if [[ $HAS_AGENT -eq 0 ]]; then
  echo "note: no packaging/macos/com.kullworks.mics.engine.plist yet;"
  echo "      no engine LaunchAgent is installed by the PKG."
fi

if [[ $UI_ONLY -eq 0 ]]; then
  cp "$ENGINE_OUT" "$APP/Contents/MacOS/mics-engine"
  chmod +x "$APP/Contents/MacOS/mics-engine"
  echo "==> bundled engine: Contents/MacOS/mics-engine"
fi

# --- Sign inside-out --------------------------------------------------
# Thinning, the bundled engine, the helper plist and the icon edit
# all invalidate Xcode's signature. Signing only the outer bundle
# leaves nested frameworks with broken signatures (codesign --verify
# --deep and notarization both refuse that), so every nested Mach-O
# is signed first, deepest path first, then the engine, then the app
# with its entitlements. Without a Developer ID identity this is
# ad-hoc ("-"): valid signature, no hardened runtime (library
# validation would reject ad-hoc frameworks), Gatekeeper still
# blocks first launch elsewhere.
SIGN_IDENTITY="${MICS_MACOS_SIGN_IDENTITY:--}"
ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"
sign_one() {
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$1"
  else
    codesign --force --options runtime --timestamp \
      --sign "$SIGN_IDENTITY" "$1"
  fi
}
echo "==> codesign inside-out (identity: $SIGN_IDENTITY)"
while IFS= read -r -d '' f; do
  # Skip the main executable and the engine; they are signed last /
  # explicitly below. Framework bundle dirs are signed as bundles.
  [[ "$f" == "$UI_EXE" ]] && continue
  [[ "$f" == "$APP/Contents/MacOS/mics-engine" ]] && continue
  if grep -q 'Mach-O' <<<"$(file "$f")"; then
    sign_one "$f"
  fi
done < <(find "$APP/Contents" -depth -type f -print0)
# Framework/app-extension bundles after their contents.
while IFS= read -r -d '' bundle; do
  sign_one "$bundle"
done < <(find "$APP/Contents" -depth \( -name '*.framework' -o -name '*.appex' \) -type d -print0)
if [[ -f "$APP/Contents/MacOS/mics-engine" ]]; then
  sign_one "$APP/Contents/MacOS/mics-engine"
fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP"
  echo "==> AD-HOC signed (no Developer ID). Gatekeeper will block"
  echo "    first launch on other Macs and the SMAppService helper"
  echo "    will not register; this artifact is for local testing."
  echo "    See docs/PLATFORM-PARITY.md."
else
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
echo "==> app slices: $(lipo -archs "$UI_EXE")"

BASE="MICS-$VERSION-macos-$ARCH"
if [[ $UI_ONLY -eq 1 ]]; then BASE="$BASE-ui-only"; fi
PRODUCED=()

if [[ $WANT_DMG -eq 1 ]]; then
  DMG="$DIST/$BASE.dmg"
  DMG_ROOT="$STAGE/dmgroot"
  mkdir -p "$DMG_ROOT"
  cp -R "$APP" "$DMG_ROOT/"
  ln -s /Applications "$DMG_ROOT/Applications"
  # Beside the .app for manual install (the PKG does this properly):
  # the engine LaunchAgent and the pf anchor snippet. The helper
  # daemon plist is already inside the .app for SMAppService.
  if [[ $HAS_AGENT -eq 1 ]]; then cp "$ENGINE_PLIST" "$DMG_ROOT/"; fi
  if [[ $HAS_PF -eq 1 ]]; then cp "$PF_SNIPPET" "$DMG_ROOT/"; fi
  if [[ -f "$UNINSTALL" ]]; then cp "$UNINSTALL" "$DMG_ROOT/"; fi
  cp "$FIRST_OPEN_AR" "$DMG_ROOT/ابدأ هنا - أول فتح.txt"
  cp "$FIRST_OPEN_EN" "$DMG_ROOT/Start here - first open.txt"
  rm -f "$DMG"
  echo "==> hdiutil create $DMG"
  hdiutil create -volname "MICS $VERSION" -srcfolder "$DMG_ROOT" \
    -ov -format UDZO "$DMG"
  if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  fi
  PRODUCED+=("$DMG")
fi

if [[ $WANT_PKG -eq 1 ]]; then
  PKG="$DIST/$BASE.pkg"
  rm -f "$PKG"
  # Component package over a root staging tree: the .app in
  # /Applications, the engine agent in /Library/LaunchAgents (all
  # users, bootstrapped for the console user by postinstall), and
  # /Library/Application Support/MICS/ carrying the pf snippet + the
  # uninstaller. The helper daemon is NOT installed here: it
  # registers via SMAppService from inside the signed app, with user
  # approval (postinstall only kickstarts an already-registered one
  # so an upgrade picks up the new binary). productbuild wraps (and
  # signs, when an installer identity is configured).
  PKG_ROOT="$STAGE/pkgroot"
  SCRIPTS="$STAGE/pkgscripts"
  mkdir -p "$PKG_ROOT/Applications" "$SCRIPTS" \
    "$PKG_ROOT/Library/Application Support/MICS"
  cp -R "$APP" "$PKG_ROOT/Applications/"
  if [[ $HAS_AGENT -eq 1 ]]; then
    mkdir -p "$PKG_ROOT/Library/LaunchAgents"
    cp "$ENGINE_PLIST" "$PKG_ROOT/Library/LaunchAgents/"
    chmod 644 "$PKG_ROOT/Library/LaunchAgents/com.kullworks.mics.engine.plist"
  fi
  if [[ $HAS_PF -eq 1 ]]; then
    cp "$PF_SNIPPET" "$PKG_ROOT/Library/Application Support/MICS/pf.conf.snippet"
  fi
  if [[ -f "$UNINSTALL" ]]; then
    cp "$UNINSTALL" "$PKG_ROOT/Library/Application Support/MICS/uninstall-macos.sh"
    chmod 755 "$PKG_ROOT/Library/Application Support/MICS/uninstall-macos.sh"
  fi
  cp "$FIRST_OPEN_EN" "$FIRST_OPEN_AR" "$PKG_ROOT/Library/Application Support/MICS/"
  cat > "$SCRIPTS/postinstall" <<'EOF'
#!/bin/sh
# MICS postinstall. Every step is best-effort and idempotent: a
# failure here must not fail the install, because the helper/UI
# report the resulting state honestly (unreferenced anchor, helper
# not registered, engine not running) instead of hiding it.
SUPPORT="/Library/Application Support/MICS"
mkdir -p "$SUPPORT"

# The pf anchor file must exist before pf.conf references it:
# `load anchor ... from "<file>"` with a missing file makes the
# whole pf.conf load fail, at boot included.
mkdir -p /etc/pf.anchors
if [ ! -f /etc/pf.anchors/com.kullworks.mics ]; then
  printf '# MICS-owned pf anchor — regenerated by the privileged helper.\n' \
    > /etc/pf.anchors/com.kullworks.mics
  chmod 644 /etc/pf.anchors/com.kullworks.mics
fi

# Reference the anchor so pf evaluates it (backup once, append once,
# validate before reload). pf itself is not enabled here (no
# pfctl -e): that is the user's explicit decision, and the helper
# refuses to load rules while pf is disabled rather than pretend.
SNIPPET="$SUPPORT/pf.conf.snippet"
if [ -f "$SNIPPET" ] && ! grep -q '^anchor "com.kullworks.mics"' /etc/pf.conf 2>/dev/null; then
  [ -f /etc/pf.conf.mics-bak ] || cp /etc/pf.conf /etc/pf.conf.mics-bak 2>/dev/null || true
  cat "$SNIPPET" >> /etc/pf.conf 2>/dev/null || true
fi
if pfctl -nf /etc/pf.conf 2>/dev/null; then
  pfctl -f /etc/pf.conf 2>/dev/null || true
fi

# Record which account the helper may take mutations from (the
# console user who installed). The helper checks peer uid against
# this record; see engine/src/platform/unix/helper.rs.
CONSOLE_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
CONSOLE_UID=""
[ -n "$CONSOLE_USER" ] && CONSOLE_UID="$(id -u "$CONSOLE_USER" 2>/dev/null || true)"
if [ -n "$CONSOLE_UID" ] && [ "$CONSOLE_UID" != "0" ]; then
  printf '%s\n' "$CONSOLE_UID" > "$SUPPORT/helper-authorized-uid"
  chmod 644 "$SUPPORT/helper-authorized-uid"
fi

# Start the engine agent now instead of at next login, and restart
# an already-registered helper so an upgrade runs the new binary.
if [ -n "$CONSOLE_UID" ] && [ -f /Library/LaunchAgents/com.kullworks.mics.engine.plist ]; then
  launchctl bootout "gui/$CONSOLE_UID/com.kullworks.mics.engine" 2>/dev/null || true
  launchctl bootstrap "gui/$CONSOLE_UID" \
    /Library/LaunchAgents/com.kullworks.mics.engine.plist 2>/dev/null || true
fi
launchctl kickstart -k system/com.kullworks.mics.helper 2>/dev/null || true
exit 0
EOF
  chmod +x "$SCRIPTS/postinstall"
  COMPONENT="$STAGE/mics-component.pkg"
  # The app bundle must NOT be relocatable: pkgbuild defaults bundles
  # to relocatable, so Installer "updates" any existing copy of the
  # bundle it finds (e.g. a build tree) instead of installing to
  # /Applications — proven by the macOS installer E2E, where the PKG
  # reported success, installed the agent/support files, and left
  # /Applications without MICS.app.
  COMPONENT_PLIST="$STAGE/component.plist"
  pkgbuild --analyze --root "$PKG_ROOT" "$COMPONENT_PLIST"
  idx=0
  while /usr/libexec/PlistBuddy \
      -c "Print :$idx:RootRelativeBundlePath" \
      "$COMPONENT_PLIST" >/dev/null 2>&1; do
    /usr/libexec/PlistBuddy \
      -c "Set :$idx:BundleIsRelocatable false" \
      "$COMPONENT_PLIST" 2>/dev/null || \
    /usr/libexec/PlistBuddy \
      -c "Add :$idx:BundleIsRelocatable bool false" \
      "$COMPONENT_PLIST"
    idx=$((idx + 1))
  done
  pkgbuild --root "$PKG_ROOT" --scripts "$SCRIPTS" \
    --component-plist "$COMPONENT_PLIST" \
    --ownership recommended \
    --identifier com.kullworks.mics --version "$VERSION" "$COMPONENT"
  if [[ -n "${MICS_MACOS_INSTALLER_IDENTITY:-}" ]]; then
    productbuild --package "$COMPONENT" \
      --sign "$MICS_MACOS_INSTALLER_IDENTITY" "$PKG"
  else
    productbuild --package "$COMPONENT" "$PKG"
  fi
  PRODUCED+=("$PKG")
fi

SUMS="$DIST/SHA256SUMS-macos-$ARCH.txt"
: > "$SUMS"
for f in "${PRODUCED[@]}"; do
  (cd "$DIST" && shasum -a 256 "$(basename "$f")") >> "$SUMS"
done
echo "==> checksums: $SUMS"
cat "$SUMS"
echo "Done. Artifacts in $DIST"

