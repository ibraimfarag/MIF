# Platform parity — Windows / macOS / Linux

Honest matrix. **Windows is the product.** macOS and Linux now have a
real, read-only platform backend, unix IPC + privileged-helper work,
full packaging (AppImage/DEB/RPM/tar.gz, DMG/PKG incl. universal) and
Release-workflow legs that build and test the engine natively per
architecture. All of that is **implemented, pending real-machine/Actions
verification**: no green Actions run and no install on a real Mac or
Linux machine has been recorded yet, and nothing in this document may
be quoted as "MICS supports macOS/Linux" until the gates in §3 are
closed with that evidence.

Status words: **Real** = implemented and exercised · **Detection** = reads
and reports state, changes nothing · **Refused** = returns an explicit
unsupported error · **Missing** = not implemented · **Pending
verification** = implemented, but not yet exercised on a real machine
or a green Actions run.

## 1. Matrix

| Capability | Windows | macOS | Linux |
|---|---|---|---|
| UI (Flutter) | Real (`windows/`) | Scaffold committed (`macos/`), built by the Release leg; pending verification on a real Mac | Scaffold committed (`linux/`), built by the Release leg; pending verification on a real Linux desktop |
| Tray / Quick Control | Real (UI, `tray_manager`) | UI-owned; plugin supports macOS, unverified | UI-owned; plugin support varies by desktop, unverified |
| Notifications | Engine toast + UI alert window | UI-owned only; engine toast is Windows-only | UI-owned only; engine toast is Windows-only |
| Engine IPC | Named pipe (Windows) | Unix socket transport implemented (parallel platform work), pending verification | Unix socket transport implemented (parallel platform work), pending verification |
| Privileged helper | LocalSystem service, ACL'd pipe | SMAppService/LaunchDaemon helper implemented; app registers it (macOS 13+, Developer ID build), peer-uid+image checked socket; pending verification | polkit/systemd helper implemented (parallel platform work); packaging installs `packaging/linux/` unit/policy when present; pending verification |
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
| Firewall rules / default-deny | Real (COM + WFP persistent filters) | Implemented via helper-owned pf anchor; refused while pf disabled/unreferenced; pending real-Mac verification | Implemented via helper-owned nft table; pending real-machine verification |
| One-click connection block | Real (`fw.wfp.block`) | Implemented (protocol+port+address, all applications — not per-app); pending verification | Implemented (same scope); pending verification |
| Hardening fixes | Real (snapshot + reversible) | Implemented via helper (App Firewall+stealth, Gatekeeper, Remote Login off; FileVault/SIP have no fix by design); pending verification | Implemented via helper; pending verification |
| Guard (process rules) | ETW + sysinfo poll | Poll-based guard implemented; pending verification | Poll-based guard implemented; pending verification |
| Canaries / correlator | Real | Portable logic; unix wiring pending verification | Same |
| Scanner (YARA/IOC) | Real | Portable crates; unix wiring pending verification, quarantine key is DPAPI (see below) | Same |
| Quarantine / secrets at rest | DPAPI machine scope | **Missing** — needs Keychain (macOS) | **Missing** — needs Secret Service / keyring |
| Signature verification | WinTrust/Authenticode | **Missing** — needs `codesign` verification | **Missing** — distro-dependent |
| Single instance | Named mutex/object | Implemented (flock beside the IPC socket); pending verification | Implemented (same); pending verification |
| Auto-update | Real (signed manifest) | **Refused** in-engine (`update.check`/`apply` bail); update by installing the newer DMG/PKG — no signed macOS feed yet | **Refused** in-engine; update via package |
| App icon | `assets/icons/mics.ico` | `assets/icons/mics.icns` + AppIcon asset catalog, generated from `Desktop.png` by `scripts/make-icons.sh` | hicolor PNG set `assets/icons/png/mics-<size>.png`, same generator |
| Packaging | Installer / MSIX / portable | `scripts/package-macos.sh`: DMG/PKG for arm64, x64 and universal, engine bundled (required, `--ui-only` is explicit), **unsigned** by default; pending verification | `scripts/package-linux.sh`: AppImage/DEB/RPM/portable tar.gz for x64 and arm64, engine bundled (required, `--ui-only` is explicit), **unsigned**; pending verification |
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
- `scripts/package-macos.sh`, `scripts/package-linux.sh` — §4/§5. Both
  bundle the engine and refuse a UI-only artifact unless `--ui-only` is
  passed (the artifact name then says so), write SHA-256 checksums, and
  install privileged-helper files from `packaging/` when they exist
  (`packaging/README.md` is the contract: systemd unit + polkit policy
  + tmpfiles/sysusers on Linux, LaunchDaemon plist + SMAppService
  plists on macOS; DEB/RPM maintainer scripts and the PKG postinstall
  enable/bootstrap them). Linux produces AppImage, DEB, RPM and a
  portable tar.gz per native arch (x64/arm64); macOS produces DMG and
  PKG for arm64, x64 and universal (lipo-verified, never assumed).
- `assets/icons/mics.icns`, `assets/icons/mics.png`,
  `assets/icons/png/mics-<size>.png` and the macOS AppIcon catalog —
  generated from `assets/icons/Desktop.png` by `scripts/make-icons.sh`
  and committed, so packaging does not depend on the generator running.
