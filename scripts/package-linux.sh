#!/usr/bin/env bash
# Package MICS for Linux: AppImage, DEB, RPM and/or portable tar.gz.
#
# UNSIGNED by default. DEB/RPM repository signing (GPG) and AppImage
# signing are release-owner steps; see docs/PLATFORM-PARITY.md
# ("Linux signing"). No signing key is read by this script.
#
# The engine binary is bundled next to the UI in every format and is
# REQUIRED by default: a package without it would look like MICS and
# protect nothing. Pass --ui-only only for a deliberate UI preview, and
# the artifact names/checksum file then say so. Bundling is not the same
# as reachable, though: engine IPC and the privileged helper are the
# parallel platform work tracked in docs/PLATFORM-PARITY.md.
#
# Privileged-helper hooks: packaging/linux/ (owned by the platform
# work; packaging/linux/README.md is its contract) is installed as:
#   mics-helper.service                 -> /usr/lib/systemd/system/
#   mics-engine.service                 -> /usr/lib/systemd/user/
#   com.kullworks.mics.helper.policy    -> /usr/share/polkit-1/actions/
#   mics.sysusers.conf                  -> /usr/lib/sysusers.d/mics.conf
#   mics.tmpfiles.conf                  -> /usr/lib/tmpfiles.d/mics.conf
#   mics.desktop                        -> /etc/xdg/autostart/
# DEB/RPM maintainer scripts create the group/dirs and enable the
# helper (system) + engine (user, --global). Absent files are skipped
# with a note; this script never fabricates a unit or a polkit policy,
# because their ExecStart/user contract belongs to the helper.
#
# Must run on Linux with the Flutter Linux toolchain (clang, cmake, ninja,
# pkg-config, libgtk-3-dev). Optional tools per format:
#   AppImage: appimagetool on PATH, or $APPIMAGETOOL (plus optional
#             $APPIMAGE_RUNTIME for a pinned type2 runtime file)
#   DEB:      dpkg-deb (dpkg-dev)
#   RPM:      rpmbuild (rpm-build)
# A missing tool skips that format with a clear message unless
# --require-tools is passed (CI passes it: a silently missing format in
# a release run is worse than a red leg). It never fakes an artifact.
#
# Usage:
#   scripts/package-linux.sh [--appimage] [--deb] [--rpm] [--tar] [--all]
#                            [--skip-build] [--ui-only] [--require-tools]
# Env:
#   MICS_VERSION     override version (default: pubspec.yaml)
#   MICS_ENGINE_BIN  prebuilt mics-engine binary to bundle
#                    (default: engine/target/release/mics-engine)
#   MICS_DIST_DIR    output dir (default: dist/linux; CI sets dist/)
# Arch is the host arch (x86_64 -> x64, aarch64 -> arm64 in filenames);
# cross-packaging is refused rather than mislabelled. Run it on a native
# runner per arch (the Release workflow matrix does exactly that).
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
WANT_TAR=0
SKIP_BUILD=0
UI_ONLY=0
REQUIRE_TOOLS=0
for arg in "$@"; do
  case "$arg" in
    --appimage) WANT_APPIMAGE=1 ;;
    --deb) WANT_DEB=1 ;;
    --rpm) WANT_RPM=1 ;;
    --tar) WANT_TAR=1 ;;
    --all) WANT_APPIMAGE=1; WANT_DEB=1; WANT_RPM=1; WANT_TAR=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    --ui-only) UI_ONLY=1 ;;
    --require-tools) REQUIRE_TOOLS=1 ;;
    *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
  esac
done
if [[ $WANT_APPIMAGE -eq 0 && $WANT_DEB -eq 0 && $WANT_RPM -eq 0 && $WANT_TAR -eq 0 ]]; then
  WANT_APPIMAGE=1
fi

missing_tool() { # $1 = format, $2 = hint
  if [[ $REQUIRE_TOOLS -eq 1 ]]; then
    echo "error: $1 needs $2 (not found) and --require-tools was passed." >&2
    exit 1
  fi
  echo "skip: $1 needs $2 (not found)." >&2
}

VERSION="${MICS_VERSION:-$(sed -n 's/^version:[[:space:]]*\([0-9][0-9.]*\).*/\1/p' pubspec.yaml | head -n1)}"
if [[ -z "$VERSION" ]]; then
  echo "error: could not read version from pubspec.yaml; set MICS_VERSION." >&2
  exit 1
