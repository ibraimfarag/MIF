# packaging/ — install-time files for the privileged helper

This folder is the contract between the platform work (engine IPC +
privileged helper, which owns `linux/` and `macos/` here — their
READMEs are the detailed contract) and the packaging scripts
(`scripts/package-linux.sh`, `scripts/package-macos.sh`). The scripts
install the files below **if they exist** and skip them with a note if
they do not. They never fabricate a unit, policy or daemon plist:
the helper's program path, user and socket contract belong to the
helper implementation, and a guessed unit that starts the wrong thing
as root is worse than no unit.

## Linux (`packaging/linux/`, see its README)

| File | Installed to | Notes |
|---|---|---|
| `mics-helper.service` | `/usr/lib/systemd/system/` | Root helper daemon. DEB/RPM maintainer scripts `daemon-reload`, `enable`, `restart` on install; `stop` + `disable` on remove. |
| `mics-engine.service` | `/usr/lib/systemd/user/` | Unelevated engine; maintainer scripts `systemctl --global enable` it. |
| `com.kullworks.mics.helper.policy` | `/usr/share/polkit-1/actions/` | polkit: admin auth to manage the helper service. |
| `mics.sysusers.conf` | `/usr/lib/sysusers.d/mics.conf` | `mics` group; maintainer scripts run `systemd-sysusers` and print the `usermod -aG mics` step (never done silently for a guessed user). |
| `mics.tmpfiles.conf` | `/usr/lib/tmpfiles.d/mics.conf` | `/run/mics`; maintainer scripts run `systemd-tmpfiles --create`. |
| `mics.desktop` | `/etc/xdg/autostart/` | UI autostart (tray/notifications are the UI's). |

AppImage cannot install these files (no root, no package manager)
and does not carry them; the portable tar.gz carries them under
`packaging/linux/` with a README saying the helper is not
installed. The app says the helper is unreachable in that case. The engine binary is installed
at `/usr/lib/mics/mics-engine`, which is what the units' `ExecStart`
names (`helper-service` / `service` subcommands; `serve` is stdio).

## macOS (`packaging/macos/`, see its README)

| File | Installed to | Notes |
|---|---|---|
| `com.kullworks.mics.helper.plist` | `<App>.app/Contents/Library/LaunchDaemons/` | SMAppService root helper. Registration + user approval are the app's runtime job; needs a Developer ID signed build. Packaging only places the file inside the bundle. |
| `com.kullworks.mics.engine.plist` | PKG: `/Library/LaunchAgents/` · DMG: beside the `.app` (for `~/Library/LaunchAgents/`) | Unelevated engine agent. |
| `uninstall-macos.sh` | DMG: beside the `.app` · PKG: `/Library/Application Support/MICS/` | Ordered removal: pf anchor + hosts section cleared before daemon/agent/app. |
| `pf.conf.snippet` | PKG postinstall appends to `/etc/pf.conf` (backup `/etc/pf.conf.mics-bak`, idempotent, `pfctl -f` reload) · DMG: beside the `.app` | References the `com.kullworks.mics` pf anchor. The postinstall deliberately does **not** run `pfctl -e` — enabling pf is the user's explicit decision. |

## Honesty rule

Until an install on a real machine has been exercised,
`docs/PLATFORM-PARITY.md` keeps the privileged helper at
"implemented, pending real-machine/Actions verification" — packaging
support for a file is not evidence the helper works.