- `.github/workflows/release.yml` — manual-only (`workflow_dispatch`);
  the macOS (arm64/Intel/universal) and Linux (x64/arm64) legs build
  the UI, run `cargo test --release` and build the engine natively,
  then package through the same scripts a human runs locally. They are
  not `continue-on-error` and not UI-only; a draft release is created
  only when the `create_draft_release` input is ticked. **No green run
  of these legs has been recorded yet** — that is a §3 gate, not a
  claim this document makes.

Notifications/tray: the UI owns both on every platform
(`NOTIFICATION_OWNER`/`TRAY_OWNER` in `platform::unix`). The engine must
not grow a per-OS notification path; `crate::notify` (toast/sound) stays
Windows-only.

## 3. Gates before "macOS/Linux supported" may be claimed

Implemented is not verified. In dependency order:

1. **Green Actions run.** Ibrahim runs Release manually
   (`workflow_dispatch` only — nothing here runs on push); the macOS
   arm64/Intel/universal and Linux x64/arm64 legs must go green end to
   end: UI build, `cargo test --release`, engine build, packaging,
   checksums. Until that run exists, "the engine builds on unix" is a
   code-reading claim, not evidence.
2. **Real-machine verification.** Install and run on an actual Mac
   (Intel and Apple Silicon, plus the universal artifact on both) and
   at least one Debian-family and one RPM-family Linux (x64 and
   arm64): audit, connections, interfaces, tray, notifications, IPC
   peer checks, helper install/enable/remove, and that uninstall
   removes exactly our rules/unit/daemon and nothing else. Parser unit
   tests on Windows and green runners are necessary, not sufficient.
3. **Privileged enforcement.** Firewall rules / default-deny and
   one-click block are implemented but stay **pending verification**
   until the helper owns the pf anchor / nft table on a real machine
   with the same "only our rules, removable on uninstall" contract
   as WFP.
4. **Secrets at rest.** Keychain / Secret Service replacement for DPAPI
   before quarantine or stored credentials ship on unix.
5. **Hardening fixes, guard, scanner wiring, signature verification,
   single instance, auto-update** — each moves from Missing/Refused to
   Real only with its own real-machine evidence, per the matrix.
6. **Update channel + signing** (§4/§5) before any public download.
   Unsigned DMG/PKG/AppImage/DEB/RPM artifacts are previews with
   checksums, and the download page must say exactly that.

## 4. macOS signing and notarization (release owner, manual)

Prerequisites: paid Apple Developer Program membership; a
**Developer ID Application** certificate (for the .app/DMG) and, for PKG,
a **Developer ID Installer** certificate, both in the build Mac's keychain;
an app-specific password or App Store Connect API key for `notarytool`.

The script signs inside-out (nested frameworks/dylibs, engine, then
the app with `macos/Runner/Release.entitlements` — no App Sandbox:
the app must reach `/var/run/mics/helper.sock`, spawn the engine and
scan the disk) with hardened runtime + timestamp, and signs the DMG.
Without an identity it ad-hoc signs instead, so the signature is
valid but Gatekeeper/SMAppService still refuse it.

```sh
# 1. Sign during packaging (hardened runtime is set by the script):
MICS_MACOS_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
MICS_MACOS_INSTALLER_IDENTITY="Developer ID Installer: <Name> (<TEAMID>)" \
  scripts/package-macos.sh --dmg --pkg --arch universal

# 2. Notarize (credentials via a stored keychain profile, never in
#    the repo or CI logs). Submit the DMG and the PKG separately:
xcrun notarytool store-credentials mics-notary \
  --apple-id <apple-id> --team-id <TEAMID>   # prompts for app password
xcrun notarytool submit dist/macos/MICS-<version>-macos-<arch>.dmg \
  --keychain-profile mics-notary --wait
xcrun notarytool submit dist/macos/MICS-<version>-macos-<arch>.pkg \
  --keychain-profile mics-notary --wait

# 3. Staple both tickets so Gatekeeper works offline, then verify.
#    Note the app inside a stapled DMG carries no ticket of its own
#    once copied out; Gatekeeper then checks online. Stapling the
#    .app itself requires notarizing a zip of the app before DMG
#    creation — do that if offline first-launch from the DMG matters.
xcrun stapler staple dist/macos/MICS-<version>-macos-<arch>.dmg
xcrun stapler staple dist/macos/MICS-<version>-macos-<arch>.pkg
spctl --assess --type open --context context:primary-signature -v \
  dist/macos/MICS-<version>-macos-<arch>.dmg
spctl --assess --type install -v dist/macos/MICS-<version>-macos-<arch>.pkg
codesign --verify --deep --strict --verbose=2 /Applications/MICS.app
```

PKG variant: set `MICS_MACOS_INSTALLER_IDENTITY` and the script signs
the product archive with `productbuild --sign`; then notarize + staple
the `.pkg` the same way. Notarization itself is deliberately not in
the script: it needs Apple credentials, which is a release decision.
Ad-hoc artifacts trigger Gatekeeper blocks, cannot register the
SMAppService helper, and are for local testing only. Universal is a first-class artifact now
(`scripts/package-macos.sh --arch universal`): the engine is built for
both targets and lipo'd, and the script verifies with `lipo -archs`
that the UI binary really is fat before naming anything universal —
single-arch artifacts are thinned from the same bundle. Which of
arm64/x64/universal gets published is still a release decision.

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