fi
# The version lands in the DEB control file, the RPM spec and file
# names; anything but a plain dotted number is refused rather than
# escaped three different ways.
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "error: version '$VERSION' is not a plain dotted number." >&2
  exit 1
fi
HOST_ARCH="$(uname -m)" # x86_64 or aarch64
case "$HOST_ARCH" in
  x86_64)  ARCH=x64;   DEB_ARCH=amd64; RPM_ARCH=x86_64 ;;
  aarch64) ARCH=arm64; DEB_ARCH=arm64; RPM_ARCH=aarch64 ;;
  *) echo "error: unsupported host arch: $HOST_ARCH (x86_64/aarch64 only)." >&2; exit 1 ;;
esac
DIST="${MICS_DIST_DIR:-$ROOT/dist/linux}"
mkdir -p "$DIST"
DIST="$(cd "$DIST" && pwd)"

if [[ $SKIP_BUILD -eq 0 ]]; then
  echo "==> flutter build linux --release"
  flutter build linux --release --build-name="$VERSION"
  if [[ $UI_ONLY -eq 0 ]]; then
    echo "==> cargo build --release (engine)"
    (cd engine && cargo build --release)
  fi
fi

BUNDLE="$ROOT/build/linux/$ARCH/release/bundle"
if [[ ! -d "$BUNDLE" ]]; then
  # No fallback to another arch's bundle: packaging an arm64 bundle
  # under an x64 name is exactly the mislabelling this script refuses.
  echo "error: no Linux bundle at build/linux/$ARCH/release/bundle." >&2
  echo "       Run without --skip-build, or check that linux/ exists" >&2
  echo "       (flutter create --platforms=linux .)." >&2
  exit 1
fi
# The UI executable is the bundle's namesake binary (mics_app by default).
UI_BIN="$BUNDLE/mics_app"
[[ -x "$UI_BIN" ]] || UI_BIN="$(find "$BUNDLE" -maxdepth 1 -type f -perm -u+x | head -n1)"
if [[ -z "$UI_BIN" ]]; then
  echo "error: no executable found in $BUNDLE" >&2
  exit 1
fi
UI_NAME="$(basename "$UI_BIN")"
echo "==> bundle: $BUNDLE (UI: $UI_NAME, arch: $ARCH)"

ENGINE_BIN="${MICS_ENGINE_BIN:-$ROOT/engine/target/release/mics-engine}"
if [[ $UI_ONLY -eq 0 && ! -f "$ENGINE_BIN" ]]; then
  echo "error: engine binary not found at $ENGINE_BIN." >&2
  echo "       Build it (cd engine && cargo build --release), set" >&2
  echo "       MICS_ENGINE_BIN, or pass --ui-only for a UI preview." >&2
  exit 1
fi

# Both binaries must be ELF for this host arch. A prebuilt engine of
# the wrong arch (or a Windows .exe) would otherwise package cleanly
# and fail only on the user's machine. e_machine is the u16 at
# offset 18: 62 = x86_64, 183 = aarch64.
elf_machine() {
  local magic machine
  magic="$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d ' \n')"
  [[ "$magic" == "7f454c46" ]] || { echo "not-elf"; return; }
  machine="$(od -An -tu2 -j18 -N2 "$1" 2>/dev/null | tr -d ' \n')"
  echo "$machine"
}
case "$HOST_ARCH" in
  x86_64) WANT_MACHINE=62 ;;
  aarch64) WANT_MACHINE=183 ;;
esac
for bin in "$UI_BIN" ${ENGINE_BIN:+"$ENGINE_BIN"}; do
  [[ $UI_ONLY -eq 1 && "$bin" == "$ENGINE_BIN" ]] && continue
  [[ -f "$bin" ]] || continue
  got="$(elf_machine "$bin")"
  if [[ "$got" != "$WANT_MACHINE" ]]; then
    echo "error: $bin is not a $HOST_ARCH ELF binary (e_machine=$got)." >&2
    exit 1
  fi
done

