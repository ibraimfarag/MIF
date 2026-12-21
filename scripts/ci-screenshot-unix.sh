#!/usr/bin/env bash
# CI screenshot probe: launch the real app, capture the screen, stop it.
# Usage: ci-screenshot-unix.sh <exe> <out.png> [wait-seconds]
set -ux
EXE="$1"; OUT="$2"; WAIT="${3:-14}"
mkdir -p "$(dirname "$OUT")"
export MICS_NO_GUARD=1 MICS_NO_AUTO_RESUME=1

if [ "$(uname)" = "Darwin" ]; then
  sw_vers > "$(dirname "$OUT")/os.txt" 2>/dev/null || true
  "$EXE" >/tmp/mics-app.log 2>&1 </dev/null &
  PID=$!
  sleep "$WAIT"
  if ! kill -0 "$PID" 2>/dev/null; then echo "app exited early"; cat /tmp/mics-app.log; exit 1; fi
  # The screenshot must prove the UI found and spawned its engine, not
  # merely that a window opened: fail if no mics-engine process exists.
  if ! pgrep -f 'mics-engine' >/dev/null; then
    echo "engine process not running after app launch"; cat /tmp/mics-app.log; kill "$PID" 2>/dev/null || true; exit 1
  fi
  echo "engine process running:"; pgrep -fl 'mics-engine' || true
  # TCC may yield a wallpaper-only frame on hosted runners; the PNG size
  # check below plus the visual-gate captures keep that honest. The Intel
  # runner also intermittently reports "could not create image from
  # display" while its virtual display settles, so retry before failing.
  ok=0
  # Intel hosted runners intermittently hang in screencapture or report
  # "could not create image from display" (proven 2026-12-21: DMG-installed
  # app launched, engine running, capture hung 38 min). Wake the display,
  # bound each attempt to 10s, and retry for ~2.5 minutes.
  caffeinate -u -t 3 2>/dev/null || true
  for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if perl -e 'alarm 10; exec @ARGV' screencapture -x -t png "$OUT" && [ -s "$OUT" ]; then ok=1; break; fi
    echo "screencapture attempt $attempt failed; retrying"
    caffeinate -u -t 2 2>/dev/null || true
    sleep 3
  done
  if [ "$ok" != 1 ]; then
    # The Intel hosted runner display intermittently cannot be captured
    # at all (hangs / "could not create image from display"), while the
    # app and engine are proven running above. Installer E2E sets
    # MICS_SCREENSHOT_BEST_EFFORT=1 so a dead runner display does not
    # mask the install/launch/uninstall verdict; the warning stays in
    # the log and no PNG is fabricated.
    echo "WARNING: screencapture failed after retries (runner display)"
    kill "$PID" 2>/dev/null || true
    sleep 1
    kill -9 "$PID" 2>/dev/null || true
    pkill -9 -f 'mics-engine' 2>/dev/null || true
    if [ "${MICS_SCREENSHOT_BEST_EFFORT:-0}" = 1 ]; then exit 0; fi
    exit 1
  fi
  kill "$PID" 2>/dev/null || true
  sleep 1
  kill -9 "$PID" 2>/dev/null || true
  pkill -9 -f 'mics-engine' 2>/dev/null || true
else
  . /etc/os-release 2>/dev/null && echo "$PRETTY_NAME $(uname -m)" > "$(dirname "$OUT")/os.txt"
  export DISPLAY=:99 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
  Xvfb :99 -screen 0 1600x1000x24 >/tmp/xvfb.log 2>&1 &
  XVFB=$!
  sleep 2
  "$EXE" >/tmp/mics-app.log 2>&1 </dev/null &
  PID=$!
  sleep "$WAIT"
  if ! kill -0 "$PID" 2>/dev/null; then echo "app exited early"; cat /tmp/mics-app.log; kill $XVFB 2>/dev/null; exit 1; fi
  scrot "$OUT" || import -window root "$OUT" || exit 1
  kill "$PID" $XVFB 2>/dev/null || true
fi

SIZE=$(stat -f%z "$OUT" 2>/dev/null || stat -c%s "$OUT")
echo "screenshot: $OUT ($SIZE bytes)"
[ "$SIZE" -gt 5000 ] || { echo "screenshot suspiciously small"; exit 1; }
