#!/usr/bin/env bash
# Package MICS for Linux: AppImage (default), DEB and/or RPM.
#
# UNSIGNED by default. DEB/RPM repository signing (GPG) and AppImage
# signing are release-owner steps; see docs/PLATFORM-PARITY.md
# ("Linux signing"). No signing key is read by this script.
#
# Must run on Linux with the Flutter Linux toolchain (clang, cmake, ninja,
# pkg-config, libgtk-3-dev). Optional tools per format:
#   AppImage: appimagetool on PATH (https://github.com/AppImage/appimagetool)
#   DEB:      dpkg-deb (dpkg-dev)
#   RPM:      rpmbuild (rpm-build)
# A missing tool skips that format with a clear message; it never fakes one.
#
# Usage:
#   scripts/package-linux.sh [--appimage] [--deb] [--rpm] [--skip-build]
# Env:
#   MICS_VERSION     override version (default: pubspec.yaml)
#   MICS_ENGINE_BIN  prebuilt mics-engine binary to bundle
#                    (default: engine/target/release/mics-engine)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "error: package-linux.sh must run on Linux (found $(uname -s))." >&2
  exit 1
fi

WANT_APPIMAGE=0
WANT_DEB=0
WANT_RPM=0
SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --appimage) WANT_APPIMAGE=1 ;;
    --deb) WANT_DEB=1 ;;
    --rpm) WANT_RPM=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
  esac
done
if [[ $WANT_APPIMAGE -eq 0 && $WANT_DEB -eq 0 && $WANT_RPM -eq 0 ]]; then
  WANT_APPIMAGE=1
fi

VERSION="${MICS_VERSION:-$(sed -n 's/^version:[[:space:]]*\([0-9][0-9.]*\).*/\1/p' pubspec.yaml | head -n1)}"
if [[ -z "$VERSION" ]]; then
  echo "error: could not read version from pubspec.yaml; set MICS_VERSION." >&2
  exit 1
fi
ARCH="$(uname -m)" # x86_64 or aarch64
case "$ARCH" in
  x86_64) DEB_ARCH=amd64 ;;
  aarch64) DEB_ARCH=arm64 ;;
  *) DEB_ARCH="$ARCH" ;;
esac
DIST="$ROOT/dist/linux"
mkdir -p "$DIST"

if [[ $SKIP_BUILD -eq 0 ]]; then
  echo "==> flutter build linux --release"
  flutter build linux --release
  echo "==> cargo build --release (engine)"
  (cd engine && cargo build --release)
fi

BUNDLE="$ROOT/build/linux/$ARCH/release/bundle"
if [[ ! -d "$BUNDLE" ]]; then
  # Flutter names the dir by target arch; fall back to any release bundle.
  BUNDLE="$(find build/linux -maxdepth 4 -type d -name bundle | head -n1)"
  BUNDLE="${BUNDLE:+$ROOT/$BUNDLE}"
fi
if [[ -z "${BUNDLE:-}" || ! -d "$BUNDLE" ]]; then
  echo "error: no Linux bundle under build/linux/*/release/bundle." >&2
  echo "       Run without --skip-build, or check that linux/ exists" >&2
  echo "       (flutter create --platforms=linux .)." >&2
  exit 1
fi
# The UI executable is the bundle's namesake binary (mics_app by default).
UI_BIN="$(find "$BUNDLE" -maxdepth 1 -type f -perm -u+x | head -n1)"
if [[ -z "$UI_BIN" ]]; then
  echo "error: no executable found in $BUNDLE" >&2
  exit 1
fi
UI_NAME="$(basename "$UI_BIN")"
echo "==> bundle: $BUNDLE (UI: $UI_NAME)"

# Stage a payload tree shared by all three formats:
#   usr/lib/mics/…        UI bundle + engine
#   usr/bin/mics          launcher symlink target name
#   usr/share/applications/mics.desktop
#   usr/share/icons/hicolor/256x256/apps/mics.png (if an icon exists)
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
PAYLOAD="$STAGE/payload"
mkdir -p "$PAYLOAD/usr/lib/mics" "$PAYLOAD/usr/bin" \
         "$PAYLOAD/usr/share/applications" \
         "$PAYLOAD/usr/share/icons/hicolor/256x256/apps"
cp -R "$BUNDLE"/. "$PAYLOAD/usr/lib/mics/"

ENGINE_BIN="${MICS_ENGINE_BIN:-$ROOT/engine/target/release/mics-engine}"
if [[ -f "$ENGINE_BIN" ]]; then
  cp "$ENGINE_BIN" "$PAYLOAD/usr/lib/mics/mics-engine"
  chmod +x "$PAYLOAD/usr/lib/mics/mics-engine"
  echo "==> bundled engine: $ENGINE_BIN"
else
  echo "warning: engine binary not found at $ENGINE_BIN; packaging UI only." >&2
  echo "         Set MICS_ENGINE_BIN or build the engine first." >&2
fi
# NOTE: bundling the engine does not make it reachable: engine IPC is a
# Windows named pipe today. See docs/PLATFORM-PARITY.md blockers.

cat > "$PAYLOAD/usr/bin/mics" <<EOF
#!/bin/sh
exec /usr/lib/mics/$UI_NAME "\$@"
EOF
chmod +x "$PAYLOAD/usr/bin/mics"

ICON_SRC=""
for candidate in assets/icons/mics.png assets/icons/icon.png linux/mics.png; do
  if [[ -f "$ROOT/$candidate" ]]; then ICON_SRC="$ROOT/$candidate"; break; fi