# Stage a payload tree shared by all formats:
#   usr/lib/mics/…        UI bundle + mics-engine
#   usr/bin/mics          launcher
#   usr/share/applications/mics.desktop
#   usr/share/icons/hicolor/<size>x<size>/apps/mics.png
#   usr/lib/systemd/system/mics-engine.service   (if packaging/ has it)
#   usr/share/polkit-1/actions/…                 (if packaging/ has it)
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
PAYLOAD="$STAGE/payload"
mkdir -p "$PAYLOAD/usr/lib/mics" "$PAYLOAD/usr/bin" \
         "$PAYLOAD/usr/share/applications"
cp -R "$BUNDLE"/. "$PAYLOAD/usr/lib/mics/"

if [[ -f "$ENGINE_BIN" ]]; then
  cp "$ENGINE_BIN" "$PAYLOAD/usr/lib/mics/mics-engine"
  chmod +x "$PAYLOAD/usr/lib/mics/mics-engine"
  echo "==> bundled engine: $ENGINE_BIN"
else
  echo "warning: --ui-only: packaging the UI without the engine." >&2
fi

cat > "$PAYLOAD/usr/bin/mics" <<EOF
#!/bin/sh
exec /usr/lib/mics/$UI_NAME "\$@"
EOF
chmod +x "$PAYLOAD/usr/bin/mics"

ICON_COUNT=0
for size in 16 32 48 64 128 256 512; do
  src="$ROOT/assets/icons/png/mics-$size.png"
  if [[ -f "$src" ]]; then
    mkdir -p "$PAYLOAD/usr/share/icons/hicolor/${size}x${size}/apps"
    cp "$src" "$PAYLOAD/usr/share/icons/hicolor/${size}x${size}/apps/mics.png"
    ICON_COUNT=$((ICON_COUNT + 1))
  fi
done
if [[ $ICON_COUNT -eq 0 ]]; then
  for candidate in assets/icons/mics.png assets/icons/task.png linux/mics.png; do
    if [[ -f "$ROOT/$candidate" ]]; then
      mkdir -p "$PAYLOAD/usr/share/icons/hicolor/256x256/apps"
      cp "$ROOT/$candidate" "$PAYLOAD/usr/share/icons/hicolor/256x256/apps/mics.png"
      ICON_COUNT=1
      break
    fi
  done
fi
if [[ $ICON_COUNT -eq 0 ]]; then
  echo "warning: no PNG icon found (assets/icons/png/mics-*.png);" >&2
  echo "         desktop entry will reference a missing icon." >&2
fi

# Privileged-helper hooks (see header). HAS_UNIT drives maintainer scripts.
HAS_UNIT=0
install_hook() { # $1 = packaging/linux file, $2 = payload dir, $3 = dest name
  if [[ -f "$ROOT/packaging/linux/$1" ]]; then
    mkdir -p "$PAYLOAD$2"
    cp "$ROOT/packaging/linux/$1" "$PAYLOAD$2/$3"
    echo "==> hook: packaging/linux/$1 -> $2/$3"
    return 0
  fi
  echo "note: no packaging/linux/$1 yet; skipped."
  return 1
}
if install_hook mics-helper.service /usr/lib/systemd/system mics-helper.service; then HAS_UNIT=1; fi
install_hook mics-engine.service /usr/lib/systemd/user mics-engine.service || true
install_hook com.kullworks.mics.helper.policy /usr/share/polkit-1/actions com.kullworks.mics.helper.policy || true
install_hook mics.sysusers.conf /usr/lib/sysusers.d mics.conf || true
install_hook mics.tmpfiles.conf /usr/lib/tmpfiles.d mics.conf || true
install_hook mics.desktop /etc/xdg/autostart mics.desktop || true

cat > "$PAYLOAD/usr/share/applications/mics.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=MICS
Comment=Machine Intel Cyber Security
Exec=mics
Icon=mics
Terminal=false
Categories=Security;System;
StartupWMClass=mics_app
EOF

# mktemp -d is 0700; package payloads must be world-readable/executable.
chmod -R u+rwX,go+rX "$PAYLOAD"

PRODUCED=()
BASE="MICS-$VERSION-linux-$ARCH"
[[ $UI_ONLY -eq 1 ]] && BASE="$BASE-ui-only"

