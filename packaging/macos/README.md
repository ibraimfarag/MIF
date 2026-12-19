# MICS on macOS — privileged helper packaging

Status: **implemented, pending real-Mac verification.** The daemon
body is the engine's `helper-service` subcommand and the unelevated
engine agent runs `service` (the socket server — `serve` is stdio
and must never appear in a plist). The app registers the daemon via
SMAppService (`MainFlutterWindow.swift` + `helper_status.dart`),
which needs a Developer ID signed build in `/Applications` and
macOS 13+. The free ad-hoc artifacts cannot rely on it, so first open
uses the official Privacy & Security -> Open Anyway path (Arabic and
English guides in the DMG and inside the app) and helper install falls
back to the bundled `install-helper-fallback.sh`: one standard
administrator prompt installs the same engine as a classic
LaunchDaemon plus the engine LaunchAgent and pf anchor reference.
Nothing here has been verified on a real Mac.
Do not quote this as "MICS supports macOS" — see
`docs/PLATFORM-PARITY.md`.

## Pieces

| file | destination | purpose |
|---|---|---|
| `com.kullworks.mics.helper.plist` | `MICS.app/Contents/Library/LaunchDaemons/` | root helper daemon via SMAppService |
| `com.kullworks.mics.engine.plist` | `/Library/LaunchAgents/` (PKG) or `~/Library/LaunchAgents/` (DMG, manual) | unelevated engine |
| `pf.conf.snippet` | appended to `/etc/pf.conf` (backup first) | makes pf evaluate the MICS anchor |
| `uninstall-macos.sh` | beside the .app in the DMG; `/Library/Application Support/MICS/` via PKG | ordered removal (below) |
| `install-helper-fallback.sh` | `MICS.app/Contents/Resources/` | classic LaunchDaemon fallback when SMAppService cannot register (free/ad-hoc build or macOS < 13) |
| `FIRST-OPEN-AR.txt` / `FIRST-OPEN-EN.txt` | DMG root + `MICS.app/Contents/Resources/` | drag-to-Applications and Open Anyway first-open guide |

Tray and notifications belong to the Flutter UI. A LaunchDaemon
cannot (and must not) post UI into the user session; quitting the UI
never stops the helper, and enforcement outlives the UI exactly like
the persistent WFP filters on Windows.

## SMAppService requirements (the honest part)

- The daemon plist must ship **inside the signed app bundle**
  (`Contents/Library/LaunchDaemons/`), and the daemon binary must be
  signed with the same Team ID as the app. An unsigned or ad-hoc
  build cannot register a daemon reliably — local testing needs a
  Developer ID build or a manually installed LaunchDaemon
  (`sudo cp` to `/Library/LaunchDaemons/` + `launchctl bootstrap
  system`), which is a developer path, not the product path.
- Registration is `SMAppService.daemon(plistName:
  "com.kullworks.mics.helper.plist").register()` from the app; macOS
  then requires the **user to approve** it in System Settings →
  General → Login Items & Extensions. Until approved, the helper does
  not run and enforcement ops fail naming that — the UI must surface
  `SMAppService.status` (`.requiresApproval`) instead of a generic
  error.
- The plist declares a Mach service name for a future XPC transport.
  The current transport is the unix socket
  `/var/run/mics/helper.sock`. The socket is world-connectable; the
  gate is the helper's peer check — kernel peer credentials
  (`getpeereid` + `LOCAL_PEERPID`), peer image must be the installed
  engine binary, and when the PKG recorded
  `helper-authorized-uid` in `/Library/Application Support/MICS/`
  the peer uid must match it (or be root). `ping`/`version` answer
  any peer for diagnosis. See `helper.rs` module docs for the
  residual DMG-path gap.
- Notarization: Developer ID + hardened runtime + notarize/staple,
  as in `docs/PLATFORM-PARITY.md` §4. The helper binary inside the
  bundle is signed as part of the app.

## Enforcement ownership

