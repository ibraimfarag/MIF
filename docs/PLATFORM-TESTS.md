# Platform tests — what is actually proven, per OS

Manual workflow: **Platform tests (manual, test-only)**
(`.github/workflows/platform-tests.yml`). It never creates a tag, draft,
release, package upload, or Store submission. Each job uploads a
`platform-test-<os>-<arch>` artifact: logs, `qa-contract.json`, the visual
gate PNGs, and a real screenshot of the app on that runner's desktop
(`build/screenshots/`, with `os.txt` naming the exact OS).

## Coverage per job

| Job | Runner (exact OS) | What runs |
|---|---|---|
| Windows x64 | `windows-latest` = Windows **Server 2025** x64 | Flutter analyze + full widget/unit tests, Rust tests + Clippy, release builds, PE arch check, **engine contract: all 80 RPC methods** over the shipped named pipe, visual gate (every screen, light+dark), helper protocol probe, firewall COM probe (create/read/remove a real rule), real app screenshot |
| Windows ARM64 | `windows-11-arm` = Windows **11 client** ARM64 | same as above, native ARM64 |
| Linux x64 / ARM64 | Ubuntu 24.04 / Ubuntu 24.04 ARM | same test suites, engine contract over stdio `serve` (same dispatcher), visual gate, DEB + tar packaging smoke with engine bundled, real app screenshot under Xvfb |
| macOS Intel / Apple Silicon | macOS 15 Intel / macOS 15 ARM64 | same test suites, engine contract over stdio, visual gate, DMG packaging smoke (ad-hoc signed), real app screenshot (`screencapture`; TCC may limit it to wallpaper on hosted runners — the visual gate PNGs are the reliable visual proof) |
| Legacy x86 / x64 | modern hosted Windows | Win7-target build, PE arch + subsystem ≤ 6.1 ceiling, staged engine + Legacy `--selftest`, Legacy UI screenshot **on modern Windows, labelled as such** |

The engine contract (`qa/contract.dart`, registry `qa/methods.json`) covers
every one of the 80 JSON-RPC methods: pure/read/sandbox methods execute for
real against an isolated data dir; mutating/network/desktop methods run
refusal cases or carry a recorded skip reason (17 rows). Plus scan,
settings round-trip, and crash-report scenarios across real processes.
The UI sweep (`test/ui_screens_test.dart`, `test/ui_shell_test.dart`) taps
every control in the committed ledger (178 controls, 15 screens + shell +
tray) against a fake engine; the visual gate paints 19 surfaces (15
screens, network-interfaces, shell, alert card, tray) in both palettes.
Performance and Lab were added to both gates on 2026-12-20 — they had
fallen out of every list.

## Minutes

Measured runs:

- 50669403682 (before contract/visual/screenshot steps): **39.6 min
  wall, 183.8 summed job-minutes** across 9 jobs.
- 50686017183 (full coverage, first green): **42.5 min wall, 152.1
  summed job-minutes** (Windows x64 42.4 cold-cache long pole; Linux
  x64/ARM64 8.8 each once the cargo cache hit). All 8 platform jobs +
  summary green; real screenshots captured on Windows 11 ARM64,
  Windows Server 2025 x64, macOS 15.8.3 Intel + Apple Silicon,
  Ubuntu 24.04 x64 + ARM64, and the Legacy UI on modern Windows.

The repo is public, so standard hosted runners are free; the summed
figure is what would be billed on a private repo (macOS minutes bill at
a multiplier there). Optimisations in place: cargo registry +
`engine/target` cache per OS/arch (restore + always-save, so a failed
job still seeds the next run), Flutter SDK cache, release-profile
tests/Clippy sharing artifacts with the shipped binary the contract and
screenshot run, `fail-fast: false` so one platform never hides another's
result. Jobs run in parallel; wall clock is the slowest job.

## Explicitly not proven here (untestable on hosted runners)

- **Windows 7 / 8 / 8.1 real boot**: GitHub has no such runner, Microsoft
  no longer offers Win7/8 eval media or dev VMs, and caching a licensed
  Windows image in Actions is not something we have rights to. Legal
  route: a local Hyper-V/VMware VM from the owner's own licence or a
  Visual Studio subscription, network-isolated, optionally a private
  manual-only self-hosted runner. Until then Legacy proof is
  compatibility + selftest + UI screenshot on modern Windows — never
  labelled as Win7/8.
- **Windows 10 client x64**: no hosted runner (x64 Windows runners are
  Server 2022/2025; the only client runner is Windows 11 ARM64). Same
  local-VM route; Win10 eval media may still exist but is
  registration-gated and disappearing.
- **macOS Gatekeeper / SMAppService / TCC grants** on a user Mac:
  hosted runners cannot prove first-launch approval flows.
- **Installer install/uninstall end-to-end** (NSIS per-machine, MSIX
  Store, PKG): packaging smoke builds the artifacts; the install probes
  (`scripts/verify-installer.ps1` etc.) run in the release lane on the
  owner's machine, and the release workflow builds every installer when
  the owner runs it manually.
- **Real firewall/helper enforcement across reboot, tray behaviour,
  Explorer menu painting, notifications on a real desktop**: unit/probe
  coverage exists; desktop proof needs a real interactive machine.
- **GPU rendering performance**: Linux screenshots are software-rendered
  under Xvfb; layout proof only.