if [[ $WANT_TAR -eq 1 ]]; then
  TAR_ROOT="$STAGE/tar"
  mkdir -p "$TAR_ROOT/MICS"
  cp -R "$PAYLOAD/usr/lib/mics"/. "$TAR_ROOT/MICS/"
  mkdir -p "$TAR_ROOT/MICS/share/applications" "$TAR_ROOT/MICS/share/icons"
  cp "$PAYLOAD/usr/share/applications/mics.desktop" "$TAR_ROOT/MICS/share/applications/"
  cp -R "$PAYLOAD/usr/share/icons"/. "$TAR_ROOT/MICS/share/icons/" 2>/dev/null || true
  # The tarball cannot install the root helper; it carries the
  # packaging files and says so, instead of looking like a full
  # install that protects nothing.
  mkdir -p "$TAR_ROOT/MICS/packaging/linux"
  cp -R "$ROOT/packaging/linux"/. "$TAR_ROOT/MICS/packaging/linux/" 2>/dev/null || true
  cat > "$TAR_ROOT/MICS/mics" <<EOF
#!/bin/sh
exec "\$(dirname "\$(readlink -f "\$0")")/$UI_NAME" "\$@"
EOF
  chmod +x "$TAR_ROOT/MICS/mics"
  cat > "$TAR_ROOT/MICS/README-linux.txt" <<'EOF'
MICS portable tarball: run ./mics. The engine beside the UI serves
the app; the privileged helper (firewall/hosts/hardening
enforcement) is NOT installed by this tarball. Install the DEB/RPM
package for enforcement, or install packaging/linux/ by hand
(see packaging/linux/README.md).
EOF
  [[ -f "$ROOT/LICENSE" ]] && cp "$ROOT/LICENSE" "$TAR_ROOT/MICS/"
  OUT="$DIST/$BASE-portable.tar.gz"
  echo "==> tar $OUT"
  tar -czf "$OUT" -C "$TAR_ROOT" MICS
  PRODUCED+=("$OUT")
fi

if [[ $WANT_APPIMAGE -eq 1 ]]; then
  APPIMAGETOOL="${APPIMAGETOOL:-$(command -v appimagetool || true)}"
  if [[ -n "$APPIMAGETOOL" ]]; then
    APPDIR="$STAGE/MICS.AppDir"
    mkdir -p "$APPDIR"
    cp -R "$PAYLOAD"/. "$APPDIR/"
    # An AppImage cannot install units/polkit/autostart; carrying
    # them inside only implies it did. The helper is DEB/RPM-only
    # and the app says so when it is unreachable.
    rm -rf "${APPDIR:?}/etc" "${APPDIR:?}/usr/lib/systemd" \
           "${APPDIR:?}/usr/share/polkit-1" "${APPDIR:?}/usr/lib/sysusers.d" \
           "${APPDIR:?}/usr/lib/tmpfiles.d" "${APPDIR:?}/usr/bin"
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
    for size in 256 512 128; do
      icon="$PAYLOAD/usr/share/icons/hicolor/${size}x${size}/apps/mics.png"
      if [[ -f "$icon" ]]; then cp "$icon" "$APPDIR/mics.png"; break; fi
    done
    OUT="$DIST/$BASE.AppImage"
    echo "==> appimagetool $OUT"
    RUNTIME_ARGS=()
    [[ -n "${APPIMAGE_RUNTIME:-}" ]] && RUNTIME_ARGS=(--runtime-file "$APPIMAGE_RUNTIME")
    # --appimage-extract-and-run is a flag of the appimagetool AppImage
    # itself (runners have no /dev/fuse); a distro-installed binary
    # rejects it, so CI opts in via APPIMAGETOOL_EXTRACT=1.
    EXTRACT_ARGS=()
    [[ "${APPIMAGETOOL_EXTRACT:-0}" == "1" ]] && EXTRACT_ARGS=(--appimage-extract-and-run)
    ARCH="$HOST_ARCH" "$APPIMAGETOOL" "${EXTRACT_ARGS[@]}" \
      "${RUNTIME_ARGS[@]}" --no-appstream "$APPDIR" "$OUT"
    PRODUCED+=("$OUT")
  else
    missing_tool "AppImage" "appimagetool on PATH (https://github.com/AppImage/appimagetool/releases)"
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
Depends: libgtk-3-0, libblkid1, liblzma5, libayatana-appindicator3-1, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, libssl3, nftables, polkitd | policykit-1, systemd
Description: MICS - Machine Intel Cyber Security
 Posture, triage and response desktop app. Linux build: audit and
 detection collectors; firewall enforcement needs the privileged
 helper (see docs/PLATFORM-PARITY.md).
