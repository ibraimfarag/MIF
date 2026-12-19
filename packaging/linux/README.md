# MICS on Linux — privileged helper packaging

Status: **implemented, pending real-machine verification.** The
helper daemon (`mics-engine helper-service`), the user engine
(`mics-engine service`), the polkit install/uninstall actions and
the DEB/RPM maintainer scripts are wired, but nothing here has been
verified on a real distribution yet. Do not quote this as "MICS
supports Linux" — see `docs/PLATFORM-PARITY.md`.

## Pieces

| file | installs to | purpose |
|---|---|---|
| `mics.sysusers.conf` | `/usr/lib/sysusers.d/mics.conf` | `mics` group: members may connect to the helper socket |
| `mics.tmpfiles.conf` | `/usr/lib/tmpfiles.d/mics.conf` | `/run/mics` (0750 root:mics) at boot |
| `mics-helper.service` | `/usr/lib/systemd/system/` | root helper daemon, sandboxed (CAP_NET_ADMIN only) |
| `com.kullworks.mics.helper.policy` | `/usr/share/polkit-1/actions/` | polkit: admin auth for `pkexec mics-engine install-helper` / `uninstall-helper` (exact binary + argv1 annotations) |
| `mics-engine.service` | `/usr/lib/systemd/user/` | unelevated engine |
| `mics.desktop` | `/etc/xdg/autostart/` | UI autostart — **tray and notifications are the UI's**, never the daemon's |

The engine's user must be added to the `mics` group
(`usermod -aG mics <user>`, effective next login; the DEB/RPM
postinst and the polkit install step do this for the installing
user). Day-to-day operations go over `/run/mics/helper.sock`
(0660 root:mics) and never prompt; the helper additionally checks
peer credentials and that the caller is the MICS engine image.
polkit covers only installing/removing the helper itself.
Firewall state persists in `/var/lib/mics/firewall-state.json` and
is re-applied by the helper at startup, so blocks and default-deny
survive a reboot.

## Enforcement ownership

- Firewall: exactly one nftables table, `inet mics`, rewritten
  atomically by the helper. `nft list table inet mics` shows
  everything MICS enforces; `nft delete table inet mics` removes it
  all. No other table is touched.
- ufw/firewalld: detected and respected. MICS block rules (drop-only)
  compose with them. Outbound default-deny is **refused** while either
  is active — they own the default policy, and a MICS drop chain would
  silently override their allow rules. Use their outgoing-default
  setting, or disable them and use MICS default-deny.
- A block matches protocol + peer port (+ peer address when known) for
  **all applications** — nftables cannot match an image path the way
  Windows WFP can. The UI says so at confirmation time.
- Hosts IDS: the marked `# BEGIN MICS-IDS` section of `/etc/hosts`
  only; the rest of the file is preserved, a `hosts.mics-bak` backup
  is kept, and the DNS cache flush is best-effort
  (`resolvectl flush-caches`). NetworkManager may rewrite
  `/etc/hosts`; the audit notices if the section vanished.
- Hardening drop-ins: `/etc/ssh/sshd_config.d/01-mics.conf` (01- because sshd takes the first value obtained; a 99- file loses to `50-cloud-init.conf`),
  `/etc/sysctl.d/99-mics.conf` — MICS-owned files, removed by rollback.

## Install (manual, until packaging lands)

```sh
sudo systemd-sysusers /usr/lib/sysusers.d/mics.conf
sudo systemd-tmpfiles --create /usr/lib/tmpfiles.d/mics.conf
sudo usermod -aG mics "$USER"   # re-login afterwards
sudo systemctl daemon-reload
sudo systemctl enable --now mics-helper
systemctl --user enable --now mics-engine
```

## Uninstall (order matters)

Enforcement outlives the UI by design, so remove it **before**
stopping the helper, or blocks stay with nothing left to lift them:

The DEB/RPM remove scripts and Settings → Engine → Remove helper
do steps 1–3 themselves. Manually, the order is:

1. In MICS: `firewall.reset` and clear the hosts blocklist, or manually:
   `sudo nft delete table inet mics` and delete the
   `# BEGIN MICS-IDS` … `# END MICS-IDS` section from `/etc/hosts`.
2. Roll back any hardening fixes, or delete the `01-mics.conf` / `99-mics.conf`
   drop-ins and reload `ssh`/`sshd`.
3. `sudo systemctl disable --now mics-helper`,
   `systemctl --user disable --now mics-engine`.
4. Delete the unit/policy/autostart files above and `/run/mics`;
   optionally `sudo groupdel mics`.

## Known limits

- The engine image check is path identity, not a code signature
  (no signed-package story on unix yet). A group member's other
  binaries are refused; a same-user process that can overwrite the
  installed engine binary could impersonate it, but could equally
  replace the helper's own binary.
- Process Guard is a 2 s poll; short-lived processes between polls
  are missed. eBPF/audit-grade visibility is a separate component.
- Not verified on a real Debian-family or RPM-family machine yet.
