# Platform parity — Windows / macOS / Linux

Honest matrix. **Windows is the product.** macOS and Linux have a real,
read-only platform backend and packaging scripts, but the engine as a
whole does not yet build or run there, and nothing in this document may be
quoted as "MICS supports macOS/Linux" until the blockers in §3 are closed
and verified on real machines.

Status words: **Real** = implemented and exercised · **Detection** = reads
and reports state, changes nothing · **Refused** = returns an explicit
unsupported error · **Missing** = not implemented.

## 1. Matrix

| Capability | Windows | macOS | Linux |
|---|---|---|---|
| UI (Flutter) | Real (`windows/`) | Folder scaffolded (`macos/`), unbuilt on a Mac | Folder scaffolded (`linux/`), unbuilt on Linux |
| Tray / Quick Control | Real (UI, `tray_manager`) | UI-owned; plugin supports macOS, unverified | UI-owned; plugin support varies by desktop, unverified |
| Notifications | Engine toast + UI alert window | UI-owned only; engine toast is Windows-only | UI-owned only; engine toast is Windows-only |
| Engine IPC | Named pipe `\\.\pipe\mics_engine` | **Missing** — no unix socket transport yet | **Missing** — no unix socket transport yet |
| Privileged helper | LocalSystem service, ACL'd pipe | **Missing** (needs SMAppService daemon) | **Missing** (needs polkit/systemd service) |
| Process snapshot | Real (sysinfo + Win32) | Real (`platform::unix::process_snapshot`, sysinfo) | Real (same) |
| Connections list | Real (IP Helper tables, owner pid) | Real via `lsof -F` parsing; other users' processes limited unelevated | Real via `/proc/net/*` + inode→pid; other users' rows have pid 0 unelevated |
| Interface counters | Real (`GetIfTable2`) | sysinfo counters + `ifconfig` UP state; no link speed (reported 0 = unknown) | Real (`/sys/class/net`, incl. link speed) |
| Audit: endpoint protection | Defender RTP/PUA | Detection: Gatekeeper (`spctl`), SIP (`csrutil`) | Detection: SELinux mode, AppArmor/ClamAV presence (enforcement unknown unelevated) |
| Audit: firewall state | Real (COM API, 3 profiles) | Detection: Application Firewall (`socketfilterfw`), pf state unknown without root | Detection: ufw / firewalld / nftables / iptables, root-gated states reported unknown |
| Audit: remote access | RDP | Detection: sshd process, Remote Login | Detection: sshd process, `PermitRootLogin`/`PasswordAuthentication` |
| Audit: SMB1 | Real | Unknown (not readable unelevated) | Detection: Samba `min protocol` |
| Audit: elevation policy | UAC | Detection: admin-group size | Detection: `NOPASSWD` sudo rules when sudoers is readable, else unknown |
| Audit: admins | Real | Detection: `dscl` admin group | Detection: sudo/wheel group + uid-0 accounts |
| Audit: hosts file | Real | Real (`/etc/hosts`, sinkhole-aware) | Real (same) |
| Audit: remote-access tools | Real | Detection: running processes | Detection: running processes |
| Startup inventory | Real | LaunchAgents (user + system) | XDG autostart `.desktop` (user + system) |
| Scheduled inventory | Task Scheduler | LaunchDaemons + user crontab | systemd timers + `/etc/crontab` + user crontab |
| Software inventory | Registry uninstall hives | `/Applications` (+ version when Info.plist is XML; binary plists give empty version) | `dpkg-query` or `rpm`; other distros refused with an error |
| Firewall rules / default-deny | Real (COM + WFP persistent filters) | **Refused** — no privileged helper / pf anchor owner yet | **Refused** — no privileged helper / nft table owner yet |
| One-click connection block | Real (`fw.wfp.block`) | **Refused**; connection rows carry no block spec | **Refused**; same |
| Hardening fixes | Real (snapshot + reversible) | **Missing** (findings carry `fix_available: false`) | **Missing** (same) |
| Guard (process rules) | ETW + sysinfo poll | **Missing** (poll design is portable; not wired) | **Missing** (same) |
| Canaries / correlator | Real | Portable logic, not wired to a unix engine build | Same |
| Scanner (YARA/IOC) | Real | Portable crates, not wired; quarantine key is DPAPI (see below) | Same |
| Quarantine / secrets at rest | DPAPI machine scope | **Missing** — needs Keychain (macOS) | **Missing** — needs Secret Service / keyring |
| Signature verification | WinTrust/Authenticode | **Missing** — needs `codesign` verification | **Missing** — distro-dependent |
| Single instance | Named mutex/object | **Missing** — needs lockfile/flock design | **Missing** — same |
| Auto-update | Real (signed manifest) | **Missing** | **Missing** |
| Packaging | Installer / MSIX / portable | `scripts/package-macos.sh`: DMG/PKG, **unsigned** by default | `scripts/package-linux.sh`: AppImage/DEB/RPM, **unsigned** |
| Signing | Self-signed today; Store/MSIX path separate | Developer ID + notarization: manual, §4 | GPG repo signing: manual, §5 |

## 2. What was added for unix (and where)

- `engine/src/platform/unix/mod.rs` — `UnixCollectors: PlatformCollectors`
  plus `process_snapshot()`. No `std::os::unix`, no `cfg(target_os)`:
  OS differences are runtime matches, so parsers and unit tests compile
  and run on the Windows build machine. The module is linked only under
  `cfg(unix)` (`engine/src/platform/mod.rs`, which also adds a
  `BackendCollectors` alias + `collectors()` factory per OS).