done
if [[ -n "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$PAYLOAD/usr/share/icons/hicolor/256x256/apps/mics.png"
else
  echo "warning: no PNG icon found (assets/icons/mics.png); desktop entry" >&2
  echo "         will reference a missing icon. The .ico is Windows-only." >&2
fi

# mktemp -d is 0700; package payloads must be world-readable/executable.
chmod -R u+rwX,go+rX "$PAYLOAD"

cat > "$PAYLOAD/usr/share/applications/mics.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=MICS
Comment=Machine Intel Cyber Security
Exec=mics
Icon=mics
Terminal=false
Categories=Security;System;
EOF

if [[ $WANT_APPIMAGE -eq 1 ]]; then
  if command -v appimagetool >/dev/null 2>&1; then
    APPDIR="$STAGE/MICS.AppDir"
    mkdir -p "$APPDIR"
    cp -R "$PAYLOAD"/. "$APPDIR/"
    # AppImage layout: AppRun + desktop file + icon at the AppDir root.
    cat > "$APPDIR/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
exec "\$HERE/usr/lib/mics/$UI_NAME" "\$@"
EOF
    chmod +x "$APPDIR/AppRun"
    cp "$PAYLOAD/usr/share/applications/mics.desktop" "$APPDIR/mics.desktop"
    # AppImage Exec must name a binary inside the image, not PATH.
    sed -i "s/^Exec=.*/Exec=$UI_NAME/" "$APPDIR/mics.desktop"
    if [[ -f "$PAYLOAD/usr/share/icons/hicolor/256x256/apps/mics.png" ]]; then
      cp "$PAYLOAD/usr/share/icons/hicolor/256x256/apps/mics.png" "$APPDIR/mics.png"
    fi
    OUT="$DIST/MICS-$VERSION-linux-$ARCH.AppImage"
    echo "==> appimagetool $OUT"
    ARCH="$ARCH" appimagetool "$APPDIR" "$OUT"
    echo "    $OUT"
  else
    echo "skip: AppImage needs appimagetool on PATH (not found)." >&2
    echo "      https://github.com/AppImage/appimagetool/releases" >&2
  fi
fi

if [[ $WANT_DEB -eq 1 ]]; then
  if command -v dpkg-deb >/dev/null 2>&1; then
    DEB_ROOT="$STAGE/deb"
    mkdir -p "$DEB_ROOT/DEBIAN"
    cp -R "$PAYLOAD"/. "$DEB_ROOT/"
    cat > "$DEB_ROOT/DEBIAN/control" <<EOF
Package: mics
Version: $VERSION
Section: admin
Priority: optional
Architecture: $DEB_ARCH
Maintainer: KullWorks
Depends: libgtk-3-0, libblkid1, liblzma5
Description: MICS — Machine Intel Cyber Security
 Posture, triage and response desktop app. Linux build: audit and
 detection collectors; firewall enforcement needs a privileged helper
 that does not exist yet (see docs/PLATFORM-PARITY.md).
EOF
    find "$DEB_ROOT" -type d -exec chmod 755 {} +
    find "$DEB_ROOT" -type f -exec chmod a+r {} +
    chmod 755 "$DEB_ROOT/usr/bin/mics" "$DEB_ROOT/usr/lib/mics/$UI_NAME" 2>/dev/null || true
    OUT="$DIST/mics_${VERSION}_${DEB_ARCH}.deb"
    echo "==> dpkg-deb $OUT"
    dpkg-deb --build --root-owner-group "$DEB_ROOT" "$OUT"
    echo "    $OUT"
  else
    echo "skip: DEB needs dpkg-deb (dpkg-dev), not found." >&2
  fi
fi

if [[ $WANT_RPM -eq 1 ]]; then
  if command -v rpmbuild >/dev/null 2>&1; then
    RPM_TOP="$STAGE/rpmbuild"
    mkdir -p "$RPM_TOP"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
    ICON_LINE=""
    if [[ -f "$PAYLOAD/usr/share/icons/hicolor/256x256/apps/mics.png" ]]; then
      ICON_LINE="/usr/share/icons/hicolor/256x256/apps/mics.png"
    fi
    cat > "$RPM_TOP/SPECS/mics.spec" <<EOF
Name: mics
Version: $VERSION
Release: 1
Summary: MICS — Machine Intel Cyber Security
License: GPL-3.0-or-later
BuildArch: $ARCH
Requires: gtk3

%description
Posture, triage and response desktop app. Linux build: audit and
detection collectors; firewall enforcement needs a privileged helper
that does not exist yet (see docs/PLATFORM-PARITY.md).

%install
mkdir -p %{buildroot}
cp -R $PAYLOAD/. %{buildroot}/

%files
/usr/bin/mics
/usr/lib/mics/
/usr/share/applications/mics.desktop
$ICON_LINE
EOF
    echo "==> rpmbuild (mics-$VERSION-1.$ARCH.rpm)"
    rpmbuild --define "_topdir $RPM_TOP" -bb "$RPM_TOP/SPECS/mics.spec"
    cp "$RPM_TOP/RPMS/$ARCH"/mics-*.rpm "$DIST/"
    ls "$DIST"/mics-*.rpm
  else
    echo "skip: RPM needs rpmbuild (rpm-build), not found." >&2
  fi
fi

echo "Done. Artifacts in $DIST (unsigned; see docs/PLATFORM-PARITY.md)"