EOF
    if [[ $HAS_UNIT -eq 1 ]]; then
      cat > "$DEB_ROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
  systemd-sysusers /usr/lib/sysusers.d/mics.conf 2>/dev/null || true
  systemd-tmpfiles --create /usr/lib/tmpfiles.d/mics.conf 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload || true
    systemctl enable mics-helper.service || true
    systemctl restart mics-helper.service || true
    systemctl --global enable mics-engine.service || true
  fi
  # The user who ran sudo apt joins the helper group now; anyone
  # else is told how. Never guess a user when SUDO_USER is absent.
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    usermod -aG mics "$SUDO_USER" 2>/dev/null || true
    echo "MICS: $SUDO_USER added to the mics group (log in again to use the helper)."
  else
    echo "MICS: add your user to the mics group to reach the helper:"
    echo "  sudo usermod -aG mics \$USER   (then log in again)"
  fi
fi
exit 0
EOF
      cat > "$DEB_ROOT/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "remove" ] || [ "$1" = "deconfigure" ]; then
  # Enforcement outlives the UI by design; uninstall must lift it or
  # blocks stay with nothing left to remove them. Only MICS-owned
  # objects: the inet mics table, the marked hosts section, the
  # hardening drop-ins and the persisted firewall state.
  nft delete table inet mics 2>/dev/null || true
  if [ -f /etc/hosts ]; then
    awk '/^# BEGIN MICS-IDS/{skip=1} !skip{print} /^# END MICS-IDS/{skip=0}' \
      /etc/hosts > /etc/hosts.mics-uninstall 2>/dev/null \
      && cat /etc/hosts.mics-uninstall > /etc/hosts \
      && rm -f /etc/hosts.mics-uninstall || true
  fi
  rm -f /etc/ssh/sshd_config.d/01-mics.conf \
        /etc/ssh/sshd_config.d/99-mics.conf \
        /etc/sysctl.d/99-mics.conf \
        /var/lib/mics/firewall-state.json
  if command -v systemctl >/dev/null 2>&1; then
    systemctl stop mics-helper.service || true
    systemctl disable mics-helper.service || true
    systemctl --global disable mics-engine.service || true
  fi
fi
exit 0
EOF
      cat > "$DEB_ROOT/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "purge" ]; then
  rm -rf /var/lib/mics /run/mics
  groupdel mics 2>/dev/null || true
fi
if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload || true
fi
exit 0
EOF
      chmod 755 "$DEB_ROOT/DEBIAN/postinst" "$DEB_ROOT/DEBIAN/prerm" \
                "$DEB_ROOT/DEBIAN/postrm"
    fi
    find "$DEB_ROOT" -type d -exec chmod 755 {} +
    find "$DEB_ROOT" -type f -exec chmod a+r {} +
    chmod 755 "$DEB_ROOT/usr/bin/mics" "$DEB_ROOT/usr/lib/mics/$UI_NAME" 2>/dev/null || true
    [[ -f "$DEB_ROOT/usr/lib/mics/mics-engine" ]] && \
      chmod 755 "$DEB_ROOT/usr/lib/mics/mics-engine"
    OUT="$DIST/$BASE.deb"
    echo "==> dpkg-deb $OUT"
    dpkg-deb --build --root-owner-group "$DEB_ROOT" "$OUT"
    PRODUCED+=("$OUT")
  else
    missing_tool "DEB" "dpkg-deb (dpkg-dev)"
  fi
fi

