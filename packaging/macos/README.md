# MICS on macOS — privileged helper packaging

Status: **design + plists, not yet a shipped installer.** The engine
binary still needs its `helper` and `serve` subcommands wired
(`engine/src/platform/unix/helper.rs::serve_forever` is the daemon
body), the app is unsigned, and nothing here has been verified on a
real Mac. Do not quote this as "MICS supports macOS" — see
`docs/PLATFORM-PARITY.md`.

## Pieces

| file | destination | purpose |
|---|---|---|
| `com.kullworks.mics.helper.plist` | `MICS.app/Contents/Library/LaunchDaemons/` | root helper daemon via SMAppService |
| `com.kullworks.mics.engine.plist` | `~/Library/LaunchAgents/` | unelevated engine |
| `pf.conf.snippet` | appended to `/etc/pf.conf` (backup first) | makes pf evaluate the MICS anchor |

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
  `/var/run/mics/helper.sock`; peer-credential checking
  (`getpeereid`) needs a `libc` dependency the engine does not carry
  yet, so the interim gate is directory/socket permissions. See
  `helper.rs` module docs.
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
  The UI says so at confirmation time.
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

1. In MICS: `firewall.reset` + clear the hosts blocklist, or manually
   `sudo pfctl -a com.kullworks.mics -F rules`,
   `sudo rm /etc/pf.anchors/com.kullworks.mics`, and delete the
   marked section from `/etc/hosts`.
2. Roll back hardening fixes if desired.
3. Unregister the daemon (SMAppService `unregister()`, or
   `sudo launchctl bootout system/com.kullworks.mics.helper` +
   delete the plist) and the engine agent.
4. Remove the `BEGIN MICS` … `END MICS` lines from `/etc/pf.conf`
   and reload: `sudo pfctl -f /etc/pf.conf`.

## Known limits

- Unsigned builds cannot use the SMAppService path; no real-Mac
  verification (Intel or Apple Silicon) has happened yet.
- Process Guard is a 2 s poll; EndpointSecurity-grade visibility
  needs a system extension with Apple-granted entitlements.
- `systemsetup -setremotelogin` may require Full Disk Access for the
  helper on newer macOS; refusals are reported verbatim.
