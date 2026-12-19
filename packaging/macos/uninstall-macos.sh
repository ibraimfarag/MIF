#!/bin/sh
# Remove MICS from this Mac. Run with sudo:
#   sudo sh uninstall-macos.sh [--purge-data]
# Order matters: enforcement objects (pf anchor rules, hosts section)
# are cleared before the daemon/agent/app that owns them is removed,
# so no block outlives the product with no UI left to lift it.
# --purge-data also deletes the machine + per-user MICS data dirs.
set -u

if [ "$(id -u)" != "0" ]; then
  echo "error: run with sudo (removing a LaunchDaemon, pf anchor and /etc/hosts section needs root)." >&2
  exit 1
fi
PURGE=0
[ "${1:-}" = "--purge-data" ] && PURGE=1

CONSOLE_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
CONSOLE_UID=""
[ -n "$CONSOLE_USER" ] && CONSOLE_UID="$(id -u "$CONSOLE_USER" 2>/dev/null || true)"

echo "==> clearing pf anchor rules"
pfctl -a com.kullworks.mics -F rules 2>/dev/null || true
# Truncate rather than delete while pf.conf still references the file,
# then remove the reference below; the file goes last.
mkdir -p /etc/pf.anchors
printf '# MICS-owned pf anchor — empty (uninstalled).\n' \
  > /etc/pf.anchors/com.kullworks.mics

echo "==> removing the MICS section from /etc/hosts"
if grep -q 'BEGIN MICS-IDS' /etc/hosts 2>/dev/null; then
  cp /etc/hosts /etc/hosts.mics-bak 2>/dev/null || true
  awk '/BEGIN MICS-IDS/{skip=1} !skip{print} /END MICS-IDS/{skip=0}' \
    /etc/hosts > /etc/hosts.mics-tmp && mv /etc/hosts.mics-tmp /etc/hosts
  chmod 644 /etc/hosts
  dscacheutil -flushcache 2>/dev/null || true
  killall -HUP mDNSResponder 2>/dev/null || true
fi

echo "==> stopping engine agent and helper daemon"
if [ -n "$CONSOLE_UID" ]; then
  launchctl bootout "gui/$CONSOLE_UID/com.kullworks.mics.engine" 2>/dev/null || true
fi
# SMAppService daemons are unregistered by the app (Settings -> remove
# helper); bootout here stops the running copy, and deleting the app
# below removes the registration source. A stale Login Items entry
# can be removed in System Settings -> General -> Login Items.
launchctl bootout system/com.kullworks.mics.helper 2>/dev/null || true
pkill -f 'MICS.app/Contents/MacOS/mics-engine' 2>/dev/null || true

echo "==> removing pf.conf anchor reference"
if grep -q 'BEGIN MICS' /etc/pf.conf 2>/dev/null; then
  cp /etc/pf.conf /etc/pf.conf.mics-uninstall-bak 2>/dev/null || true
  awk '/BEGIN MICS/{skip=1} !skip{print} /END MICS/{skip=0}' \
    /etc/pf.conf > /etc/pf.conf.mics-tmp && mv /etc/pf.conf.mics-tmp /etc/pf.conf
  chmod 644 /etc/pf.conf
  if pfctl -nf /etc/pf.conf 2>/dev/null; then
    pfctl -f /etc/pf.conf 2>/dev/null || true
  else
    echo "warning: /etc/pf.conf did not validate after edit; not reloaded. Backup: /etc/pf.conf.mics-uninstall-bak" >&2
  fi
fi
rm -f /etc/pf.anchors/com.kullworks.mics

echo "==> removing installed files"
rm -f /Library/LaunchDaemons/com.kullworks.mics.helper.plist
rm -f /Library/LaunchAgents/com.kullworks.mics.engine.plist
if [ -n "$CONSOLE_USER" ]; then
  rm -f "/Users/$CONSOLE_USER/Library/LaunchAgents/com.kullworks.mics.engine.plist"
fi
rm -rf "/Library/Application Support/MICS"
rm -f /var/log/mics-helper.log
rm -rf /var/run/mics
rm -rf /Applications/MICS.app
pkgutil --forget com.kullworks.mics >/dev/null 2>&1 || true

if [ "$PURGE" = "1" ]; then
  echo "==> purging MICS data"
  if [ -n "$CONSOLE_USER" ]; then
    rm -rf "/Users/$CONSOLE_USER/Library/Application Support/MICS"
  fi
else
  echo "note: per-user data kept (~/Library/Application Support/MICS); re-run with --purge-data to delete it."
fi
echo "Done. Hardening fixes (Application Firewall/stealth, Gatekeeper, Remote Login) are not reverted here; roll them back in MICS before uninstalling if wanted."

