# Builds the Windows 11 modern Explorer menu handler (shell\mics_shell.dll,
# IExplorerCommand, D-082) and packs + signs the sparse MSIX that grants it
# package identity over the unpackaged app folder (external location).
#
#   .\scripts\make-shell-package.ps1                 # build into the Release folder
#   .\scripts\make-shell-package.ps1 -AppDir dist\MICS-portable -Install
#
# -Install registers the sparse package for the current user with
# Add-AppxPackage -ExternalLocation <AppDir>. That needs the signing
# certificate trusted (CurrentUser\TrustedPeople - codesign-cert.ps1 puts
# the public half there) and Windows 11 22H2+. Explorer picks the entry up
# for new menus; restart Explorer if it does not.
#
# The DLL carries the same identity in an embedded msix manifest resource
# (mt.exe), which is what lets Explorer load it as the packaged handler.
# ASCII only: Windows PowerShell 5.1 decodes .ps1 files as ANSI.
[CmdletBinding()]
param(
    [string]$AppDir = "build\windows\x64\runner\Release",
    [string]$Version = "0.3.0.0",
    [switch]$Install,
    [switch]$SkipBuild
)
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$AppDir = [IO.Path]::GetFullPath((Join-Path $repo $AppDir))
if (-not (Test-Path -LiteralPath (Join-Path $AppDir "mics_app.exe"))) {
    throw "AppDir '$AppDir' has no mics_app.exe - build the app first (flutter build windows --release)"
}
function Find-SdkTool([string]$name) {
    $root = "C:\Program Files (x86)\Windows Kits\10\bin"
    if (-not (Test-Path $root)) { return $null }
    Get-ChildItem $root -Recurse -Filter $name -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\' } |
        Sort-Object FullName -Descending | Select-Object -First 1
}
$makeappx = Find-SdkTool "makeappx.exe"
$signtool = Find-SdkTool "signtool.exe"
$mt = Find-SdkTool "mt.exe"
foreach ($tool in @(@{N="makeappx.exe";T=$makeappx},@{N="signtool.exe";T=$signtool},@{N="mt.exe";T=$mt})) {
    if (-not $tool.T) { throw "$($tool.N) not found under the Windows SDK" }
}

if (-not $SkipBuild) {
    # Same rustflags as the engine: Control Flow Guard plus the profile-path
    # remap, or the DLL ships the build account in its panic paths and the
    # portable opsec gate (scripts/verify-opsec.ps1) refuses the package.
    . (Join-Path $PSScriptRoot "engine-rustflags.ps1")
    $previousRustFlags = $env:CARGO_ENCODED_RUSTFLAGS
    $env:CARGO_ENCODED_RUSTFLAGS = Get-EngineRustFlags -Repo $repo
    Push-Location (Join-Path $repo "shell")
    try {
        & cargo build --release
        if ($LASTEXITCODE -ne 0) { throw "cargo build (shell) failed ($LASTEXITCODE)" }
    } finally {
        Pop-Location
        $env:CARGO_ENCODED_RUSTFLAGS = $previousRustFlags
    }
}
$dllSource = Join-Path $repo "shell\target\release\mics_shell.dll"
if (-not (Test-Path -LiteralPath $dllSource)) { throw "mics_shell.dll missing - run without -SkipBuild" }

$signing = & (Join-Path $PSScriptRoot "codesign-cert.ps1") -Publisher "Mourad Ibrahim (MI CS)"
$publisher = $signing.Subject
Write-Host "publisher: $publisher"