if [[ $WANT_RPM -eq 1 ]]; then
  if command -v rpmbuild >/dev/null 2>&1; then
    RPM_TOP="$STAGE/rpmbuild"
    mkdir -p "$RPM_TOP"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
    # %files from the payload itself, so icons/unit/policy can never
    # drift from what was staged.
    (cd "$PAYLOAD" && find . -type f -o -type l | sed 's|^\.|/|' | sort) \
      > "$STAGE/rpm-files.txt"
    # Own our directories (else uninstall leaves them behind) and
    # mark the autostart entry %config so local edits survive.
    {
      echo "%dir /usr/lib/mics"
      echo "%dir /usr/lib/mics/data"
      echo "%dir /usr/lib/mics/lib"
      sed 's|^/etc/xdg/autostart/mics.desktop$|%config(noreplace) /etc/xdg/autostart/mics.desktop|' \
        "$STAGE/rpm-files.txt"
    } > "$STAGE/rpm-files-final.txt"
    mv "$STAGE/rpm-files-final.txt" "$STAGE/rpm-files.txt"
    {
      cat <<EOF
Name: mics
Version: $VERSION
Release: 1
Summary: MICS - Machine Intel Cyber Security
License: GPL-3.0-or-later
BuildArch: $RPM_ARCH
Requires: gtk3, libayatana-appindicator-gtk3, gstreamer1, gstreamer1-plugins-base, openssl-libs, nftables, polkit, systemd
%global __os_install_post %{nil}
%global _build_id_links none

%description
Posture, triage and response desktop app. Linux build: audit and
detection collectors; firewall enforcement needs the privileged
helper (see docs/PLATFORM-PARITY.md).

%install
mkdir -p %{buildroot}
cp -R $PAYLOAD/. %{buildroot}/
EOF
      if [[ $HAS_UNIT -eq 1 ]]; then
        cat <<'EOF'

%post
systemd-sysusers /usr/lib/sysusers.d/mics.conf 2>/dev/null || true
systemd-tmpfiles --create /usr/lib/tmpfiles.d/mics.conf 2>/dev/null || true
if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload || true
  systemctl enable mics-helper.service || true
  systemctl restart mics-helper.service || true
  systemctl --global enable mics-engine.service || true
fi
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
  usermod -aG mics "$SUDO_USER" 2>/dev/null || true
  echo "MICS: $SUDO_USER added to the mics group (log in again to use the helper)."
else
  echo "MICS: add your user to the mics group: sudo usermod -aG mics \$USER (then log in again)"
fi

%preun
if [ "$1" -eq 0 ]; then
  # Lift enforcement before the helper goes (see the DEB prerm).
  nft delete table inet mics 2>/dev/null || true
  if [ -f /etc/hosts ]; then
    awk '/^# BEGIN MICS-IDS/{skip=1} !skip{print} /^# END MICS-IDS/{skip=0}' \
      /etc/hosts > /etc/hosts.mics-uninstall 2>/dev/null \
      && cat /etc/hosts.mics-uninstall > /etc/hosts \
      && rm -f /etc/hosts.mics-uninstall || true
  fi
  rm -f /etc/ssh/sshd_config.d/01-mics.conf \
        /etc/ssh/sshd_config.d/99-mics.conf \
        /etc/sysctl.d/99-mics.conf \
        /var/lib/mics/firewall-state.json
  if command -v systemctl >/dev/null 2>&1; then
    systemctl stop mics-helper.service || true
    systemctl disable mics-helper.service || true
    systemctl --global disable mics-engine.service || true
  fi
fi

%postun
if [ "$1" -eq 0 ]; then
  rm -rf /var/lib/mics /run/mics
fi
if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload || true
fi
EOF
      fi
      echo ""
      echo "%files"
      cat "$STAGE/rpm-files.txt"
    } > "$RPM_TOP/SPECS/mics.spec"
    echo "==> rpmbuild ($BASE.rpm)"
    rpmbuild --define "_topdir $RPM_TOP" -bb "$RPM_TOP/SPECS/mics.spec"
    OUT="$DIST/$BASE.rpm"
    cp "$RPM_TOP/RPMS/$RPM_ARCH"/mics-*.rpm "$OUT"
    PRODUCED+=("$OUT")
  else
    missing_tool "RPM" "rpmbuild (rpm-build)"
  fi
fi

if [[ ${#PRODUCED[@]} -eq 0 ]]; then
  echo "error: no artifacts produced (all requested formats skipped)." >&2
  exit 1
fi

SUMS="$DIST/SHA256SUMS-linux-$ARCH.txt"
# Merge with sums from earlier runs of other formats instead of
# clobbering them; entries for artifacts produced now are replaced.
for f in "${PRODUCED[@]}"; do
  name="$(basename "$f")"
  if [[ -f "$SUMS" ]]; then
    grep -v "  $name\$" "$SUMS" > "$SUMS.tmp" || true
    mv "$SUMS.tmp" "$SUMS"
  fi
  (cd "$DIST" && sha256sum "$name") >> "$SUMS"
done
sort -k2 -o "$SUMS" "$SUMS"
echo "==> checksums: $SUMS"
cat "$SUMS"
echo "Done. Artifacts in $DIST (unsigned; see docs/PLATFORM-PARITY.md)"