- `engine/src/platform/unix/firewall.rs` — pf / Application Firewall /
  ufw / firewalld / nftables / iptables **detection**; every mutation
  (`block_connection`, `set_default_deny`) is refused with the missing
  privileged helper named.
- `engine/Cargo.toml` — `windows`, `windows-dpapi`, `ferrisetw` moved
  under `[target.'cfg(windows)'.dependencies]` so a unix build does not
  try to compile Win32 crates. Versions/features unchanged.
- `macos/`, `linux/` — Flutter platform folders
  (`flutter create --platforms=macos,linux`, org `com.kullworks`, so the
  macOS bundle id is `com.kullworks.micsApp` and the Linux application
  id `com.kullworks.mics_app` — confirm before signing;
  changing it after notarization/distribution is painful).
- `scripts/package-macos.sh`, `scripts/package-linux.sh` — §4/§5.

Notifications/tray: the UI owns both on every platform
(`NOTIFICATION_OWNER`/`TRAY_OWNER` in `platform::unix`). The engine must
not grow a per-OS notification path; `crate::notify` (toast/sound) stays
Windows-only.

## 3. Blockers before "macOS/Linux supported" may be claimed

In dependency order:

1. **Engine does not compile on unix yet.** Outside `platform/`, modules
   still reference Windows unconditionally: callers of
   `platform::windows::collectors::WindowsCollectors`
   (`dispatcher.rs`, `main.rs`, `hardening/`, `reports/`, `vulns/`) must
   switch to `platform::collectors()`; `firewall/` (COM/WFP), `notify/`
   (toast), `privileged/` (service + pipe ACL), `guard/etw.rs`,
   `secrets.rs` + `scanner/quarantine.rs` (DPAPI), `selfcheck.rs`,
   `explorer.rs`, and signature/single-instance/pipe helpers under
   `platform/windows/` each need a cfg gate or a unix counterpart.
2. **IPC transport.** Named pipe → unix domain socket (engine + Dart
   `pipe_client.dart`), with peer-credential checks equivalent to the
   pipe ACL (`SO_PEERCRED` on Linux, `getpeereid` on macOS).
3. **Privileged helper.** macOS SMAppService daemon / Linux
   polkit+systemd service owning pf anchor / nft table, with the same
   "only our rules, removable on uninstall" contract as WFP.
4. **Secrets at rest.** Keychain / Secret Service replacement for DPAPI
   before quarantine or stored credentials ship on unix.
5. **Real-machine verification.** Build + run on an actual Mac (Intel and
   Apple Silicon) and at least one Debian-family and one RPM-family
   Linux; exercise audit, connections, interfaces, tray, notifications.
   Parser unit tests on Windows are necessary, not sufficient.
6. **Icon.** Only `assets/icons/mics.ico` exists; macOS needs an
   `.icns`/asset catalog and Linux a PNG (`assets/icons/mics.png` is what
   `package-linux.sh` looks for). Generated scaffolds carry Flutter's
   default icon and the product name `mics_app` until replaced.
7. **Update channel + signing** (§4/§5) before any public download.

## 4. macOS signing and notarization (release owner, manual)

Prerequisites: paid Apple Developer Program membership; a
**Developer ID Application** certificate (for the .app/DMG) and, for PKG,
a **Developer ID Installer** certificate, both in the build Mac's keychain;
an app-specific password or App Store Connect API key for `notarytool`.

```sh
# 1. Sign during packaging (hardened runtime is set by the script):
MICS_MACOS_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
  scripts/package-macos.sh --dmg

# 2. Notarize the DMG (credentials via a stored keychain profile, never
#    in the repo or CI logs):
xcrun notarytool store-credentials mics-notary \
  --apple-id <apple-id> --team-id <TEAMID>   # prompts for app password
xcrun notarytool submit dist/macos/MICS-<version>-macos-<arch>.dmg \
  --keychain-profile mics-notary --wait

# 3. Staple the ticket so Gatekeeper works offline, then verify:
xcrun stapler staple dist/macos/MICS-<version>-macos-<arch>.dmg
spctl --assess --type open --context context:primary-signature -v \
  dist/macos/MICS-<version>-macos-<arch>.dmg
```

PKG variant: sign the component with the Installer identity
(`pkgbuild --sign "Developer ID Installer: …"` or `productsign`), then
notarize + staple the `.pkg` the same way. The script deliberately does
not do this: it would need the identity and credentials wired in, which
is a release decision. Unsigned artifacts trigger Gatekeeper blocks and
are for local testing only. A universal (arm64 + x86_64) build is also a
release decision (`flutter build macos` per-arch + `lipo`, and the engine
built for both targets); the script packages the host arch and says so in
the filename.

## 5. Linux signing (release owner, manual)

There is no central gatekeeper; signing is about repository trust:

- **DEB**: publish through an apt repository whose `Release` file is
  GPG-signed (`reprepro`/`aptly` do this); users add the repo key.
  `dpkg-sig` per-package signatures exist but apt does not verify them by
  default — do not present them as equivalent.
- **RPM**: sign packages with `rpm --addsign` (GPG key in `~/.rpmmacros`)
  and sign repo metadata (`createrepo_c` + `gpg --detach-sign repomd.xml`);
  users import the public key.
- **AppImage**: optional embedded signature via `appimagetool --sign`
  (GPG). Most users never verify it; publish SHA-256 checksums alongside
  every artifact regardless of format.

Keys never live in this repo or in the packaging scripts. Until a signed
repo exists, Linux artifacts are unsigned downloads with checksums, and
the download page must say exactly that.
