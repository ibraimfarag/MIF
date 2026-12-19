# System requirements

| Edition | OS | Arch | Runtime |
|---|---|---|---|
| Modern | Windows 10/11 | x64, ARM64 where Flutter SDK available | none bundled |
| Legacy | Windows 7 SP1, 8, 8.1, 10, 11 | x86 and x64 | .NET Framework 4.5+ (built into Win8+; install on Win7) |
| macOS | macOS 10.14+ target | Intel x64, Apple Silicon arm64 | none bundled |
| Linux | glibc-based x64/arm64 | x64, arm64 | AppImage FUSE or DEB/RPM deps |

Legacy engine is built for Rust Tier-3 `i686-win7-windows-msvc` / `x86_64-win7-windows-msvc` with nightly `-Z build-std`; Rust does not ship precompiled std for these targets. Windows Sandbox/Developer Lab requires Windows 10/11 Pro-class host and is unavailable on Legacy OS. TLS/feed/update behaviour on Windows 7 depends on installed root certificates and TLS updates; no telemetry is added.

Microsoft Store MSIX is Modern Windows 10/11 only. macOS signing/notarization and Linux repository signing are release-owner steps; CI artifacts are unsigned unless secrets are configured.
