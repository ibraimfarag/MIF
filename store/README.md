# Microsoft Store submission assets

Submission-ready text and configuration for publishing MICS as an MSIX package.
The operational playbook (order of steps, what was measured, the two package
shapes) stays in [`../docs/STORE.md`](../docs/STORE.md) and
[`../docs/SIGNING.md`](../docs/SIGNING.md) §3; this folder is only the material
that gets pasted or copied into Partner Center, plus the identity template the
packaging script reads. Nothing here submits anything.

## Files

| File | What it is |
|---|---|
| `store.config.template.json` | Identity template. Copy to `store.config.json` (git-ignored), fill from Partner Center, pass to `scripts\make-msix.ps1 -StoreConfig`. The script refuses placeholders, signing flags and a non-zero fourth version part in this mode. |
| `listing.en.md` / `listing.ar.md` | Store listing copy per language, sized to Partner Center field limits. |
| `privacy-support-checklist.md` | Privacy-policy and support-URL checklist that must be green before submission. |
| `restricted-capabilities.md` | Paste-ready justification for every restricted capability, for both package shapes, plus the notes-for-certification text. |

## Exact Partner Center values needed

From the reserved product: **Apps and games → (product) → Product management →
Product identity**. Copy character-for-character (case, spaces and punctuation
count); a mismatch is rejected at upload, not at certification.

| # | Partner Center field | Goes to | Notes |
|---|---|---|---|
| 1 | **Package/Identity/Name** | `identityName` in `store.config.json` → manifest `Identity/@Name` | Assigned by Microsoft, typically `<publisher>.<product>`. Never invent or shorten it. |
| 2 | **Package/Identity/Publisher** | `publisher` → manifest `Identity/@Publisher` | A distinguished name starting `CN=` (usually a GUID). This is Microsoft's signing identity for the product, **not** a certificate we own — do not substitute the self-signed subject. |
| 3 | **Package/Properties/PublisherDisplayName** | `publisherDisplayName` → manifest `Properties/PublisherDisplayName` | The "Published by" name users see. Must match Partner Center exactly, even if it differs from the branding used elsewhere. |
| 4 | **Reserved product name** (the name reservation itself) | `displayName` → manifest `Properties/DisplayName` and the listing product name | The package display name must be one of the names reserved for this product, per language. An Arabic listing name needs its own reservation if it differs from the reserved name. |
| 5 | **Store ID** (12 characters, e.g. `9N…`) | `storeId` in the config (record only; not in the manifest) | Used for the Store URL / badge link after publication. Not needed to build the package. |

Not needed from Partner Center, decided here: package version (four parts, the
fourth must be `0` — the Store reserves it; every submission must be higher
than the last), architecture (`x64` today, see below), and package shape
(`serviceMode: "None"` for the first submission, per D-038 in
`docs/DECISIONS.md`).

## Build the submission package

```powershell
Copy-Item store\store.config.template.json store\store.config.json
# fill store\store.config.json from Product identity, then:
.\scripts\make-msix.ps1 -StoreConfig store\store.config.json
.\scripts\verify-wack.ps1 -Package dist\MICS-<version>-x64-noservice.msix   # elevated PowerShell
```

Do **not** sign the submission package and do not pass `-SelfSigned`,
`-Thumbprint` or `-Install` with `-StoreConfig` (the script refuses): Microsoft
re-signs the package after certification.

The package declares the Windows 11 Explorer context menu itself
(`comServer` + `fileExplorerContextMenus`, D-083) and ships `mics_shell.dll`;
`make-msix.ps1` refuses to pack without a matching-architecture handler and
never includes the sparse `MICS.Shell.msix` (that is the unpackaged build's
identity grant, not part of the Store package).

Screenshots in `screenshots/`: `dashboard-dark.png` / `dashboard-light.png`
(1440×900) and `store-logo-1024.png`. That meets the one-screenshot minimum;
the four-shot set in `docs/STORE.md` §4 and an Arabic RTL set are still open.

## Architecture: x64 now, arm64 when the UI exists

`make-msix.ps1 -Arch x64|arm64` stamps `ProcessorArchitecture` and verifies the
PE machine type of `mics_app.exe` and `mics-engine.exe` actually matches, so an
x64 build can never be mislabelled arm64. Today only x64 can pass: the engine
builds for ARM64 (`scripts\build-engine-arm64.ps1`) but Flutter publishes no
Windows ARM64 SDK, so there is no ARM64 UI binary to package. When one exists,
build each architecture and combine them:

```powershell
.\scripts\make-msixbundle.ps1 -Packages dist\MICS-<v>-x64-noservice.msix, dist\MICS-<v>-arm64-noservice.msix
```

The bundle script refuses packages whose identity, publisher or version differ,
or that repeat an architecture.
