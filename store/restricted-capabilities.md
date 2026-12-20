# Restricted capabilities — justification for Partner Center

Restricted capabilities must be explained on the **Submission options** page of
the submission; Microsoft approves them per app during certification.
Sideloading needs no approval — this text is only for the Store.

Which capabilities the submitted package declares depends on the package shape
(`docs/DECISIONS.md` D-037/D-038):

| Shape | Declared | First submission? |
|---|---|---|
| `-ServiceMode None` (no packaged service; helper installed by the user with one UAC prompt) | `runFullTrust` only | **Yes — submit this first.** No administrator needed to install, no service capabilities to approve. |
| `-ServiceMode Packaged` (`desktop6:Service` = `MICSHelper`, LocalSystem, auto-start) | `runFullTrust`, `packagedServices`, `localSystemServices` | Later, only if the no-service shape proves limiting. Needs an administrator to install and approval for both service capabilities. |

## Paste-ready justification — first submission (`runFullTrust` only)

> MICS — Machine Intel Cyber Security is a defensive security tool for Windows,
> packaged as a full-trust Win32 (Desktop Bridge) app, which is why it declares
> runFullTrust. It scans user-selected files and folders with YARA rules,
> monitors running processes and network connections, checks installed
> software against known-vulnerability feeds, and reports Windows hardening
> posture. These require native Win32 APIs that are not available to an
> AppContainer app. The package declares no service and no other restricted
> capability. Privileged changes (firewall rules, hosts-file protection,
> hardening toggles) are performed only at the user's request by a separate
> helper service the user explicitly installs with one UAC prompt from
> Settings; every operation is written to an audit log before it runs and can
> be undone from the app. The app has no account, no telemetry and no cloud
> backend, never disables Windows Defender or SmartScreen, adds no certificate
> to any trust store, and installs no driver. Source code is public under
> GPL-3.0-or-later.

## Paste-ready justification — `Packaged` shape (only if submitted)

Use the paragraph above, then add one paragraph per extra capability:

**`packagedServices`**

> packagedServices is requested so the Store package can register its
> privileged helper, MICSHelper (desktop6:Service), at install time instead of
> asking the user to install it separately. The helper is the same binary as
> the app's engine (mics-engine.exe, "helper-service" argument) and exposes a
> closed operation set over a local named pipe: write the hosts file inside
> its own marked section, add/remove firewall rules whose names it owns, and
> apply a small set of hardening toggles with a snapshot taken before each
> change. Every operation is appended to %PROGRAMDATA%\MICS\logs\priv.log
> before it executes, and all changes are reversible from the app. Without
> this capability the packaged product cannot perform the firewall/hosts/
> hardening features it exists for.

**`localSystemServices`**

> localSystemServices is requested because MICSHelper must run as LocalSystem:
> writing the system hosts file, managing Windows Firewall rules and applying
> machine-wide hardening settings are operations Windows reserves for the
> system account, and running the helper as LocalSystem is what lets those
> user-approved operations proceed without a UAC prompt every time. The
> service accepts only the closed, audited operation set described above from
> the app's own pipe; it has no network listener, downloads nothing, and never
> disables Windows Defender, SmartScreen or any other security product.

## Notes for certification (paste into the certification-notes box)

> MICS is a defensive security tool. This package declares no service and one
> restricted capability, runFullTrust (justified above). Scanning, detection
> and reporting work immediately after install, with no administrator rights.
>
> To test privileged features: Settings → Engine → Install helper (one UAC
> prompt), then apply a hosts or firewall change from the app and undo it from
> the same screen. The helper (MICSHelper, LocalSystem) writes each operation
> to %PROGRAMDATA%\MICS\logs\priv.log before running it. Settings → Engine →
> Uninstall helper removes it. Uninstalling the package deliberately keeps the
> state folder (quarantine + audit log) so a reinstall does not lose evidence.
>
> The app never disables Windows Defender or SmartScreen, never adds a
> certificate to a trust store, and installs no driver. No account, no
> telemetry: the only outbound requests are the public threat-intelligence
> feeds visible in Settings (StevenBlack hosts list, CISA KEV, botvrij.eu
> hash list, ipdeny.com country zones; NVD only when the user starts a
> vulnerability scan) and a payload-free connectivity probe.
>
> Right-clicking a file, folder or drive in Windows 11 Explorer shows a
> "Scan with MICS" entry (and sub-commands). It is declared in the package
> manifest (comServer + fileExplorerContextMenus) and implemented by
> mics_shell.dll inside the package; it only launches the app with the
> selected path, and the classic menu keeps working on Windows 10.
> Privacy policy: https://github.com/ibraimfarag/MIF/blob/main/docs/PRIVACY.md
> Source: https://github.com/ibraimfarag/MIF (GPL-3.0-or-later).
