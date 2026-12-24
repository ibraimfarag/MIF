<#
.SYNOPSIS
  Builds the legacy (Windows 7/8/8.1/10/11) package for one architecture:
  win7-target engine + legacy WinForms UI, portable zip, NSIS setup, and
  the signed update feed for that target.

.DESCRIPTION
  The engine is the same crate built for a tier-3 win7 target with nightly
  build-std, stamped MICS_BUILD_FLAVOR=legacy so its update check reads
  update-legacy-<arch>.json and refuses the modern feed (the modern zip's
  Flutter UI cannot run on Windows 7, and its x64 engine cannot run on a
  32-bit install).

  The stage must be a complete product, not two executables: the UI's
  .config (its .NET Framework floor), the rule packs, the licence and the
  third-party inventory ship beside the binaries, the same contract the
  modern portable package keeps. This script used to copy rules from a
  repo-root `rules\` folder that a fresh checkout does not have, so CI
  packages silently shipped without them (the engine's built-in starter
  packs covered the gap, which is why nobody noticed), and it dropped
  MICS-Legacy.exe.config entirely.

  -Sign signs the engine, the UI and the setup with the release identity
  (scripts/signing-identity.ps1) and writes + signs the update feed.
  Without it the artifacts are unsigned local builds and no feed is
  written, because a shipped engine refuses an unsigned manifest.

  -RequireInstaller makes a missing makensis a failure instead of a
  warning; the release workflow passes it, so a leg cannot go green with
  only the portable zip.

.NOTES
  ASCII only on purpose: Windows PowerShell 5.1 decodes .ps1 files as ANSI.
#>
param(
    [ValidateSet('x86', 'x64')][string]$Arch = 'x86',
    [string]$Version = '0.4.0',
    [switch]$Sign,
    [switch]$RequireInstaller,
    [switch]$SkipEngineBuild
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "-Version '$Version' is not a three-part release version" }
$target = if ($Arch -eq 'x86') { 'i686-win7-windows-msvc' } else { 'x86_64-win7-windows-msvc' }

if (-not $SkipEngineBuild) {
    $env:YRX_REGENERATE_MODULES_RS = 'false'
    $env:MICS_BUILD_FLAVOR = 'legacy'
    try {
        cargo +nightly-2026-12-15 build --release --locked --manifest-path "$root\engine\Cargo.toml" -Z build-std=std,panic_abort --target $target
        if ($LASTEXITCODE) { throw 'engine build failed' }
    } finally {
        Remove-Item Env:MICS_BUILD_FLAVOR -ErrorAction SilentlyContinue
    }
}
& "$root\legacy\build.ps1" -Arch $Arch
if ($LASTEXITCODE) { throw 'legacy UI build failed' }

$engineExe = "$root\engine\target\$target\release\mics-engine.exe"
$uiExe = "$root\legacy\bin\$Arch\MICS-Legacy.exe"
foreach ($required in @($engineExe, $uiExe, "$uiExe.config",
        "$root\engine\rules\yara\starter.yar", "$root\engine\rules\guard\starter.json",
        "$root\LICENSE")) {
    if (-not (Test-Path -LiteralPath $required)) { throw "required package file is missing: $required" }
}

$stage = "$root\dist\MICS-legacy-$Arch"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item $engineExe $stage
Copy-Item $uiExe $stage
Copy-Item "$uiExe.config" $stage
Copy-Item "$root\engine\rules" (Join-Path $stage 'rules') -Recurse
Copy-Item "$root\LICENSE" $stage
# Clean Windows 7/8 has neither the VC++ runtime nor the UCRT in-box;
# the engine imports both, so they ship app-local (stage-vc-runtime.ps1).
. (Join-Path $PSScriptRoot 'stage-vc-runtime.ps1')
[void](Copy-MicsVcRuntime -Arch $Arch -Destination $stage -IncludeUcrt)
foreach ($extra in @('THIRD-PARTY-NOTICES', 'sbom.cdx.json')) {
    if (Test-Path (Join-Path $root $extra)) { Copy-Item (Join-Path $root $extra) $stage }
}
"MICS $Version (legacy, $Arch, Windows 7+)" | Set-Content (Join-Path $stage 'VERSION') -Encoding ascii

if ($Sign) {
    . (Join-Path $PSScriptRoot 'signing-identity.ps1')
    Invoke-MicsSignFiles -Files @((Join-Path $stage 'mics-engine.exe'), (Join-Path $stage 'MICS-Legacy.exe')) -ScriptRoot $PSScriptRoot
}

$zip = "$root\dist\MICS-legacy-$Version-windows7-$Arch-portable.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive "$stage\*" $zip

$setup = "$root\dist\MICS-legacy-$Version-windows7-$Arch-setup.exe"
if (Test-Path $setup) { Remove-Item $setup -Force }
$nsis = Get-ChildItem "$env:LOCALAPPDATA\mics-tools", "$env:ProgramFiles\NSIS", "${env:ProgramFiles(x86)}\NSIS" -Recurse -Filter makensis.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $nsis) { $nsis = Get-Command makensis -ErrorAction SilentlyContinue }
if ($nsis) {
    $exe = if ($nsis.Path) { $nsis.Path } else { $nsis.FullName }
    & $exe "/DARCH=$Arch" "/DVERSION=$Version" "/DSTAGE=$stage" "/DSCRIPTDIR=$root\scripts" "$root\installer\legacy.nsi"
    if ($LASTEXITCODE) { throw 'NSIS failed' }
    if (-not (Test-Path $setup)) { throw "makensis reported success but $setup does not exist" }
    if ($Sign) {
        Invoke-MicsSignFiles -Files @($setup) -ScriptRoot $PSScriptRoot
    }
} elseif ($RequireInstaller) {
    throw 'makensis not found and -RequireInstaller was passed; the setup exe is part of this leg'
} else {
    Write-Warning 'makensis not found; portable only'
}

if ($Sign) {
    # The feed this target's engine reads by default, signed by the same
    # identity as the binaries (D-047).
    $feed = "$root\dist\update-legacy-$Arch.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'update-manifest.ps1') `
        -Zip $zip -Version $Version -Arch $Arch -Flavor legacy -Out $feed
    if ($LASTEXITCODE) { throw 'update manifest failed' }
    $identity = Get-MicsSigningIdentity
    try {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'sign.ps1') @($identity.Args) `
            -DataFile $feed -DataSignature "$feed.sig"
        if ($LASTEXITCODE) { throw 'signing the update manifest failed' }
    } finally {
        Remove-MicsSigningIdentity $identity
    }
}

Get-FileHash $zip -Algorithm SHA256
if (Test-Path $setup) { Get-FileHash $setup -Algorithm SHA256 }
Write-Output "RESULT: PASS - legacy $Arch package (zip$(if (Test-Path $setup) { ' + setup' })$(if ($Sign) { ', signed, feed written' }))"