# Embed the msix identity into the DLL, then sign it, then place it next
# to the app. Work on a copy so the cargo output stays pristine.
$work = Join-Path $repo "build\shell-package"
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force $work | Out-Null
$dll = Join-Path $work "mics_shell.dll"
Copy-Item $dllSource $dll -Force
$identityManifest = Join-Path $work "mics_shell.manifest"
$escapedPublisher = [System.Security.SecurityElement]::Escape($publisher)
[IO.File]::WriteAllText($identityManifest, @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <msix xmlns="urn:schemas-microsoft-com:msix.v1" publisher="$escapedPublisher" packageName="MICS.Shell" applicationId="MICS" />
</assembly>
"@, (New-Object System.Text.UTF8Encoding($false)))
& $mt.FullName -nologo -manifest $identityManifest "-outputresource:$dll;#2"
if ($LASTEXITCODE -ne 0) { throw "mt.exe embedding the msix identity failed ($LASTEXITCODE)" }
$pfx = Join-Path $env:TEMP "mics-signing\codesign.pfx"
$pfxPassword = (Get-Content -LiteralPath (Join-Path $env:TEMP "mics-signing\codesign.pass") -Raw).Trim()
& $signtool.FullName sign /fd SHA256 /f $pfx /p $pfxPassword $dll
if ($LASTEXITCODE -ne 0) { throw "signtool sign (dll) failed ($LASTEXITCODE)" }
Copy-Item $dll (Join-Path $AppDir "mics_shell.dll") -Force
Write-Host "handler: $(Join-Path $AppDir 'mics_shell.dll')"

# Stage the sparse package: manifest + logos only, the payload is external.
$stage = Join-Path $work "stage"
New-Item -ItemType Directory -Force (Join-Path $stage "Assets") | Out-Null
Add-Type -AssemblyName System.Drawing
$icon = [System.Drawing.Image]::FromFile((Join-Path $repo "assets\icons\Desktop.png"))
try {
    foreach ($logo in @(@{N="StoreLogo.png";W=50;H=50},@{N="Square44x44Logo.png";W=44;H=44},@{N="Square150x150Logo.png";W=150;H=150})) {
        $bmp = New-Object System.Drawing.Bitmap($logo.W, $logo.H)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.Clear([System.Drawing.Color]::Transparent)
            $scale = [Math]::Min($logo.W / $icon.Width, $logo.H / $icon.Height)
            $dw = [int][Math]::Round($icon.Width * $scale); $dh = [int][Math]::Round($icon.Height * $scale)
            $g.DrawImage($icon, [int](($logo.W-$dw)/2), [int](($logo.H-$dh)/2), $dw, $dh)
        } finally { $g.Dispose() }
        $bmp.Save((Join-Path $stage "Assets\$($logo.N)"), [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
    }
} finally { $icon.Dispose() }
$manifest = Get-Content -LiteralPath (Join-Path $repo "installer\msix\SparseAppxManifest.xml") -Raw
$manifest = $manifest.Replace("__PUBLISHER__", $escapedPublisher).Replace("__VERSION__", $Version)
if ($manifest -match '__[A-Z][A-Z_]*__') { throw "sparse manifest still contains a token: $($Matches[0])" }
[IO.File]::WriteAllText((Join-Path $stage "AppxManifest.xml"), $manifest, (New-Object System.Text.UTF8Encoding($false)))

$msix = Join-Path $AppDir "MICS.Shell.msix"
if (Test-Path $msix) { Remove-Item $msix -Force }
& $makeappx.FullName pack /o /nv /d $stage /p $msix
if ($LASTEXITCODE -ne 0) { throw "makeappx pack (sparse) failed ($LASTEXITCODE)" }
& $signtool.FullName sign /fd SHA256 /f $pfx /p $pfxPassword $msix
if ($LASTEXITCODE -ne 0) { throw "signtool sign (sparse msix) failed ($LASTEXITCODE)" }
$sig = Get-AuthenticodeSignature -LiteralPath $msix
Write-Host "sparse package: $msix ($([Math]::Round((Get-Item $msix).Length/1KB)) KB, signature $($sig.Status))"

if ($Install) {
    # MSIX deployment requires the signing root trusted, not only
    # TrustedPeople (0x800B0109 otherwise). Per-user Root needs no admin
    # and trusts only this self-signed identity for this user.
    $cert = Get-ChildItem Cert:\CurrentUser\TrustedPeople |
        Where-Object { $_.Thumbprint -eq $signing.Thumbprint } | Select-Object -First 1
    if ($cert -and -not (Get-ChildItem Cert:\CurrentUser\Root |
            Where-Object { $_.Thumbprint -eq $signing.Thumbprint })) {
        $rootStore = New-Object System.Security.Cryptography.X509Certificates.X509Store("Root", "CurrentUser")
        $rootStore.Open("ReadWrite"); $rootStore.Add($cert); $rootStore.Close()
        Write-Host "trusted the signing certificate in CurrentUser\Root (MSIX deployment requires it)"
    }
    Get-AppxPackage -Name "MICS.Shell" | Remove-AppxPackage -ErrorAction SilentlyContinue
    Add-AppxPackage -Path $msix -ExternalLocation $AppDir
    $pkg = Get-AppxPackage -Name "MICS.Shell"
    if (-not $pkg) { throw "Add-AppxPackage reported success but MICS.Shell is not registered" }
    Write-Host "registered: $($pkg.PackageFullName) external location $($pkg.InstallLocation)"
}
