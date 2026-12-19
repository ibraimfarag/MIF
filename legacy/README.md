# MICS Legacy UI

The lightweight Windows UI for machines the Flutter app cannot serve:
**WinForms on .NET Framework 4.5** (Windows 7 and later), x86 by default,
built with the `csc.exe` that ships with the framework — no NuGet, no SDK,
no downloads. © 2026 KullWorks.

## Build

```powershell
.\legacy\build.ps1            # x86 -> legacy\bin\x86\MICS-Legacy.exe
.\legacy\build.ps1 -Arch x64  # x64 -> legacy\bin\x64\MICS-Legacy.exe
```

The script verifies the PE machine type of the produced exe
(`0x014C` for x86, `0x8664` for x64) and prints its size and SHA-256.
`scripts/make-legacy.ps1` calls this and stages the portable/installer
bundle next to `mics-engine.exe`.

## How it talks to the engine

JSON-RPC 2.0, one JSON document per line, over the named pipe
`\\.\pipe\mics_engine` — the same protocol as the main UI. If that pipe is
refused (the LocalSystem boot watchdog owns it), it falls back to
`\\.\pipe\mics_engine_ui`, and if nothing serves either pipe it starts
`mics-engine.exe service --parent <pid>` itself (beside the exe, or the dev
layout `engine/target/release`). The pipe server's image is verified to be
`mics-engine.exe` before any request is sent. Push notifications
(`alert` / `event` / `progress`) drive the custom notification card, job
progress and settings sync. Quitting stops only an engine this app started
(ownership decided by `status.pid`).

`MICS-Legacy.exe --scan <path>` opens the Scanner on that path.
`MICS-Legacy.exe --selftest` attaches to a running engine, pings it, writes
the verdict to `%TEMP%\mics-legacy-selftest.txt` and exits 0/1 — it starts
nothing and shows no window.

## Screens

Dashboard, Audit, Scanner (jobs + quarantine), Network & Firewall
(connections, interfaces, rules, default-deny, country block, WFP, IDS,
GeoIP), Guard (rules, canary, alert noise), Hardening (apply/rollback,
helper, autostart, lab, Explorer menu), Intel & Updates (sync, vulnerability
scan, update check/download/apply, crash reports), Incidents, Settings.
Every control calls a real dispatcher method; Arabic/English and dark/light
are persisted through `settings.set`. Closing hides to the tray only when
`close_to_tray` is on.

## Known limit

A second launch tries the engine handover (`app.activate`), but the engine
only accepts that from `mics_app.exe` (or a same-signer image /
`MICS_APP_PATH`). Until the engine also names `MICS-Legacy.exe`, the second
launch says the app is already running instead of raising the window.