- Firewall: exactly one pf anchor, `com.kullworks.mics`. Rules are
  persisted to `/etc/pf.anchors/com.kullworks.mics` and loaded with
  `pfctl -a com.kullworks.mics -f -`; `firewall.reset` flushes the
  anchor and deletes the file. The anchor filters **nothing** until
  `/etc/pf.conf` references it — the helper checks and refuses to
  load rules into an unreferenced anchor rather than report
  protection that does not exist. If pf itself is disabled, the
  helper says so; it does not flip the system switch unasked
  (`sudo pfctl -e` is the user's call, and note pf state does not
  survive reboot unless enabled via `/etc/pf.conf` load at boot —
  stock macOS loads pf.conf but leaves pf disabled until something
  enables it; the install step must decide this explicitly).
- Application Firewall: **detection + enable-fix only.** It is
  per-application and inbound-only (`socketfilterfw`); it cannot
  express a port/address block or outbound default-deny, so MICS
  never uses it for those. Per-app outbound filtering on macOS needs
  a NetworkExtension content filter — a separate, entitled,
  Apple-approved component, not part of this backend.
- A block matches protocol + peer port (+ peer address when known)
  for **all applications**, unlike the per-image Windows WFP filter.
  The UI says so at confirmation time. The anchor file
  `/etc/pf.anchors/com.kullworks.mics` must always exist while
  `pf.conf` references it — a missing file fails the whole pf.conf
  load — so install creates it empty and `firewall.reset` truncates
  it instead of deleting. Rules are refused (nothing persisted)
  while pf is disabled.
- Hosts IDS: the marked `# BEGIN MICS-IDS` section of `/etc/hosts`
  only, backup kept, cache flushed best-effort
  (`dscacheutil -flushcache`, `mDNSResponder` HUP).
- Hardening fixes: Application Firewall + stealth, Gatekeeper
  assessments, Remote Login off — each snapshot-first and reversible.
  FileVault (needs user password/recovery key) and SIP (Recovery
  only) have **no** fix button by design.

## Install (developer path, until signed packaging lands)

```sh
# 1. Reference the anchor (keep the backup):
sudo cp /etc/pf.conf /etc/pf.conf.mics-bak
cat packaging/macos/pf.conf.snippet | sudo tee -a /etc/pf.conf
sudo pfctl -f /etc/pf.conf
sudo pfctl -e        # explicit user decision, see above
# 2. Helper daemon (manual LaunchDaemon; product path is SMAppService):
sudo cp com.kullworks.mics.helper.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/com.kullworks.mics.helper.plist
# 3. Engine agent:
cp com.kullworks.mics.engine.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$UID ~/Library/LaunchAgents/com.kullworks.mics.engine.plist
```

## Uninstall (order matters)

`sudo sh uninstall-macos.sh [--purge-data]` (in the DMG and in
`/Library/Application Support/MICS/` after a PKG install) does this
in order: flush the pf anchor, remove the marked `/etc/hosts`
section, bootout the engine agent + helper daemon, remove the
`BEGIN MICS` … `END MICS` lines from `/etc/pf.conf` and reload it
(only if it still validates), delete the anchor file, plists,
support dir, logs and `/Applications/MICS.app`, and forget the PKG
receipt. Per-user data is kept unless `--purge-data`. Hardening
fixes are not reverted by the script — roll them back in MICS
first. An SMAppService daemon should also be unregistered from the
app (Settings → remove helper) before deleting it; a stale Login
Items entry can be removed in System Settings → General → Login
Items.

## Known limits

- Ad-hoc builds cannot use the SMAppService path (Developer ID +
  notarization + macOS 13+ required); they use Open Anyway plus the
  administrator-prompt LaunchDaemon fallback instead. That is the
  easiest no-subscription path, not a trusted signature: Gatekeeper
  still warns once, and no real-Mac verification (Intel or Apple
  Silicon) has happened yet.
- The DMG path records no authorized uid, so the helper's peer check
  is image-only there (see above); the PKG path records the console
  user's uid.
- Process Guard is a 2 s poll; EndpointSecurity-grade visibility
  needs a system extension with Apple-granted entitlements.
- `systemsetup -setremotelogin` may require Full Disk Access for the
  helper on newer macOS; refusals are reported verbatim.

